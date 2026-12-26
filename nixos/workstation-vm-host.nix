{
  config,
  lib,
  pkgs,
  ...
}:
let
  machines = config.workstation.virtualMachines;
  names = builtins.attrNames machines;
  # Use an instance-specific account for the disk and all QEMU control sockets.
  user = name: "wvm-${name}";
  state = name: "/var/lib/workstation-vms/${name}";
  unit = name: "workstation-vm-${name}";
  shareUnit = name: tag: "workstation-share-${name}.${tag}";
  socket = name: tag: "/run/workstation-shares/${name}/${tag}.sock";
  exports = lib.concatMap (
    name:
    lib.mapAttrsToList (tag: share: {
      inherit name tag share;
    }) machines.${name}.shares
  ) names;
  validate = pkgs.writers.writePython3 "workstation-share-export" { } (
    builtins.readFile ./agent-share-export.py
  );
  qemuArgs =
    name: vm:
    [
      "-name"
      name
      "-machine"
      "q35,accel=kvm"
      "-cpu"
      "host"
      "-smp"
      (toString vm.cpus)
      "-m"
      (toString vm.memoryMiB)
      "-nodefaults"
      "-display"
      "none"
      "-serial"
      "stdio"
      "-monitor"
      "unix:/run/${unit name}/monitor,server=on,wait=off"
      "-drive"
      "file=${state name}/system.qcow2,if=virtio,format=qcow2"
      "-netdev"
      "tap,id=net0,ifname=ae-${name},script=no,downscript=no"
      "-device"
      "virtio-net-pci,netdev=net0,mac=02:00:00:83:00:${
        lib.fixedWidthString 2 "0" (lib.toHexString vm.linkId)
      }"
      "-device"
      "virtio-rng-pci"
    ]
    ++ lib.optionals (vm.shares != { }) [
      "-object"
      "memory-backend-memfd,id=ram,size=${toString vm.memoryMiB}M,share=on"
      "-numa"
      "node,memdev=ram"
    ]
    ++ lib.concatLists (
      lib.mapAttrsToList (tag: _: [
        "-chardev"
        "socket,id=${tag},path=${socket name tag}"
        "-device"
        "vhost-user-fs-pci,chardev=${tag},tag=share-${tag}"
      ]) vm.shares
    );
in
{
  options.workstation.virtualMachines = lib.mkOption {
    type = lib.types.attrsOf (lib.types.submodule ./vm-hardware.nix);
    default = { };
    description = "Disk-booted workstations and the virtual hardware supplied by this host.";
  };
  config = lib.mkIf (machines != { }) {
    assertions = lib.concatMap (
      name:
      (import ./vm-shares.nix {
        inherit lib;
        definitions = machines.${name}.shares;
      }).assertions
    ) names;
    users.groups = lib.genAttrs (map user names) (_: { });
    users.users = lib.listToAttrs (
      map (
        name:
        lib.nameValuePair (user name) {
          isSystemUser = true;
          group = user name;
          extraGroups = [ "kvm" ];
        }
      ) names
    );
    systemd.tmpfiles.rules = lib.concatMap (name: [
      "d ${state name} 0750 root ${user name} -"
      "f ${state name}/disk.lock 0640 root ${user name} -"
    ]) names;
    systemd.network.netdevs = lib.listToAttrs (
      map (
        name:
        lib.nameValuePair "30-agent-${name}" {
          netdevConfig = {
            Kind = "tap";
            Name = "ae-${name}";
          };
          tapConfig.User = user name;
        }
      ) names
    );
    systemd.sockets = lib.listToAttrs (
      map (
        { name, tag, ... }:
        lib.nameValuePair (shareUnit name tag) {
          partOf = [ "${unit name}.service" ];
          socketConfig = {
            ListenStream = socket name tag;
            SocketUser = user name;
            SocketMode = "0600";
            RemoveOnStop = true;
          };
        }
      ) exports
    );
    systemd.services = lib.listToAttrs (
      map (
        name:
        let
          vm = machines.${name};
          tap = "sys-subsystem-net-devices-ae\\x2d${lib.replaceStrings [ "-" ] [ "\\x2d" ] name}.device";
          sockets = map (tag: "${shareUnit name tag}.socket") (builtins.attrNames vm.shares);
        in
        lib.nameValuePair (unit name) {
          description = "Virtual workstation ${name}";
          # A host update stages a new launcher for the next explicit VM start.
          restartIfChanged = false;
          bindsTo = [
            "nftables.service"
            tap
          ];
          requires = sockets;
          after = [
            "nftables.service"
            tap
          ]
          ++ sockets;
          preStart = ''
            if ! test -f ${state name}/system.qcow2; then
              echo 'Missing disk. Run agent-env create ${name}.' >&2
              exit 1
            fi
          '';
          script = "exec ${pkgs.util-linux}/bin/flock --shared --nonblock --no-fork ${state name}/disk.lock ${pkgs.qemu_kvm}/bin/qemu-system-x86_64 ${lib.escapeShellArgs (qemuArgs name vm)}";
          preStop = ''
            if test -S /run/${unit name}/monitor; then
              echo system_powerdown | ${lib.getExe pkgs.socat} - UNIX-CONNECT:/run/${unit name}/monitor || true
              while kill -0 "$MAINPID" 2>/dev/null; do sleep 1; done
            fi
          '';
          serviceConfig = {
            User = user name;
            Group = user name;
            RuntimeDirectory = unit name;
            RuntimeDirectoryMode = "0700";
            TimeoutStopSec = "90s";
            UMask = "0077";
            NoNewPrivileges = true;
            ProtectHome = true;
            PrivateTmp = true;
          };
        }
      ) names
      ++ map (
        {
          name,
          tag,
          share,
        }:
        let
          manifest = pkgs.writeText "workstation-${name}-shares.json" (
            builtins.toJSON (builtins.attrValues machines.${name}.shares)
          );
          mountDir = shareUnit name tag;
        in
        lib.nameValuePair mountDir {
          # QEMU cannot reconnect to a replaced backend, and a changed service
          # would also stop its socket, which the VM requires. A host update
          # stages the new backend for the next VM start.
          restartIfChanged = false;
          # Keep the filesystem backend alive until QEMU has completed ACPI
          # shutdown, including the guest unmounting its virtiofs filesystems.
          before = [ "${unit name}.service" ];
          partOf = [ "${unit name}.service" ];
          serviceConfig = {
            RuntimeDirectory = mountDir;
            RuntimeDirectoryMode = "0700";
          };
          script =
            "exec "
            + lib.escapeShellArgs (
              [
                validate
                manifest
                "/run/${mountDir}"
                (lib.getExe pkgs.virtiofsd)
                "--fd=3"
                "--shared-dir=${share.source}"
                "--sandbox=namespace"
                "--inode-file-handles=never"
                "--cache=never"
                "--modcaps=-mknod:-setfcap"
                "--translate-uid=squash-guest:0:${toString share.hostUid}:4294967295"
                "--translate-gid=squash-guest:0:${toString share.hostGid}:4294967295"
                "--translate-uid=host:${toString share.hostUid}:${toString share.guestUid}:1"
                "--translate-gid=host:${toString share.hostGid}:${toString share.guestGid}:1"
              ]
              ++ lib.optional (share.access == "read-only") "--readonly"
            );
        }
      ) exports
    );
  };
}
