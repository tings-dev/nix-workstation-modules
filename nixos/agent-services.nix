# Compatibility for consumers of the original guest module.
{ lib, ... }:
{
  imports = [
    ./features/private-https.nix
  ]
  ++
    map
      (
        name:
        lib.mkAliasOptionModule
          [ "workstation" "agentEnvironment" "services" name ]
          [ "workstation" "privateHttps" name ]
      )
      [
        "enable"
        "baseDomain"
        "acmeEmail"
        "acmeServer"
        "dnsProvider"
        "dnsCredentialFiles"
        "dnsResolvers"
        "vpnInterfaces"
        "allowDirectHost"
      ];
  workstation.privateHttps.publishers = lib.mkDefault [ "agent" ];
}
