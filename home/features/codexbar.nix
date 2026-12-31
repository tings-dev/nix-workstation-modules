# CodexBar: usage meters for Codex, Claude and other AI coding providers in
# the tray of the seat. It reads the logins of the provider CLIs in this
# home. The providers shown, the refresh interval and notifications remain
# mutable state in ~/.config/codexbar/linux.json, edited in its Settings window.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  codexbar = import ../../pkgs/codexbar.nix { inherit lib pkgs; };
  placeWindow = pkgs.writeShellApplication {
    name = "place-codexbar-window";
    runtimeInputs = [
      pkgs.sway
      pkgs.jq
    ];
    text = builtins.readFile ../scripts/place-codexbar-window.sh;
  };
  # The compositor sessions the shell runs in, whose tray hosts the meters.
  sessions = config.systemd.user.services.dms.Install.WantedBy;
in
{
  options.workstation.features.codexbar.enable =
    lib.mkEnableOption "CodexBar usage meters for AI coding providers in the tray";

  config = lib.mkIf config.workstation.features.codexbar.enable {
    # The launcher entry opens the windows; the CLI answers `codexbar usage`
    # and `codexbar cost` in a terminal.
    home.packages = [
      codexbar
      codexbar.cli
    ];

    # Its windows are panels opened from the tray, so they float at the top
    # right of the workspace instead of taking a tile. Qt reports the desktop
    # file name as the app_id.
    wayland.windowManager.sway.config.window.commands = [
      {
        criteria.app_id = "com.steipete.CodexBar";
        command = "floating enable, exec ${lib.getExe placeWindow}";
      }
    ];

    # niri places a floating window against a corner of the working area
    # itself. This has no effect unless a home selects the niri feature.
    wayland.windowManager.niri.extraConfig = ''
      window-rule {
          match app-id=r#"^com\.steipete\.CodexBar$"#
          open-floating true
          default-floating-position x=0 y=0 relative-to="top-right"
      }
    '';

    # Takes the place of the XDG autostart entry written by upstream's
    # installer, which nothing in a Sway session runs.
    systemd.user.services.codexbar = {
      Unit = {
        Description = "CodexBar usage meters";
        # Qt needs the Wayland environment the compositor publishes before
        # the shell starts, and the shell reports ready only once it hosts
        # the tray.
        After = sessions ++ [ "dms.service" ];
        PartOf = sessions;
      };
      Service = {
        ExecStart = "${lib.getExe codexbar} --background";
        # Quit in the tray menu exits cleanly and stays stopped until the next
        # session or `systemctl --user start codexbar`.
        Restart = "on-failure";
        RestartSec = 5;
      };
      Install.WantedBy = sessions;
    };
  };
}
