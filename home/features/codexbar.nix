# CodexBar: usage meters for Codex, Claude and other AI coding providers in
# the tray of the Sway seat. It reads the logins of the provider CLIs in this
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

    # Takes the place of the XDG autostart entry written by upstream's
    # installer, which nothing in a Sway session runs.
    systemd.user.services.codexbar = {
      Unit = {
        Description = "CodexBar usage meters";
        # Qt needs the Wayland environment Sway publishes before this target,
        # and the shell reports ready only once it hosts the tray.
        After = [
          "sway-session.target"
          "dms.service"
        ];
        PartOf = [ "sway-session.target" ];
      };
      Service = {
        ExecStart = "${lib.getExe codexbar} --background";
        # Quit in the tray menu exits cleanly and stays stopped until the next
        # session or `systemctl --user start codexbar`.
        Restart = "on-failure";
        RestartSec = 5;
      };
      Install.WantedBy = [ "sway-session.target" ];
    };
  };
}
