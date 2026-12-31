# A complete Sway home session. Select the NixOS seat separately on NixOS.
modules:
{
  config,
  lib,
  pkgs,
  ...
}:
let
  # The units marking a running compositor session of the seat. The niri one
  # is added when a home selects home/features/niri.nix.
  sessions = [
    "sway-session.target"
  ]
  ++ lib.optional config.wayland.windowManager.niri.enable "niri.service";
in
{
  imports = [
    (modules.load ./desktop.nix)
    ../programs/sway.nix
    (modules.load ../programs/dux.nix)
    ../programs/kanata.nix
    (modules.load ../programs/firefox.nix)
    (modules.load ../programs/phone-connect.nix)
    ./codexbar.nix
    ./kdeconnect.nix
  ];

  # Kanata emits F13-F21; Sway reads this keymap to produce German characters.
  xdg.configFile."xkb/keymap.xkb".source = ../configs/xkb/keymap.xkb;
  services.cliphist.enable = true;

  # Wait until the compositor has published its Wayland environment to the
  # user manager: Sway before its session target, niri before it reports ready.
  systemd.user.services.dms = {
    Unit = {
      After = lib.mkForce sessions;
      PartOf = lib.mkForce sessions;
    };
    Install.WantedBy = lib.mkForce sessions;
  };

  home.packages = with pkgs; [
    playerctl
    chromium
    signal-desktop
    slack
    thunderbird
  ];
}
