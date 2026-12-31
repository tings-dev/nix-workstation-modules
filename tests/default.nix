# Exercise the same public entry points used by consumers.
{ workstation }:
let
  system = "x86_64-linux";
  pkgs = workstation.inputs.nixpkgs.legacyPackages.${system};
  standalone = workstation.lib.mkHome {
    imports = [ ./home.nix ];
    workstation.management.switchCommand = [
      "${workstation.inputs.home-manager.packages.${system}.default}/bin/home-manager"
      "switch"
      "--flake"
      ".#fixture"
    ];
  };
  integrated = workstation.lib.mkHost ./nixos.nix;
  profiles = import ./profiles.nix { inherit workstation; };
in
{
  workstation-vm-runtime = import ./workstation-vm-runtime.nix { inherit workstation pkgs; };
  agent-environment-contracts = import ./agent-environments.nix { inherit workstation pkgs; };
  agent-environment-commands = import ./agent-environment-commands.nix { inherit workstation pkgs; };
  agent-environment-state = import ./agent-environment-state.nix { inherit pkgs; };
  agent-services = import ./agent-services.nix { inherit workstation pkgs; };
  agent-services-runtime = import ./agent-services-runtime.nix { inherit workstation pkgs; };
  agent-environment-runtime = import ./agent-environments-runtime.nix { inherit workstation pkgs; };
  agent-development-runtime = import ./agent-development-runtime.nix { inherit workstation pkgs; };
  agent-herdr-runtime = import ./agent-herdr-runtime.nix { inherit workstation pkgs; };
  agent-vpn-runtime = import ./agent-vpn-runtime.nix { inherit workstation pkgs; };
  agent-shares-runtime = import ./agent-shares-runtime.nix { inherit workstation pkgs; };
  executable-helpers = import ./executable-helpers.nix { inherit pkgs; };
  njust = import ./njust.nix { inherit pkgs; };
  prepared-updates = import ./prepared-updates.nix { inherit pkgs; };
  workstation-builder = import ./workstation-builder.nix { inherit pkgs; };
  personal-data-runtime = import ./personal-data.nix { inherit workstation pkgs; };
  codex-reset-calendar = import ./codex-reset-calendar.nix { inherit pkgs; };
  codexbar = import ./codexbar.nix { inherit workstation pkgs; };
  identity-routing = import ./identity.nix { inherit workstation pkgs; };
  kdeconnect = import ./kdeconnect.nix { inherit workstation pkgs; };
  syncthing-runtime = import ./syncthing.nix { inherit workstation pkgs; };
  standalone-home = (workstation.lib.mkHome ../examples/standalone/home.nix).activationPackage;
  standalone-workstation-home =
    assert builtins.elem pkgs.quickshell standalone.config.home.packages;
    standalone.activationPackage;
  integrated-system = integrated.config.system.build.toplevel;
  profile-desktop-dev = profiles.desktop-dev.config.system.build.toplevel;
  profile-terminal-dev = profiles.terminal-dev.config.system.build.toplevel;
  platform-proxmox-vm = profiles.proxmox-terminal-dev.config.system.build.toplevel;
  # Building the home also runs `niri validate` on the generated configuration.
  feature-niri =
    let
      c = profiles.niri.config;
      home = c.home-manager.users.fixture;
      units = home.systemd.user.services;
      kdl = home.wayland.windowManager.niri.extraConfig;
      sessions = [
        "sway-session.target"
        "niri.service"
      ];
      # A home without the feature keeps the shell in the Sway session alone.
      swayOnly = profiles.desktop-dev.config.home-manager.users.fixture;
    in
    assert c.programs.niri.enable;
    assert c.programs.sway.enable;
    assert c.services.displayManager.defaultSession == "sway";
    assert home.xdg.configFile ? "niri/config.kdl";
    # The shell and its tray application start and stop with either session.
    assert units.dms.Install.WantedBy == sessions;
    assert units.dms.Unit.PartOf == sessions;
    assert units.codexbar.Install.WantedBy == sessions;
    assert swayOnly.systemd.user.services.dms.Install.WantedBy == [ "sway-session.target" ];
    assert !(swayOnly.xdg.configFile ? "niri/config.kdl");
    # The system owns the session units and the portals.
    assert home.systemd.user.packages == swayOnly.systemd.user.packages;
    assert !home.xdg.portal.enable;
    # niri ties a workspace to one output: the first of the Sway preferences.
    assert pkgs.lib.hasInfix ''workspace "ref" { open-on-output "Fixture Displays Portable 0001"; }''
      kdl;
    assert !(pkgs.lib.hasInfix "Portable 0002" kdl);
    assert pkgs.lib.hasInfix "CodexBar" kdl;
    c.system.build.toplevel;
  feature-builder =
    let
      c = profiles.builder.config;
      job = c.systemd.services.workstation-builder;
      cleanup = c.systemd.services.workstation-builder-cleanup;
      on = profiles.self-activating-builder.config;
      activatingJob = on.systemd.services.workstation-builder;
      activation = on.systemd.services.workstation-builder-activate;
    in
    assert job.serviceConfig.User == "fixture";
    assert c.systemd.timers.workstation-builder.timerConfig.OnCalendar == "*-*-* 02:00:00";
    assert c.workstation.builder.keepThresholdMiB == 10;
    assert pkgs.lib.hasInfix "--keep-threshold-mib 10 " job.serviceConfig.ExecStart.text;
    assert c.services.harmonia.cache.enable;
    assert builtins.elem 5000 c.networking.firewall.interfaces.wt0.allowedTCPPorts;
    assert !(builtins.elem 5000 c.networking.firewall.allowedTCPPorts);
    assert c.nix.gc.dates == [ "12:00" ];
    assert c.nix.gc.options == "--delete-older-than 3d";
    # Every end of a run starts the closing steps, and a run waits for them.
    assert job.onSuccess == [ "workstation-builder-cleanup.service" ];
    assert job.onFailure == [ "workstation-builder-cleanup.service" ];
    assert builtins.elem "workstation-builder-cleanup.service" job.after;
    assert !(cleanup.serviceConfig ? User);
    assert cleanup.serviceConfig.TimeoutStartSec == "2h";
    assert pkgs.lib.hasInfix "return-store-space.sh /var/lib/workstation-builder/cleanup.prom /nix/store ${c.nix.gc.options}" cleanup.script;
    assert c.workstation.builder.cleanupMetricsFile == "/var/lib/workstation-builder/cleanup.prom";
    assert builtins.any (p: pkgs.lib.hasInfix "bash" (toString p)) job.path;
    assert pkgs.lib.hasInfix "tcp dport 5000 drop"
      c.networking.nftables.tables.workstation-cache.content;
    # Self-activation is something a host opts in to.
    assert !c.workstation.builder.selfActivation;
    assert !(c.systemd.services ? workstation-builder-activate);
    assert !(pkgs.lib.hasInfix "--activation-command" job.serviceConfig.ExecStart.text);
    assert !(pkgs.lib.hasInfix "workstation-builder" c.security.polkit.extraConfig);
    assert pkgs.lib.hasInfix "--host fixture-builder " activatingJob.serviceConfig.ExecStart.text;
    assert pkgs.lib.hasInfix "/bin/systemctl --no-ask-password start workstation-builder-activate.service'"
      activatingJob.serviceConfig.ExecStart.text;
    # The root unit activates what the job built, and only the job's account may start it.
    assert !(activation.serviceConfig ? User);
    assert activation.serviceConfig.Type == "oneshot";
    assert activation.serviceConfig.TimeoutStartSec == "30min";
    assert pkgs.lib.hasInfix
      "activate-built-system.sh /var/lib/workstation-builder/candidates/fixture-builder /nix/store/"
      activation.script;
    assert pkgs.lib.hasSuffix "/bin/nixos-rebuild" activation.script;
    assert on.security.polkit.enable;
    assert pkgs.lib.hasInfix ''action.lookup("unit") == "workstation-builder-activate.service"'' on.security.polkit.extraConfig;
    assert pkgs.lib.hasInfix ''action.lookup("verb") == "start"'' on.security.polkit.extraConfig;
    assert pkgs.lib.hasInfix ''subject.user == "fixture"'' on.security.polkit.extraConfig;
    # Neither is stopped by the switch, also when the new system lacks the unit.
    assert pkgs.lib.all (
      unit:
      !unit.restartIfChanged && !unit.stopIfChanged && !unit.unitConfig.X-StopOnRemoval
    ) [ activatingJob activation ];
    pkgs.linkFarm "feature-builder" {
      default = c.system.build.toplevel;
      self-activation = on.system.build.toplevel;
    };
  # Building the system also runs `alloy validate` on the configuration.
  feature-observability =
    let
      c = profiles.observability.config;
      alloy = c.environment.etc."alloy/config.alloy".text;
      has = text: pkgs.lib.hasInfix text alloy;
    in
    assert c.services.alloy.enable;
    assert has ''tenant_id = "fixture-logs"'';
    assert has ''"X-Scope-OrgID" = "fixture-metrics"'';
    assert has ''"instance" = "fixture-observed"'';
    assert has ''"host" = "fixture-observed"'';
    assert has ''job = "host-journal"'';
    assert has "|nix/store)";
    assert has ''"site" = "fixture"'';
    assert !(has "fixture-secrets");
    assert builtins.elem "metrics-password:/var/lib/fixture-secrets/metrics-password"
      c.systemd.services.alloy.serviceConfig.LoadCredential;
    assert !profiles.builder.config.services.alloy.enable;
    c.system.build.toplevel;
}
