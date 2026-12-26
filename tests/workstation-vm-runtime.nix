# Boot the production disk and host launcher. The flake supplied to create names
# the prebuilt image so this nested host needs neither a network nor a registry.
{ workstation, pkgs }:
let
  keys = import (workstation.inputs.nixpkgs + "/nixos/tests/ssh-keys.nix") pkgs;
  hardware = {
    linkId = 104;
    memoryMiB = 1024;
    storageMiB = 8192;
  };
  project = {
    source = "/srv/project";
    destination = "/home/demo/project";
    access = "read-write";
    hostUid = 1000;
    hostGid = 100;
    guestGid = 100;
  };
  guest = workstation.lib.mkHost (
    { lib, ... }: {
      imports = [
        workstation.nixosModules.workstation-vm
        workstation.nixosModules.workstation-keys
      ];
      networking.hostName = "test-vm";
      workstation.vm = hardware;
      workstation.generatedKeys.users = [ "demo" ];
      users.users.demo = {
        isNormalUser = true;
        extraGroups = [ "wheel" ];
        openssh.authorizedKeys.keys = [ keys.snakeOilEd25519PublicKey ];
      };
      security.sudo.wheelNeedsPassword = false;
      system.stateVersion = "26.05";
      # Install the second system profile from within the guest, using a closure
      # present on its own disk. Changing kernels makes direct host boot observable.
      specialisation.updated.configuration = {
        boot.kernelPackages = lib.mkForce pkgs.linuxPackages_6_12;
        workstation.vm.shares = { inherit project; };
      };
    }
  );
  seed = guest.config.system.build.workstationDisk;
  fixture = pkgs.writeTextDir "flake.nix" ''
    {
      outputs = { self }: let image = "${seed}"; in {
        nixosConfigurations.test-vm.config.system.build.workstationDisk =
          builtins.appendContext image { ''${image}.path = true; };
      };
    }
  '';
in
pkgs.testers.runNixOSTest {
  name = "self-managed-workstation-vm";
  meta.timeout = 1200;
  nodes.host = {
    imports = [ workstation.nixosModules.agent-environments ];
    workstation.virtualMachines.test-vm = hardware;
    specialisation.shared.configuration.workstation.virtualMachines.test-vm.shares = {
      inherit project;
    };
    # A host update that changes only the share's service, as a package update does.
    specialisation.shared-updated.configuration = {
      workstation.virtualMachines.test-vm.shares = { inherit project; };
      systemd.services."workstation-share-test-vm.project".environment.FIXTURE_UPDATE = "1";
    };
    networking.useDHCP = false;
    workstation.agentBootstrapFlake = "path:${fixture}";
    nix.settings.experimental-features = [
      "nix-command"
      "flakes"
    ];
    boot.kernelModules = [
      "kvm-intel"
      "kvm-amd"
    ];
    environment.etc."workstation-test-key".source = keys.snakeOilEd25519PrivateKey;
    virtualisation = {
      additionalPaths = [ seed ];
      cores = 2;
      memorySize = 3072;
      diskSize = 16384;
      qemu.options = [
        "-cpu"
        "host"
      ];
    };
  };
  testScript = ''
    start_all()
    host.wait_for_unit("multi-user.target")
    host.succeed("test -c /dev/kvm")
    host.succeed("install -Dm600 /etc/workstation-test-key /root/.ssh/id_ed25519")
    assert "create" in host.fail("agent-env start test-vm 2>&1")
    host.succeed("agent-env create test-vm", timeout=180)
    host.fail("agent-env create test-vm")
    host.succeed("agent-env start test-vm", timeout=360)
    host.wait_until_succeeds("agent-env trust-host-key test-vm")
    remote = "agent-env ssh --user demo test-vm"
    first = host.succeed(remote + " uname -r").strip()
    key = host.succeed("agent-env public-ssh-key --user demo test-vm")
    assert "age1" in host.succeed("agent-env public-age-key --user demo test-vm")
    host.succeed(remote + " 'echo durable > ~/marker; sudo nix-env -p /nix/var/nix/profiles/system --set /run/current-system/specialisation/updated && sudo /nix/var/nix/profiles/system/bin/switch-to-configuration boot'")
    host.succeed("agent-env stop test-vm && agent-env start test-vm", timeout=450)
    second = host.succeed(remote + " uname -r").strip()
    print(f"Guest-selected kernel changed from {first} to {second}")
    assert first != second and second.startswith("6.12."), (first, second)
    assert "durable" in host.succeed(remote + " 'cat ~/marker'")
    assert host.succeed("agent-env public-ssh-key --user demo test-vm") == key
    host.succeed("agent-env stop test-vm && install -dm750 -o 1000 -g 100 /srv/project")
    original = host.succeed("readlink -f /run/current-system").strip()
    host.succeed(original + "/specialisation/shared/bin/switch-to-configuration test")
    host.succeed("agent-env start test-vm", timeout=360)
    host.succeed(remote + " 'echo shared > ~/project/probe'")
    assert host.succeed("cat /srv/project/probe").strip() == "shared"
    share = "workstation-share-test-vm.project.service"
    invocations = f"systemctl show workstation-vm-test-vm.service {share} -p InvocationID --value"
    before = host.succeed(invocations)
    host.succeed(original + "/specialisation/shared-updated/bin/switch-to-configuration test")
    assert host.succeed(invocations) == before, "a host update restarted the VM or its share"
    host.succeed(f"systemctl is-active workstation-vm-test-vm.service {share}")
    host.succeed(remote + " 'echo updated > ~/project/probe'")
    assert host.succeed("cat /srv/project/probe").strip() == "updated"
    host.succeed("agent-env stop test-vm && agent-env start test-vm", timeout=450)
    host.succeed(remote + " 'grep updated ~/project/probe'")
    pid = host.succeed(f"systemctl show {share} -p MainPID --value").strip()
    host.succeed(f"grep -z FIXTURE_UPDATE=1 /proc/{pid}/environ")
    host.succeed("agent-env stop test-vm")
    assert host.succeed("systemctl show workstation-vm-test-vm -p Result --value").strip() == "success"
    host.succeed(original + "/bin/switch-to-configuration test")
    host.succeed("agent-env start test-vm", timeout=360)
    host.fail(remote + " 'cat ~/project/probe'")
    host.succeed("agent-env delete test-vm", timeout=150)
    host.fail("agent-env start test-vm")
  '';
}
