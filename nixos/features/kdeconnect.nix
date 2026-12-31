# System support for homes selecting home/features/kdeconnect.nix.
{ config, lib, ... }:
let
  homes = lib.filterAttrs (_: home: home.workstation.features.kdeconnect.enable or false) (
    config.home-manager.users or { }
  );
  headless = lib.filterAttrs (_: home: home.workstation.features.kdeconnect.headless) homes;
  graphical = removeAttrs homes (lib.attrNames headless);

  ports = [
    {
      from = 1714;
      to = 1764;
    }
  ];
  vpnInterfaces =
    lib.optional config.services.tailscale.enable config.services.tailscale.interfaceName
    ++ lib.optional (config.workstation.vpn.netbird.enable or false
    ) config.services.netbird.clients.netbird.interface;
in
{
  config = lib.mkMerge [
    # A phone finds a desktop by broadcasting on the network both are in, so
    # the ports are open on every interface. The home installs the package.
    (lib.mkIf (graphical != { }) {
      programs.kdeconnect = {
        enable = true;
        package = null;
      };
    })

    # A headless host is reached by address, over a VPN only.
    (lib.mkIf (headless != { }) {
      networking.firewall.interfaces = lib.genAttrs vpnInterfaces (_: {
        allowedTCPPortRanges = ports;
        allowedUDPPortRanges = ports;
      });
      # The daemon runs without anyone being logged in.
      users.users = lib.mapAttrs (_: _: { linger = true; }) headless;
    })
  ];
}
