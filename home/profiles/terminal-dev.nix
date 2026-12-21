# Home half of the terminal-dev profile. The user supplies identity,
# stateVersion and workstation.repositoryPath.
modules:
{
  imports = [
    (modules.load ../common.nix)
    (modules.load ../features/dev.nix)
    ../management.nix
  ];
}
