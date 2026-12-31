# KDE Connect: links this home to a phone for files, notifications, SMS and
# remote control. Pairings and the device's identity remain mutable state in
# ~/.config/kdeconnect. On NixOS, the system feature opens the firewall.
#
# A headless home gets the daemon and kdeconnect-cli without the graphical
# applications. home/programs/phone-connect.nix adds the panel to Dux.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  cfg = config.workstation.features.kdeconnect;
  package = config.services.kdeconnect.package;

  # The package also installs graphical applications, and a D-Bus activation
  # file that starts the daemon without the offscreen platform below. The CLI
  # activates the daemon by name on every call, so point that at the service.
  cli =
    pkgs.runCommand "kdeconnect-cli-${package.version}" { meta.mainProgram = "kdeconnect-cli"; }
      ''
        mkdir -p $out/bin $out/share/dbus-1/services
        ln -s ${package}/bin/kdeconnect-cli $out/bin/
        cat > $out/share/dbus-1/services/org.kde.kdeconnect.service <<EOF
        [D-BUS Service]
        Name=org.kde.kdeconnect
        Exec=${pkgs.coreutils}/bin/false
        SystemdService=kdeconnect.service
        EOF
      '';
in
{
  options.workstation.features.kdeconnect = {
    enable = lib.mkEnableOption "KDE Connect, to link this home to a phone";
    headless = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "Whether to run KDE Connect without a graphical session, with only its command line.";
    };
  };

  config = lib.mkIf cfg.enable (
    lib.mkMerge [
      (lib.mkIf (!cfg.headless) {
        services.kdeconnect.enable = true;

        # The user service starts the daemon. Sessions that also run XDG
        # autostart entries would start a second one.
        xdg.configFile."autostart/org.kde.kdeconnect.daemon.desktop".text = ''
          [Desktop Entry]
          Type=Application
          Name=KDE Connect
          Hidden=true
        '';
      })

      (lib.mkIf cfg.headless {
        home.packages = [ cli ];

        # Home Manager's own service waits for a graphical session.
        systemd.user.services.kdeconnect = {
          Unit.Description = "KDE Connect without a graphical session";
          Service = {
            ExecStart = "${package}/bin/kdeconnectd";
            # The daemon aborts if Qt finds no display.
            Environment = [ "QT_QPA_PLATFORM=offscreen" ];
            Restart = "on-failure";
            RestartSec = 5;
          };
          Install.WantedBy = [ "default.target" ];
        };
      })
    ]
  );
}
