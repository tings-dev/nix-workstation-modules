# Graphical development applications, independent of the chosen desktop session.
modules@{ inputs, ... }:
{ lib, pkgs, ... }:
let
  agents = inputs.llm-agents.packages.${pkgs.stdenv.hostPlatform.system};
in
{
  imports = [
    (modules.load ./dev.nix)
    (modules.load ./desktop.nix)
    ../programs/zed.nix
    ../programs/pycharm.nix
    (modules.load ../programs/herdr.nix)
  ];

  # The desktop app uploads its packaged browser payloads to remote hosts.
  workstation.dev.orca = lib.mkDefault (
    import ../../pkgs/orca-remote-payload.nix {
      inherit (pkgs) jq;
      upstreamOrca = agents.orca;
    }
  );

  home.packages = [
    agents.chatgpt
    agents.claude-desktop
    agents.herdr-app
    agents.t3code-desktop
    pkgs.datagrip
  ];
}
