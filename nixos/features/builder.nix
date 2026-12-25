# Builder: the one host that updates the pinned inputs, builds every host of a
# configuration repository and publishes the lock when all of them build. It
# keeps the costly builder-only packages of what it published and can serve them
# as a binary cache. On request it activates its own new system. Every run ends
# by returning the space of everything else.
# Import on a single host.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.workstation.builder;
  stateDir = "/var/lib/workstation-builder";
  cleanupUnit = "workstation-builder-cleanup.service";
  activationUnit = "workstation-builder-activate.service";
  hostName = config.networking.hostName;
  activationCommand = "${config.systemd.package}/bin/systemctl --no-ask-password start ${activationUnit}";
  activationOptions = lib.optionalString cfg.selfActivation " --host ${lib.escapeShellArg hostName} --activation-command ${lib.escapeShellArg activationCommand}";
  job = pkgs.writeShellScript "workstation-builder" ''
    set -eu
    # Use the account's GitHub login, when it has one, to stay clear of the
    # anonymous API rate limit. A token set in nix.conf takes precedence.
    if configured=$(nix config show access-tokens) &&
       [[ " $configured " != *" github.com="* ]] &&
       token=$(GH_PROMPT_DISABLED=1 gh auth token --hostname github.com 2>/dev/null) &&
       [[ -n $token && $token != *[[:space:]]* ]]; then
      export NIX_CONFIG="''${NIX_CONFIG:+$NIX_CONFIG$'\n'}extra-access-tokens = github.com=$token"
    fi
    exec ${pkgs.python3}/bin/python3 ${../../scripts/workstation-builder.py} \
      --state-dir ${stateDir} \
      --repository ${lib.escapeShellArg cfg.repository} \
      --branch ${lib.escapeShellArg cfg.branch} \
      --git-name ${lib.escapeShellArg cfg.gitName} \
      --git-email ${lib.escapeShellArg cfg.gitEmail} \
      --keep-threshold-mib ${toString cfg.keepThresholdMiB} \
      --update-command ${lib.escapeShellArg cfg.updateCommand}${activationOptions}
  '';
in
{
  options.workstation.builder = {
    repository = lib.mkOption {
      type = lib.types.str;
      example = "git@git.example.org:me/my-workstations.git";
      description = "Git URL of the configuration repository. The job keeps its own clone of it.";
    };
    branch = lib.mkOption {
      type = lib.types.str;
      default = "main";
      description = "Branch the job builds and pushes the updated lock to.";
    };
    user = lib.mkOption {
      type = lib.types.str;
      description = "Account the job runs as. Its SSH key must be allowed to push to the repository.";
    };
    schedule = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = "*-*-* 02:00:00";
      description = ''
        When the job runs, as a systemd calendar expression. With null there is
        no timer and the job only runs when started by hand:
        `systemctl start workstation-builder`.
      '';
    };
    updateCommand = lib.mkOption {
      type = lib.types.str;
      default = "nix flake update";
      description = "Shell command that updates flake.lock, run in the job's clone.";
    };
    gitName = lib.mkOption {
      type = lib.types.str;
      default = "workstation-builder";
      description = "Author and committer name of the lock commits.";
    };
    gitEmail = lib.mkOption {
      type = lib.types.str;
      default = "workstation-builder@${config.networking.hostName}";
      defaultText = lib.literalExpression ''"workstation-builder@''${config.networking.hostName}"'';
      description = "Author and committer address of the lock commits.";
    };
    keepThresholdMiB = lib.mkOption {
      type = lib.types.ints.positive;
      default = 10;
      description = ''
        Own size, in MiB, from which the job keeps a builder-only package of the
        latest published generation: one that carries no signature of a cache in
        `nix.settings.trusted-public-keys`, while its derivation lets other hosts
        fetch it. The package stays in the store with its runtime dependencies.
        Smaller ones are not kept, so other hosts build those themselves. A low
        value keeps far more than the packages it adds: a thin wrapper brings
        the whole package it wraps.
      '';
    };
    selfActivation = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = ''
        Whether a run that built every host and published the lock also activates
        the system it built for this host, with a live switch and without
        building anything again. The flake must name that system after
        `networking.hostName`. Nothing happens when it is already running. A
        failed activation marks the run as failed; the lock stays published.

        This effectively gives the account in `workstation.builder.user` root on
        this host, as well as anyone who can push to the repository: they decide
        what is built and activated, with nobody looking at it first. The
        account may start the root unit `${activationUnit}`, through a polkit
        rule, and needs no other permission.

        Changed services restart while the job runs, and a system that breaks
        the network leaves the host unreachable. A new kernel waits for a
        reboot, which the job never does. A system activated by hand that is not
        in the repository is replaced by the next run.
      '';
    };
    metricsFile = lib.mkOption {
      type = lib.types.str;
      default = "${stateDir}/metrics.prom";
      readOnly = true;
      description = ''
        Where the job leaves the result of its last run as Prometheus text:
        per host, whether it built and when it last did, whether this host's own
        activation succeeded, and the size of the packages it keeps. Hand it to
        `workstation.observability.metricFiles` to ship it.
      '';
    };
    cleanupMetricsFile = lib.mkOption {
      type = lib.types.str;
      default = "${stateDir}/cleanup.prom";
      readOnly = true;
      description = ''
        Where the closing steps of a run leave, as Prometheus text, whether they
        collected garbage and trimmed the store's filesystem. They run as root
        after the job, so this is a file of its own. Hand it to
        `workstation.observability.metricFiles` under another name.
      '';
    };
    cache = {
      enable = lib.mkEnableOption "serving the builder's store as a binary cache";
      port = lib.mkOption {
        type = lib.types.port;
        default = 5000;
        description = "TCP port the cache listens on, as plain HTTP.";
      };
      signingKeyFile = lib.mkOption {
        type = lib.types.path;
        example = "/run/secrets/binary-cache-signing-key";
        description = "Runtime path of the private key the cache signs with.";
      };
      interfaces = lib.mkOption {
        type = lib.types.listOf lib.types.str;
        default = [ "wt0" ];
        description = "Interfaces the cache accepts connections on. Others are refused.";
      };
    };
  };

  config = lib.mkMerge [
    {
      assertions = [
        {
          assertion = config.users.users ? ${cfg.user};
          message = "workstation.builder.user must name a declared account.";
        }
      ];

      systemd.services.workstation-builder = {
        description = "Update pinned inputs, build every host and publish the lock";
        wants = [ "network-online.target" ];
        after = [
          "network-online.target"
          # A run does not start while the closing steps of the last one are
          # still going: its start waits for them.
          cleanupUnit
        ];
        # However a run ends, its closing steps follow.
        onSuccess = [ cleanupUnit ];
        onFailure = [ cleanupUnit ];
        path = [
          config.nix.package
          pkgs.git
          pkgs.openssh
          pkgs.gh
          pkgs.jq
          pkgs.bash
          pkgs.util-linux
          # The update command belongs to the repository and may use anything
          # the host has installed.
          "/run/current-system/sw"
        ];
        # A switch must not interrupt a build that is under way.
        restartIfChanged = false;
        stopIfChanged = false;
        serviceConfig = {
          Type = "oneshot";
          User = cfg.user;
          StateDirectory = "workstation-builder";
          ExecStart = job;
          Nice = 10;
          TimeoutStartSec = "12h";
        };
      };

      # The closing steps need root, which the job's account need not be able to
      # become. In a unit of their own their failure is visible without changing
      # what the run recorded, and a shutdown can interrupt them.
      systemd.services.workstation-builder-cleanup = {
        description = "Collect garbage and trim the store's filesystem after a builder run";
        path = [
          config.nix.package
          pkgs.util-linux
        ];
        script = "exec ${pkgs.runtimeShell} ${../../scripts/return-store-space.sh} ${cfg.cleanupMetricsFile} ${builtins.storeDir} ${config.nix.gc.options}";
        restartIfChanged = false;
        stopIfChanged = false;
        serviceConfig = {
          Type = "oneshot";
          # Ample for both steps; a step that hangs must not hold back the next
          # run for ever.
          TimeoutStartSec = "2h";
        };
      };

      # The result file exists before the first run, so whatever ships it
      # does not report a missing file until then.
      systemd.tmpfiles.rules = [
        "d ${stateDir} 0755 ${cfg.user} - -"
        "f ${cfg.metricsFile} 0644 ${cfg.user} - -"
        "f ${cfg.cleanupMetricsFile} 0644 root root -"
      ];

      systemd.timers.workstation-builder = lib.mkIf (cfg.schedule != null) {
        wantedBy = [ "timers.target" ];
        timerConfig = {
          OnCalendar = cfg.schedule;
          Persistent = true;
        };
      };

      # Everything the job has not registered as a root goes: the costly
      # builder-only packages of the published hosts stay, as do those a failed
      # run built and this host's own system. The closing steps of a run collect
      # with the same options; the daily collection is for what is built by hand
      # during the day.
      nix.gc = {
        automatic = true;
        dates = "12:00";
        options = "--delete-older-than 3d";
      };
    }

    (lib.mkIf cfg.selfActivation {
      # Activation needs root, which the job's account need not be able to
      # become. The job starts this unit and waits for it.
      systemd.services.workstation-builder-activate = {
        description = "Activate the system a builder run built for this host";
        path = [ config.nix.package ];
        environment.HOME = "/root";
        # The job's candidate link is where the two meet: it exists only during
        # a run and keeps the system from being collected.
        script = "exec ${pkgs.runtimeShell} ${../../scripts/activate-built-system.sh} ${stateDir}/candidates/${hostName} ${config.system.build.nixos-rebuild}/bin/nixos-rebuild";
        # The switch must not stop the unit that waits for it, not even when the
        # new system has no such unit any more. The same goes for the job below.
        restartIfChanged = false;
        stopIfChanged = false;
        unitConfig.X-StopOnRemoval = false;
        serviceConfig = {
          Type = "oneshot";
          # A switch that hangs must not hold back the end of the run.
          TimeoutStartSec = "30min";
        };
      };
      systemd.services.workstation-builder.unitConfig.X-StopOnRemoval = false;

      security.polkit = {
        enable = true;
        extraConfig = ''
          // The builder job may start the activation of what it built.
          polkit.addRule(function(action, subject) {
            if (action.id == "org.freedesktop.systemd1.manage-units" &&
                action.lookup("unit") == "${activationUnit}" &&
                action.lookup("verb") == "start" &&
                subject.user == ${builtins.toJSON cfg.user}) {
              return polkit.Result.YES;
            }
          });
        '';
      };
    })

    (lib.mkIf cfg.cache.enable {
      services.harmonia.cache = {
        enable = true;
        signKeyPaths = [ cfg.cache.signingKeyFile ];
        settings.bind = "[::]:${toString cfg.cache.port}";
      };

      # Refuse the port everywhere else before any other rule can accept it.
      networking.nftables = {
        enable = true;
        flushRuleset = false;
        tables.workstation-cache = {
          family = "inet";
          content = ''
            chain ingress {
              type filter hook input priority -10; policy accept;
              tcp dport ${toString cfg.cache.port} iifname "lo" return
              ${lib.concatMapStringsSep "\n" (
                iface: ''tcp dport ${toString cfg.cache.port} iifname "${iface}" return''
              ) cfg.cache.interfaces}
              tcp dport ${toString cfg.cache.port} drop
            }
          '';
        };
      };
      networking.firewall.interfaces = lib.genAttrs cfg.cache.interfaces (_: {
        allowedTCPPorts = [ cfg.cache.port ];
      });
    })
  ];
}
