# Workstation modules

Import this flake to build an x86_64-linux NixOS host or a standalone Home Manager home. The consumer pins the flake and owns host declarations, user identities, access grants and deployment-specific service addresses.

```nix
nixosConfigurations.laptop = workstation.lib.mkHost ./hosts/laptop;
homeConfigurations.demo = workstation.lib.mkHome ./users/demo.nix;
```

The helpers pass `workstation` to the host and home modules. Import features from `workstation.nixosModules` or `workstation.homeModules`. Individual modules can also be imported into an existing evaluation. Set `workstation.features.syncthing.enable = true` in a home under `mkHost` to configure the user's service, lingering and the host firewall rule. For a standalone home, the host administrator supplies lingering, Tailscale and the firewall rule.

## Platforms and profiles

A host imports one platform and the system half of one profile. Each user on it imports the home half of the same profile.

```nix
{ workstation, ... }:
{
  imports = [
    workstation.nixosPlatforms.physical-zfs
    workstation.nixosProfiles.desktop-dev
  ];
  workstation.disk.device = "/dev/disk/by-id/nvme-eui.0000000000000000";
  home-manager.users.demo.imports = [ workstation.homeProfiles.desktop-dev ];
}
```

| Kind | Name | For |
| --- | --- | --- |
| Platform | `physical-zfs` | A physical host with one disk and an encrypted ZFS root |
| Platform | `hosted-vm` | A VM whose host is another workstation |
| Platform | `proxmox-vm` | A VM on a Proxmox host, with separate disks for `/nix` and `/home` |
| Profile | `desktop-dev` | Graphical development on a laptop or desktop |
| Profile | `terminal-dev` | Development through a terminal only |

Features under `nixosModules` and `homeModules` remain importable one by one, for a capability that only some hosts need. `nixosModules.workstation-vm` is the earlier name of the `hosted-vm` platform.

### Builder

Import `nixosModules.builder` on the one host that maintains the pinned inputs of a configuration repository. A daily job works in its own clone under `/var/lib/workstation-builder`: it updates `flake.lock`, builds every `nixosConfigurations` system and the flake checks, and commits and pushes the lock only when all of them succeed. It never activates a system. The last two published builds of each host stay registered as garbage-collector roots; a daily collection removes the rest.

```nix
workstation.builder = {
  repository = "git@git.example.org:me/my-workstations.git";
  user = "me"; # its SSH key must be allowed to push
  cache = {
    enable = true; # Harmonia on port 5000, on the NetBird interface only
    signingKeyFile = "/run/secrets/binary-cache-signing-key";
  };
};
```

Start a run by hand with `systemctl start workstation-builder` and read it with `journalctl -u workstation-builder`. The outcome of the last run is in `/var/lib/workstation-builder/status.json`. If the account has run `gh auth login`, the job uses that token for GitHub.

### Updating the other hosts

The other hosts never update `flake.lock` or commit. `njust update` fetches the upstream of the checkout's branch, fast-forwards the checkout to it, and then activates. It stops without activating if the fetch fails, if Git refuses the fast-forward, or if the checkout and its upstream have diverged. A checkout that is only ahead of its upstream is activated as it is. `njust switch` activates the checkout without fetching.

With the `prepared-updates` home feature, a daily job fetches the upstream and builds that commit in a snapshot, leaving the checkout untouched. `njust apply` fast-forwards the checkout to the prepared commit and activates the prebuilt system. It refuses if tracked files have uncommitted changes, or if the checkout has moved past or away from that commit. `njust update-status` shows the prepared commit, whether the checkout can fast-forward to it, and the package changes.

## Virtual workstations

A VM can use the same `mkHost`, user accounts and feature modules as a physical workstation. The host's `agent-env create` installs its private disk once. Subsequent boots, updates and rollbacks use the guest's own NixOS generations. See the [setup and command guide](docs/agent-workstations.md#installing-and-operating-a-workstation).

## Standalone example

The example pins the source tree containing it. When copying the example to another repository, set its workstation input to the cloneable URL of your modules repository.

```sh
nix build --no-write-lock-file ./examples/standalone#homeConfigurations.demo.activationPackage
```

Edit the example's username and home directory before using Home Manager to activate it for a real account.

## Tests

Run `nix flake check` in this checkout to build the module checks. To run
one check, use its name, for example
`nix build --no-link .#checks.x86_64-linux.identity-routing`.
`standalone-home` builds the minimal example. `standalone-workstation-home`
and `integrated-system` exercise the broader fictional workstation.

The agent runtime checks boot disposable VMs. The lifecycle, development,
Herdr, VPN and shared-folder checks require nested KVM. Follow the
[VM storage and cleanup guide](docs/vm-tests.md) before running them.

## Locate and run executables

The shared home commands include `lexe NAME` to list Nixpkgs packages containing
an exact executable name, and `rexe NAME [ARG ...]` to run it in a temporary Nix
shell when there is one match. Multiple matches are printed as `PACKAGE#NAME`;
choose one with, for example, `rexe ripgrep#rg --version`. Non-default outputs
use `PACKAGE^OUTPUT#NAME`. No match or an ambiguous lookup exits nonzero.
These commands use the pinned prebuilt executable index and its matching
Nixpkgs revision; refresh both with `nix flake update nix-index-database` here, then update the module pin in the consuming flake.

## Package channels

The system follows `nixos-unstable`. Pixi and the default Craft apps use
the separately pinned `nixpkgs-packages` input on `nixpkgs-unstable`.
