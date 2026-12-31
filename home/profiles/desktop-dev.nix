# Home half of the desktop-dev profile. The user supplies identity,
# stateVersion, workstation.repositoryPath and the security-key and
# unattended-key choices.
modules:
{ lib, ... }:
{
  imports = [
    (modules.load ../common.nix)
    ../management.nix
    (modules.load ../features/desktop-dev.nix)
    (modules.load ../features/seat.nix)
    ../features/security-key.nix
    ../features/unattended-key.nix
    ../features/prepared-updates.nix
  ];

  workstation.features.kdeconnect.enable = lib.mkDefault true;

  # The system half allows the shell to ask geoclue2 for a location.
  programs.dank-material-shell.settings.useAutoLocation = lib.mkDefault true;
}
