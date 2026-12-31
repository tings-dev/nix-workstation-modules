# Home half of the terminal-dev profile. The user supplies identity,
# stateVersion and workstation.repositoryPath.
modules:
{ lib, ... }:
{
  imports = [
    (modules.load ../common.nix)
    (modules.load ../features/dev.nix)
    ../features/kdeconnect.nix
    ../management.nix
  ];

  # Off unless the user enables it: whoever controls the account, including a
  # coding agent, can use the paired phone.
  workstation.features.kdeconnect.headless = lib.mkDefault true;
}
