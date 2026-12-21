# Observability: ship this host's journal to a Loki push endpoint and its
# metrics to a Prometheus remote-write endpoint, with Alloy. Nothing leaves a
# host that does not import this.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.workstation.observability;
  host = config.networking.hostName;
  # systemd hands the credential files to the service's own account here.
  credentials = "/run/credentials/alloy.service";
  quote = builtins.toJSON;

  endpoint = what: {
    url = lib.mkOption {
      type = lib.types.str;
      description = "URL the ${what} are sent to.";
    };
    usernameFile = lib.mkOption {
      type = lib.types.str;
      example = "/run/secrets/username";
      description = "Runtime path of the file holding the basic-auth user name.";
    };
    passwordFile = lib.mkOption {
      type = lib.types.str;
      example = "/run/secrets/password";
      description = "Runtime path of the file holding the basic-auth password.";
    };
    tenant = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "Tenant the ${what} belong to, sent as X-Scope-OrgID. With null no tenant is sent.";
    };
  };

  # The endpoint block of a writer, indented to sit inside it.
  endpointBlock =
    name: target: tenantLine:
    lib.concatStringsSep "\n" (
      [
        "  endpoint {"
        "    url = ${quote target.url}"
      ]
      ++ lib.optional (target.tenant != null) "    ${tenantLine}"
      ++ [
        ""
        "    basic_auth {"
        "      username      = string.trim_space(local.file.${name}_username.content)"
        "      password_file = ${quote "${credentials}/${name}-password"}"
        "    }"
        "  }"
      ]
    );

  labels = lib.concatStrings (
    lib.mapAttrsToList (name: value: "    ${quote name} = ${quote value},\n") (
      cfg.labels
      // {
        instance = host;
        inherit host;
      }
    )
  );

  revisionFile = pkgs.writeText "workstation-system.prom" ''
    # HELP workstation_system_info Configuration revision the host runs.
    # TYPE workstation_system_info gauge
    workstation_system_info{revision=${quote cfg.revision}} 1
  '';

  # One directory of links for the collector: the files other features write
  # at run time, and the revision this system was built from.
  textfiles = pkgs.linkFarm "workstation-metric-files" (
    lib.mapAttrsToList
      (name: path: {
        name = "${name}.prom";
        inherit path;
      })
      (cfg.metricFiles // lib.optionalAttrs (cfg.revision != null) { workstation-system = revisionFile; })
  );

  alloyConfig = ''
    local.file "logs_username" {
      filename = ${quote "${credentials}/logs-username"}
    }

    local.file "metrics_username" {
      filename = ${quote "${credentials}/metrics-username"}
    }

    loki.relabel "journal" {
      forward_to = []

      rule {
        source_labels = ["__journal__systemd_unit"]
        target_label  = "unit"
      }

      rule {
        source_labels = ["__journal_priority_keyword"]
        target_label  = "level"
      }
    }

    loki.source.journal "journal" {
      relabel_rules = loki.relabel.journal.rules
      labels        = { job = "host-journal" }
      forward_to    = [loki.write.logs.receiver]
    }

    loki.write "logs" {
      external_labels = {
    ${labels}  }

    ${endpointBlock "logs" cfg.logs "tenant_id = ${quote cfg.logs.tenant}"}
    }

    prometheus.exporter.unix "host" {
      // The collector's default, and the store: NixOS mounts it read-only on
      // top of /nix, which would be reported as a second, read-only filesystem.
      filesystem {
        mount_points_exclude = "^/(dev|proc|run/credentials/.+|sys|var/lib/docker/.+|nix/store)($|/)"
      }

      textfile {
        directory = ${quote "${textfiles}"}
      }
    }

    prometheus.scrape "host" {
      targets         = prometheus.exporter.unix.host.targets
      scrape_interval = "60s"
      forward_to      = [prometheus.relabel.host.receiver]
    }

    // The address of the collector inside Alloy says nothing; the host does.
    // Both labels name the sender, on the metrics read from files as well.
    prometheus.relabel "host" {
      forward_to = [prometheus.remote_write.metrics.receiver]

      rule {
        target_label = "instance"
        replacement  = ${quote host}
      }

      rule {
        target_label = "host"
        replacement  = ${quote host}
      }
    }

    prometheus.remote_write "metrics" {
      external_labels = {
    ${labels}  }

    ${endpointBlock "metrics" cfg.metrics
      "headers = { \"X-Scope-OrgID\" = ${quote cfg.metrics.tenant} }"
    }
    }
  '';
in
{
  options.workstation.observability = {
    logs = endpoint "journal entries";
    metrics = endpoint "metrics";
    labels = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      example = {
        site = "home";
      };
      description = ''
        Labels added to every log entry and metric. The host name is always
        sent as `instance` and as `host`.
      '';
    };
    metricFiles = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      example = lib.literalExpression "{ builder = config.workstation.builder.metricsFile; }";
      description = ''
        Files of Prometheus text written on this host at run time, shipped with
        the host metrics. Each must be readable by every account. The name
        only tells the files apart. A `host` or `instance` label in a file is
        replaced by this host's name.
      '';
    };
    revision = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = lib.literalExpression "self.rev or self.dirtyRev";
      description = ''
        Revision of the configuration repository this system is built from,
        published as `workstation_system_info`. With null it is not published.
      '';
    };
  };

  config = {
    services.alloy = {
      enable = true;
      # No usage reports to the vendor.
      extraFlags = [ "--disable-reporting" ];
    };
    environment.etc."alloy/config.alloy".text = alloyConfig;

    systemd.services.alloy = {
      wants = [ "network-online.target" ];
      after = [ "network-online.target" ];
      serviceConfig.LoadCredential = [
        "logs-username:${cfg.logs.usernameFile}"
        "logs-password:${cfg.logs.passwordFile}"
        "metrics-username:${cfg.metrics.usernameFile}"
        "metrics-password:${cfg.metrics.passwordFile}"
      ];
    };
  };
}
