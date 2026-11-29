{ lib, ... }:
{
  imports = [
    ./features/workstation-vpn.nix
    (lib.mkAliasOptionModule
      [ "workstation" "agentEnvironment" "vpn" "tailscale" "enable" ]
      [ "workstation" "vpn" "tailscale" "enable" ]
    )
  ]
  ++
    map
      (
        name:
        lib.mkAliasOptionModule
          [ "workstation" "agentEnvironment" "vpn" "netbird" name ]
          [ "workstation" "vpn" "netbird" name ]
      )
      [
        "enable"
        "managementURL"
        "ipv4Network"
      ];
}
