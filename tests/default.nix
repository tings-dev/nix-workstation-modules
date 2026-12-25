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
  syncthing-runtime = import ./syncthing.nix { inherit workstation pkgs; };
  atuin-runtime = import ./atuin.nix { inherit workstation pkgs; };
  standalone-home = (workstation.lib.mkHome ../examples/standalone/home.nix).activationPackage;
  standalone-workstation-home =
    assert builtins.elem pkgs.quickshell standalone.config.home.packages;
    standalone.activationPackage;
  integrated-system = integrated.config.system.build.toplevel;
  profile-desktop-dev = profiles.desktop-dev.config.system.build.toplevel;
  profile-terminal-dev = profiles.terminal-dev.config.system.build.toplevel;
  platform-proxmox-vm = profiles.proxmox-terminal-dev.config.system.build.toplevel;
  feature-builder =
    let
      c = profiles.builder.config;
      job = c.systemd.services.workstation-builder;
      cleanup = c.systemd.services.workstation-builder-cleanup;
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
    assert pkgs.lib.hasInfix "return-store-space.sh /nix/store ${c.nix.gc.options}" cleanup.script;
    assert builtins.any (p: pkgs.lib.hasInfix "bash" (toString p)) job.path;
    assert pkgs.lib.hasInfix "tcp dport 5000 drop"
      c.networking.nftables.tables.workstation-cache.content;
    c.system.build.toplevel;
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
