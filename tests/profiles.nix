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
rec {
  desktop-dev = host "fixture-desktop" [
    workstation.nixosPlatforms.physical-zfs
    workstation.nixosProfiles.desktop-dev
    {
      networking.hostId = "8425e349";
      workstation.disk.device = "/dev/disk/by-id/nvme-fixture";
      home-manager.users.fixture = user "desktop-dev";
    }
  ];

  # The desktop profile with a niri session beside its Sway one.
  niri = host "fixture-niri" [
    workstation.nixosPlatforms.physical-zfs
    workstation.nixosProfiles.desktop-dev
    workstation.nixosModules.niri
    {
      networking.hostId = "8425e349";
      workstation.disk.device = "/dev/disk/by-id/nvme-fixture";
      home-manager.users.fixture = {
        imports = [
          (user "desktop-dev")
          workstation.homeModules.niri
        ];
        workstation.features.codexbar.enable = true;
        workstation.sway.externalOutputs = [
          "Fixture Displays Portable 0001"
          "Fixture Displays Portable 0002"
        ];
      };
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

  self-activating-builder = builder.extendModules {
    modules = [ { workstation.builder.selfActivation = true; } ];
  };

  observability = host "fixture-observed" [
    workstation.nixosPlatforms.proxmox-vm
    workstation.nixosProfiles.terminal-dev
    workstation.nixosModules.observability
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
      workstation.observability = {
        logs = {
          url = "https://logs.example.invalid/loki/api/v1/push";
          usernameFile = "/var/lib/fixture-secrets/logs-username";
          passwordFile = "/var/lib/fixture-secrets/logs-password";
          tenant = "fixture-logs";
        };
        metrics = {
          url = "https://metrics.example.invalid/api/v1/write";
          usernameFile = "/var/lib/fixture-secrets/metrics-username";
          passwordFile = "/var/lib/fixture-secrets/metrics-password";
          tenant = "fixture-metrics";
        };
        labels.site = "fixture";
        metricFiles.fixture = "/var/lib/fixture/metrics.prom";
        revision = "0123456789abcdef";
      };
      home-manager.users.fixture = user "terminal-dev";
    }
  ];
}
