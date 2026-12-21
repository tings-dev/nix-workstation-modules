# A virtual machine on a Proxmox host, installed once with nixos-anywhere.
# Applying this layout wipes the listed disks completely.
#
# The root disk boots under both SeaBIOS and OVMF. Separate disks for /nix and
# /home can be resized independently on the Proxmox host; the Nix database
# lives on the /nix disk together with the store. Attach the disks to a VirtIO
# SCSI controller with discard enabled, so the weekly trim returns freed
# blocks to thin-provisioned storage.
{ inputs, ... }:
{
  config,
  lib,
  modulesPath,
  ...
}:
let
  cfg = config.workstation.proxmox;
  disk =
    index: description:
    lib.mkOption {
      type = lib.types.nullOr (lib.types.strMatching "/dev/.+");
      default = "/dev/disk/by-id/scsi-0QEMU_QEMU_HARDDISK_drive-scsi${toString index}";
      inherit description;
    };
  dataDisk = device: mountpoint: {
    type = "disk";
    inherit device;
    content = {
      type = "gpt";
      partitions.data = {
        size = "100%";
        content = {
          type = "filesystem";
          format = "ext4";
          inherit mountpoint;
          mountOptions = [ "noatime" ];
        };
      };
    };
  };
in
{
  imports = [
    (modulesPath + "/profiles/qemu-guest.nix")
    inputs.disko.nixosModules.disko
  ];

  options.workstation.proxmox = {
    disks = {
      root = disk 0 "Disk holding the boot partitions and the root filesystem.";
      nix = disk 1 "Disk mounted at /nix, or null to keep the store on the root disk.";
      home = disk 2 "Disk mounted at /home, or null to keep homes on the root disk.";
    };
    ipv4 = {
      address = lib.mkOption {
        type = lib.types.nullOr (lib.types.strMatching "[0-9.]+/[0-9]+");
        default = null;
        example = "10.0.10.50/24";
        description = "Static address with prefix length, or null to use DHCP.";
      };
      gateway = lib.mkOption {
        type = lib.types.nullOr (lib.types.strMatching "[0-9.]+");
        default = null;
        description = "Default gateway for the static address.";
      };
    };
  };

  config = {
    assertions = [
      {
        assertion = cfg.disks.root != null;
        message = "A Proxmox workstation needs a root disk.";
      }
      {
        assertion = (cfg.ipv4.address == null) == (cfg.ipv4.gateway == null);
        message = "Set both workstation.proxmox.ipv4.address and gateway, or neither for DHCP.";
      }
    ];

    disko.devices.disk = {
      root = {
        type = "disk";
        device = cfg.disks.root;
        content = {
          type = "gpt";
          partitions = {
            boot = {
              size = "1M";
              type = "EF02";
            };
            ESP = {
              size = "512M";
              type = "EF00";
              content = {
                type = "filesystem";
                format = "vfat";
                mountpoint = "/boot";
                mountOptions = [ "umask=0077" ];
              };
            };
            root = {
              size = "100%";
              content = {
                type = "filesystem";
                format = "ext4";
                mountpoint = "/";
              };
            };
          };
        };
      };
    }
    // lib.optionalAttrs (cfg.disks.nix != null) { nix = dataDisk cfg.disks.nix "/nix"; }
    // lib.optionalAttrs (cfg.disks.home != null) { home = dataDisk cfg.disks.home "/home"; };

    # disko names the EF02 partition's disk as the GRUB device.
    boot.loader.grub = {
      enable = true;
      efiSupport = true;
      efiInstallAsRemovable = true;
    };
    boot.kernelParams = [
      "console=tty0"
      "console=ttyS0,115200"
    ];

    services.qemuGuest.enable = true;
    services.fstrim.enable = true;

    networking = {
      useDHCP = false;
      useNetworkd = true;
      nameservers = lib.mkIf (cfg.ipv4.address != null) (
        lib.mkDefault [
          "9.9.9.9"
          "149.112.112.112"
        ]
      );
    };
    systemd.network.networks."10-uplink" = {
      matchConfig.Name = "en*";
    }
    // (
      if cfg.ipv4.address == null then
        { networkConfig.DHCP = "ipv4"; }
      else
        {
          address = [ cfg.ipv4.address ];
          routes = [ { Gateway = cfg.ipv4.gateway; } ];
        }
    );

    services.openssh = {
      enable = true;
      hostKeys = [
        {
          path = "/etc/ssh/ssh_host_ed25519_key";
          type = "ed25519";
        }
      ];
    };
  };
}
