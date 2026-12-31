# Workstation modules

Import this flake to build an x86_64-linux NixOS host or a standalone Home Manager home. The consumer pins the flake and owns host declarations, user identities, access grants and deployment-specific service addresses.

```nix
nixosConfigurations.laptop = workstation.lib.mkHost ./hosts/laptop;
homeConfigurations.demo = workstation.lib.mkHome ./users/demo.nix;
```

The helpers pass `workstation` to the host and home modules. Import features from `workstation.nixosModules` or `workstation.homeModules`. Individual modules can also be imported into an existing evaluation. Set `workstation.features.syncthing.enable = true` in a home under `mkHost` to configure the user's service, lingering and the host firewall rule. For a standalone home, the host administrator supplies lingering, Tailscale and the firewall rule. Set `workstation.features.codexbar.enable = true` in a home with the Sway seat to show the usage of AI coding providers in the tray.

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

### KDE Connect

The `desktop-dev` profile links a home to a phone with [KDE Connect](https://kdeconnect.kde.org): the daemon, its applications and `kdeconnect-cli`, and the Phone Connect panel in the bar of Dux. The system half opens ports 1714 to 1764 on every interface, because a phone finds the host by broadcasting on their common network. Set `workstation.features.kdeconnect.enable = false` in a home to leave it out.

The `terminal-dev` profile offers the same daemon with only the command line, for a home that enables it:

```nix
workstation.features.kdeconnect.enable = true;
```

It is off by default there, because every program running under the account, including a coding agent, can read the paired phone's notifications and send SMS. The ports are open on the Tailscale and NetBird interfaces only. Broadcasts do not cross a VPN, so add the host by its VPN address in the phone's app, under "Add devices by IP". Then pair from either side, for example with `kdeconnect-cli --list-devices` and `kdeconnect-cli --pair --device ID`.

One host can run KDE Connect for one user only. In a home without a profile, import `homeModules.kdeconnect` and, on NixOS, `nixosModules.kdeconnect`.

### niri

Import `nixosModules.niri` on a host and `homeModules.niri` in a home to add a [niri](https://github.com/niri-wm/niri) session beside the Sway one. Both include the seat, so the two sessions share Dux, the keyboard remapping and the applications. Sway stays the default session; choose niri in the greeter.

```nix
{ workstation, ... }:
{
  imports = [ workstation.nixosModules.niri ];
  home-manager.users.demo.imports = [ workstation.homeModules.niri ];
}
```

The configuration in `home/programs/niri.nix` is a starting point that carries over the Sway keys and window rules where niri has an equivalent. Five named workspaces take the place of the numbered ones: `web`, `work` and `code` on the internal panel, `ref` and `chat` on the external output. niri ties a workspace to one output, so `workstation.niri.externalOutput` names a single one and defaults to the first of `workstation.sway.externalOutputs`. Settings in `~/.config/niri/local.kdl` override the managed configuration and apply as the file is saved. A standalone home needs its OS to provide the niri session and the GNOME portal.

### Builder

Import `nixosModules.builder` on the one host that maintains the pinned inputs of a configuration repository. A daily job works in its own clone under `/var/lib/workstation-builder`: it updates `flake.lock`, builds every `nixosConfigurations` system and the flake checks, and commits and pushes the lock only when all of them succeed. It activates nothing unless `selfActivation` is on. After publishing, it keeps the costly builder-only packages of all hosts as garbage-collector roots: those that no cache the host trusts has signed, that other hosts are able to fetch, and whose own size is at least `keepThresholdMiB` (10 by default). A failed run also keeps the ones it built, until the next run that gets to building. Every run, successful or not, ends with a garbage collection and a trim of the store's filesystem in `workstation-builder-cleanup.service`, and the next run waits for both. A further collection runs daily at 12:00. Both also delete system generations older than 3 days; `nix.gc.options` sets this for the two of them.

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

With `selfActivation = true`, a run that built everything also activates the system it built for the builder itself, unless that system is already running. It does so after publishing and before it releases what it fetched, with a live switch and without building anything again. `nixosConfigurations` must name the builder after its `networking.hostName`. If activation fails, the run counts as failed, but the lock stays published and the kept packages stay. The switch runs as root in `workstation-builder-activate.service`, which a polkit rule lets the job's account start. That account, and anyone who can push to the repository, therefore effectively has root on the builder. A new kernel takes effect at the next reboot, which stays a manual step.

Start a run by hand with `systemctl start workstation-builder` and read it with `journalctl -u workstation-builder`, its activation with `journalctl -u workstation-builder-activate -u nixos-rebuild-switch-to-configuration`, and its closing steps with `journalctl -u workstation-builder-cleanup`. The outcome of the last run is in `/var/lib/workstation-builder/status.json`, and as Prometheus text in `metrics.prom` beside it. If the account has run `gh auth login`, the job uses that token for GitHub.

### Observability

Import `nixosModules.observability` on a host to ship its journal to a Loki push endpoint and its metrics to a Prometheus remote-write endpoint, through Alloy. A host that does not import it sends nothing.

```nix
workstation.observability = {
  logs = {
    url = "https://loki.example.org/loki/api/v1/push";
    usernameFile = "/run/secrets/loki-username";
    passwordFile = "/run/secrets/loki-password";
    tenant = "home"; # optional, sent as X-Scope-OrgID
  };
  metrics = {
    url = "https://metrics.example.org/api/v1/write";
    usernameFile = "/run/secrets/metrics-username";
    passwordFile = "/run/secrets/metrics-password";
  };
  # On the builder: the result of a run, and of the closing steps after it.
  metricFiles.builder = config.workstation.builder.metricsFile;
  metricFiles.builder-cleanup = config.workstation.builder.cleanupMetricsFile;
  revision = self.rev or self.dirtyRev; # of the configuration repository
};
```

The credential files only need to be readable by root; systemd hands them to the service. Every log entry and metric carries the host name as `instance` and as `host`; `labels` adds more. Journal entries have `job="host-journal"` and also carry `unit` and `level`. Metrics have `job="integrations/unix"`, Alloy's name for its host collector.

| Metric | Meaning |
| --- | --- |
| `node_filesystem_avail_bytes` and the other host metrics | Disks, including `/nix`, memory, CPU and network |
| `workstation_system_info{revision}` | Configuration revision the host runs, when `revision` is set |
| `workstation_builder_run_success` | 1 if the builder's last run built everything, published and, with `selfActivation`, did not fail to activate |
| `workstation_builder_activation_success` | 1 if the last run activated the builder's own system, 0 if that failed. Absent if it did not try |
| `workstation_builder_last_success_timestamp_seconds` | When the last successful run finished |
| `workstation_builder_published_info{revision}` | Commit of the last successful run |
| `workstation_builder_host_build_success{built_host}` | 1 if the host built in the last run |
| `workstation_builder_host_last_success_timestamp_seconds{built_host}` | When the host last built |
| `workstation_builder_cleanup_success` | 1 if the closing steps of the last run collected garbage and trimmed the store's filesystem, 0 if one failed or they were stopped |
| `workstation_builder_kept_size_bytes` | Size of the kept packages of the published hosts with their runtime dependencies |
| `workstation_builder_run_duration_seconds` | How long the last run took |
| `workstation_builder_step_duration_seconds{step}` | How long the last run spent on `update` (the lock) and on `check` (the flake checks) |
| `workstation_builder_host_build_duration_seconds{built_host}` | How long the host's build took in the last run. Hosts share most packages, so the first one built carries the common part |

The builder's metrics appear once its two files are listed in `metricFiles`. `host` names the sender on every metric, so the host a build was for is `built_host`. Useful alerts:

```promql
time() - workstation_builder_last_success_timestamp_seconds > 48 * 3600
workstation_builder_host_build_success == 0
workstation_builder_activation_success == 0
workstation_builder_cleanup_success == 0
node_filesystem_avail_bytes{mountpoint="/nix"} / node_filesystem_size_bytes{mountpoint="/nix"} < 0.2
```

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
