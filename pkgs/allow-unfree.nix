{ lib }:
pkg:
builtins.elem (lib.getName pkg) [
  "obsidian"
  "pycharm"
  "slack"
]
