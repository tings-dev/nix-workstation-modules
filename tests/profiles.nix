# Fictional hosts built from one platform and one profile, never deployed.
{ workstation }:
let
  user = profile: {
    imports = [ workstation.homeProfiles.${profile} ];
    workstation.repositoryPath = "/home/fixture/workstations";
    home = {
      username = "fixture";
      homeDirectory = "/home/fixture";
      stateVersion = "26.05";
    };
  };
  host =
    name: modules:
    workstation.lib.mkHost {
      imports = modules;
      networking.hostName = name;
      system.stateVersion = "26.05";
      users.users.fixture = {
        isNormalUser = true;
        home = "/home/fixture";
      };
    };
in
{
  desktop-dev = host "fixture-desktop" [
    workstation.nixosPlatforms.physical-zfs
    workstation.nixosProfiles.desktop-dev
    {
      networking.hostId = "8425e349";
      workstation.disk.device = "/dev/disk/by-id/nvme-fixture";
      home-manager.users.fixture = user "desktop-dev";
    }
  ];

  terminal-dev = host "fixture-terminal" [
    workstation.nixosPlatforms.hosted-vm
    workstation.nixosProfiles.terminal-dev
    {
      workstation.vm.linkId = 9;
      workstation.generatedKeys.users = [ "fixture" ];
      workstation.vpn.netbird = {
        managementURL = "https://netbird.example.invalid";
        ipv4Network = "100.90.0.0/16";
      };
      workstation.privateHttps = {
        publishers = [ "fixture" ];
        baseDomain = "envs.example.invalid";
        acmeEmail = "fixture@example.invalid";
        dnsCredentialFiles.CF_DNS_API_TOKEN = "/var/lib/fixture-secrets/dns-token";
      };
      home-manager.users.fixture = user "terminal-dev";
    }
  ];

  proxmox-terminal-dev = host "fixture-proxmox" [
    workstation.nixosPlatforms.proxmox-vm
    workstation.nixosProfiles.terminal-dev
    {
      workstation.proxmox.ipv4 = {
        address = "192.0.2.10/24";
        gateway = "192.0.2.1";
      };
      workstation.generatedKeys.users = [ "fixture" ];
      workstation.vpn.netbird = {
        managementURL = "https://netbird.example.invalid";
        ipv4Network = "100.90.0.0/16";
      };
      workstation.privateHttps = {
        publishers = [ "fixture" ];
        baseDomain = "envs.example.invalid";
        acmeEmail = "fixture@example.invalid";
        dnsCredentialFiles.CF_DNS_API_TOKEN = "/var/lib/fixture-secrets/dns-token";
      };
      home-manager.users.fixture = user "terminal-dev";
    }
  ];

  builder = host "fixture-builder" [
    workstation.nixosPlatforms.proxmox-vm
    workstation.nixosProfiles.terminal-dev
    workstation.nixosModules.builder
    {
      workstation.generatedKeys.users = [ "fixture" ];
      workstation.vpn.netbird = {
        managementURL = "https://netbird.example.invalid";
        ipv4Network = "100.90.0.0/16";
      };
      workstation.privateHttps = {
        publishers = [ "fixture" ];
        baseDomain = "envs.example.invalid";
        acmeEmail = "fixture@example.invalid";
        dnsCredentialFiles.CF_DNS_API_TOKEN = "/var/lib/fixture-secrets/dns-token";
      };
      workstation.builder = {
        repository = "git@git.example.invalid:fixture/workstations.git";
        user = "fixture";
        cache = {
          enable = true;
          signingKeyFile = "/var/lib/fixture-secrets/cache-key";
        };
      };
      home-manager.users.fixture = user "terminal-dev";
    }
  ];
}
