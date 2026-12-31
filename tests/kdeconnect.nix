# The desktop profile's phone link, and the daemon and CLI without a display.
{ workstation, pkgs }:
let
  lib = pkgs.lib;
  profiles = import ./profiles.nix { inherit workstation; };
  id = "dankKDEConnect";
  ports = [
    {
      from = 1714;
      to = 1764;
    }
  ];

  desktop = profiles.desktop-dev.config;
  desktopHome = desktop.home-manager.users.fixture;
  barWidgets = home: (lib.head home.programs.dank-material-shell.settings.barConfigs).rightWidgets;
  manifest = lib.importJSON "${
    desktopHome.programs.dank-material-shell.plugins.${id}.src
  }/plugin.json";

  desktopWithout =
    (profiles.desktop-dev.extendModules {
      modules = [ { home-manager.users.fixture.workstation.features.kdeconnect.enable = false; } ];
    }).config;
  desktopHomeWithout = desktopWithout.home-manager.users.fixture;

  terminal = profiles.terminal-dev.config;
  terminalWith =
    (profiles.terminal-dev.extendModules {
      modules = [ { home-manager.users.fixture.workstation.features.kdeconnect.enable = true; } ];
    }).config;
  terminalHome = terminalWith.home-manager.users.fixture;
  service = terminalHome.systemd.user.services.kdeconnect;
  cli = lib.findFirst (p: lib.hasPrefix "kdeconnect" (lib.getName p)) null terminalHome.home.packages;
in
assert desktopHome.services.kdeconnect.enable;
assert desktop.networking.firewall.allowedTCPPortRanges == ports;
assert desktop.networking.firewall.allowedUDPPortRanges == ports;
assert manifest.id == id;
# Dux refuses to load a plugin that requires a newer release.
assert lib.versionAtLeast desktopHome.programs.dank-material-shell.package.version (
  lib.removePrefix ">=" manifest.requires_dms
);
assert builtins.elem id (barWidgets desktopHome);
# The settings of plugins stay writable for Dux.
assert !(desktopHome.xdg.configFile ? "dms/plugin_settings.json");

assert !desktopHomeWithout.services.kdeconnect.enable;
assert !(builtins.elem id (barWidgets desktopHomeWithout));
assert !(desktopHomeWithout.home.activation ? enablePhoneConnect);
assert desktopWithout.networking.firewall.allowedTCPPortRanges == [ ];

# A terminal home has to ask for it, and only the VPNs reach it.
assert !(terminal.home-manager.users.fixture.systemd.user.services ? kdeconnect);
assert terminal.networking.firewall.interfaces.tailscale0.allowedTCPPortRanges or [ ] == [ ];
assert service.Install.WantedBy == [ "default.target" ];
assert terminalWith.users.users.fixture.linger;
assert terminalWith.networking.firewall.allowedTCPPortRanges == [ ];
assert terminalWith.networking.firewall.allowedUDPPortRanges == [ ];
assert lib.all
  (
    interface:
    terminalWith.networking.firewall.interfaces.${interface}.allowedTCPPortRanges == ports
    && terminalWith.networking.firewall.interfaces.${interface}.allowedUDPPortRanges == ports
  )
  [
    "tailscale0"
    "wt0"
  ];
pkgs.runCommand "kdeconnect-test"
  {
    nativeBuildInputs = [
      pkgs.dbus
      pkgs.jq
      pkgs.systemd
    ];
    activation = desktopHome.home.activation.enablePhoneConnect.data;
    execStart = service.Service.ExecStart;
    environment = service.Service.Environment;
  }
  ''
    # The plugin is enabled once; later choices and other plugins are kept.
    run() { "$@"; }
    warnEcho() { echo "$*" >&2; exit 1; }
    settings=$TMPDIR/plugin_settings.json
    script=''${activation//"${desktopHome.xdg.configHome}/dms/plugin_settings.json"/$settings}
    eval "$script"
    jq -e '. == { ${id}: { enabled: true } }' "$settings"
    echo '{"other":{"enabled":true},"${id}":{"selectedDeviceId":"phone"}}' > "$settings"
    eval "$script"
    jq -e '. == {
      other: { enabled: true },
      ${id}: { selectedDeviceId: "phone", enabled: true }
    }' "$settings"
    echo '{"${id}":{"enabled":false}}' > "$settings"
    eval "$script"
    jq -e '.${id}.enabled == false' "$settings"

    # Only the command line is installed, and it reaches the headless daemon.
    [ "$(ls ${cli}/bin)" = kdeconnect-cli ]
    export HOME=$TMPDIR/home XDG_RUNTIME_DIR=$TMPDIR/runtime
    mkdir -p "$HOME" "$XDG_RUNTIME_DIR"
    chmod 700 "$XDG_RUNTIME_DIR"
    export XDG_DATA_DIRS=${cli}/share
    # Qt otherwise drops its warnings when the output is not a terminal.
    export LANG=C.UTF-8 QT_FORCE_STDERR_LOGGING=1
    cat > session.sh <<'EOF'
    env $environment $execStart &
    daemon=$!
    until busctl --user status org.kde.kdeconnect > /dev/null 2>&1; do
      kill -0 $daemon
      sleep 0.2
    done
    # The CLI also succeeds when it prints an error instead of an answer.
    timeout 5 ${cli}/bin/kdeconnect-cli --my-id 2>&1 | tee id
    grep -qxE '[0-9a-f_]{32,38}' id
    timeout 5 ${cli}/bin/kdeconnect-cli --list-devices 2>&1 | tee devices
    grep -qx '0 devices found' devices
    if grep -i error id devices; then exit 1; fi
    kill $daemon
    EOF
    timeout 30 dbus-run-session --config-file=${pkgs.dbus}/share/dbus-1/session.conf -- bash -eo pipefail session.sh
    touch "$out"
  ''
