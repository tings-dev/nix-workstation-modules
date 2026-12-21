# Real temporary Git repos; nix, nix-store and activation commands are fake.
{ pkgs }:
pkgs.runCommand "workstation-builder-tests"
  {
    nativeBuildInputs = with pkgs; [
      python3
      git
      coreutils
    ];
  }
  ''
    python3 ${../.}/tests/test-workstation-builder.py
    touch "$out"
  ''
