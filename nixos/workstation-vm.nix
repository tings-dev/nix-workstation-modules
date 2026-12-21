{
  config,
  lib,
  pkgs,
  modulesPath,
  ...
}:
let
  vm = config.workstation.vm;
  shares = import ./vm-shares.nix {
    inherit lib;
    definitions = vm.shares;
  };
in
{
  imports = [ (modulesPath + "/profiles/qemu-guest.nix") ];
  options.workstation.vm = lib.mkOption { type = lib.types.submodule ./vm-hardware.nix; };

  config = {
    inherit (shares) assertions;
    boot.loader.grub.device = "/dev/vda";
    boot.kernelParams = [ "console=ttyS0,115200" ];
    boot.loader.grub.extraConfig = ''
      serial --unit=0 --speed=115200
      terminal_input serial console
      terminal_output serial console
    '';
    fileSystems = {
      "/" = {
        device = "/dev/disk/by-label/nixos";
        fsType = "ext4";
      };
    }
    // lib.mapAttrs' (
      tag: share:
      lib.nameValuePair share.destination {
        device = "share-${tag}";
        fsType = "virtiofs";
        options = [
          "nofail"
          "x-systemd.automount"
        ]
        ++ lib.optional (share.access == "read-only") "ro";
      }
    ) vm.shares;
    networking = {
      useDHCP = false;
      useNetworkd = true;
      usePredictableInterfaceNames = false;
      interfaces.eth0.ipv4.addresses = [
        {
          address = "10.83.${toString vm.linkId}.2";
          prefixLength = 30;
        }
      ];
      defaultGateway = {
        address = "10.83.${toString vm.linkId}.1";
        interface = "eth0";
      };
      nameservers = lib.mkDefault [
        "9.9.9.9"
        "149.112.112.112"
      ];
    };
    services.openssh = {
      enable = true;
      hostKeys = [
        {
          path = "/etc/ssh/ssh_host_ed25519_key";
          type = "ed25519";
        }
      ];
    };
    systemd.services.workstation-console-host-key = {
      wantedBy = [ "multi-user.target" ];
      requires = [ "sshd-keygen.service" ];
      after = [ "sshd-keygen.service" ];
      serviceConfig.Type = "oneshot";
      script = ''
        printf 'AGENT_SSH_HOST_KEY %s %s\n' ${lib.escapeShellArg config.networking.hostName} "$(cat /etc/ssh/ssh_host_ed25519_key.pub)" > /dev/ttyS0
      '';
    };
    # The Nixpkgs builder copies the guest closure through a 100 MiB LKL kernel.
    # Populate ext4 when formatting it instead, and preserve root ownership.
    system.build.workstationDisk =
      let
        image = import (modulesPath + "/../lib/make-disk-image.nix") {
          inherit config lib pkgs;
          diskSize = vm.storageMiB;
          format = "qcow2";
          copyChannel = false;
          name = "${config.networking.hostName}-installation";
        };
        formatAndCopy = ''
          mkfs.ext4 -b 4096 -F -L nixos $diskImage -E offset=$(sectorsToBytes $START) $(sectorsToKilobytes $SECTORS)K


          echo "copying staging root to image..."
          cptofs -p -P 1 \
                 -t ext4 \
                 -i $diskImage \
                 $root/* / ||
            (echo >&2 "ERROR: cptofs failed. diskSize might be too small for closure."; exit 1)
        '';
        populate = ''
          (
            set -o pipefail
            ${lib.getExe pkgs.gnutar} --numeric-owner --owner=0 --group=0 -C "$root" -cf - . |
              mkfs.ext4 -d - -b 4096 -F -L nixos "$diskImage" \
                -E offset="$(sectorsToBytes "$START")" "$(sectorsToKilobytes "$SECTORS")K"
          )
        '';
      in
      lib.overrideDerivation image (
        { preVM, ... }:
        assert lib.assertMsg (lib.hasInfix formatAndCopy preVM)
          "The Nixpkgs disk image builder changed. Review the ext4 population override.";
        {
          preVM = lib.replaceStrings [ formatAndCopy ] [ populate ] preVM;
        }
      );
  };
}
