# A physical host booting from one disk with an encrypted ZFS root.
# Applying this layout wipes the disk completely.
#
# The EFI system partition stays unencrypted; every persistent dataset is
# below one native-ZFS encryption root. The host supplies networking.hostId,
# which ZFS requires, and its hardware-specific kernel modules.
{ inputs, ... }:
{ config, lib, ... }:
let
  cfg = config.workstation.disk;
in
{
  imports = [ inputs.disko.nixosModules.disko ];

  options.workstation.disk = {
    device = lib.mkOption {
      type = lib.types.strMatching "/dev/disk/by-id/.+";
      example = "/dev/disk/by-id/nvme-eui.0025384251424c63";
      description = ''
        The system disk, named by a stable identifier. A name such as
        /dev/nvme0n1 is only an enumeration accident.
      '';
    };
    installKeyFile = lib.mkOption {
      type = lib.types.strMatching "/.+";
      default = "/tmp/${config.networking.hostName}-zfs.key";
      description = ''
        Where the installer finds the encryption passphrase. nixos-anywhere
        uploads this file; the pool asks for the passphrase on later boots.
      '';
    };
  };

  config = {
    disko.devices = {
      disk.system = {
        type = "disk";
        inherit (cfg) device;
        content = {
          type = "gpt";
          partitions = {
            ESP = {
              size = "1G";
              type = "EF00";
              content = {
                type = "filesystem";
                format = "vfat";
                mountpoint = "/boot";
                mountOptions = [ "umask=0077" ];
              };
            };
            zfs = {
              size = "100%";
              content = {
                type = "zfs";
                pool = "rpool";
              };
            };
          };
        };
      };

      zpool.rpool = {
        type = "zpool";
        options = {
          ashift = "12";
          autotrim = "on";
        };
        rootFsOptions = {
          mountpoint = "none";
          canmount = "off";
          compression = "zstd";
          xattr = "sa";
          acltype = "posixacl";
        };
        datasets = {
          encrypted = {
            type = "zfs_fs";
            options = {
              mountpoint = "none";
              canmount = "off";
              encryption = "aes-256-gcm";
              keyformat = "passphrase";
              # The hook changes the persistent property before the first reboot.
              keylocation = "file://${cfg.installKeyFile}";
            };
            postCreateHook = ''
              zfs set keylocation=prompt "rpool/$name"
            '';
          };
          "encrypted/root" = {
            type = "zfs_fs";
            mountpoint = "/";
          };
          "encrypted/nix" = {
            type = "zfs_fs";
            mountpoint = "/nix";
          };
          "encrypted/var" = {
            type = "zfs_fs";
            mountpoint = "/var";
          };
          "encrypted/home" = {
            type = "zfs_fs";
            mountpoint = "/home";
          };
        };
      };
    };

    boot = {
      supportedFilesystems = [ "zfs" ];
      loader = {
        systemd-boot.enable = true;
        efi = {
          canTouchEfiVariables = true;
          efiSysMountPoint = "/boot";
        };
      };
      zfs = {
        devNodes = "/dev/disk/by-id";
        forceImportRoot = false;
        requestEncryptionCredentials = true;
      };
    };

    services.zfs.autoScrub.enable = true;
  };
}
