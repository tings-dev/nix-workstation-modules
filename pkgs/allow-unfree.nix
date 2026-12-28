{ lib }:
pkg:
builtins.elem (lib.getName pkg) [
  "datagrip"
  "obsidian"
  "pycharm"
  "slack"
]
