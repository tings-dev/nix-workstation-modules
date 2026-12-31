# System half of the terminal-dev profile: a host used entirely through a
# terminal for development. Users on it import the home half.
#
# The host supplies its platform, accounts, the NetBird management endpoint
# and network, and the private HTTPS domain and DNS credentials. VPN login is
# a manual step.
{ lib, pkgs, ... }:
{
  imports = [
    ../common.nix
    ../features/dev.nix
    ../features/kdeconnect.nix
    ../features/workstation-vpn.nix
    ../features/workstation-keys.nix
  ];

  # SSH sessions can use Ghostty's terminal capabilities.
  environment.systemPackages = [ pkgs.ghostty.terminfo ];

  workstation.vpn = {
    tailscale.enable = lib.mkDefault true;
    netbird.enable = lib.mkDefault true;
  };
  workstation.privateHttps.enable = lib.mkDefault true;
}
