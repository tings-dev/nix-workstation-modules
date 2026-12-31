# System support for a niri session beside Sway: the compositor, its session
# entry for the greeter, its systemd units and the GNOME portal it uses for
# screen sharing. Home entrypoints select home/features/niri.nix.
modules:
{ lib, ... }:
{
  imports = [ (modules.load ./seat.nix) ];

  programs.niri.enable = true;

  # nixpkgs proposes niri as the default session at the priority the seat
  # proposes Sway. Sway stays the default; a host can still choose normally.
  services.displayManager.defaultSession = lib.mkOverride 900 "sway";
}
