# Agent workstations

This design describes how to operate an agent VM as a self-managed workstation. The personal flake selects the accounts and features for each workstation. [Configuration ownership decision](adr/0002-use-ordinary-workstation-configuration-for-agent-vms.md)

## Operating the VM

- `agent-env create agent-ant` installs the named workstation. `agent-env start agent-ant` boots its existing disk, including the kernel selected inside the VM. [Boot ownership decision](adr/0001-boot-agent-workstations-from-their-own-disks.md)
- `agent-env` continues to list VMs, report their status, start and stop them, and open an SSH session. For the personal VMs the usual login is `markus`. An optional `agent` account can use ordinary unprivileged workstation settings.
- The host provides direct SSH access and permits public internet egress through selected uplinks. By default it blocks guest-initiated access to the host, LAN and sibling VMs. Each workstation can enroll in its own VPNs.
- `agent-env public-ssh-key` and `agent-env public-age-key` return the selected guest user's public identity. The user argument is optional and defaults to the name of the user invoking the command on the VM host. `trust-host-key` identifies the guest's SSH server independently of the login account.
- Automatic SSH and age key creation is selected per user, independently of development tooling. The two personal VMs select it for `markus`. Reading a public key is a read-only operation. Existing workstation identities, including passphrase-protected SSH keys, keep their existing provisioning policy.
- `agent-env switch` invokes the workstation's local activation command against the current checkout and lockfile. `agent-env update` runs `njust update` on the workstation. That command fast-forwards the checkout to its upstream and activates it. The builder host publishes lock updates to the upstream, so the workstation does not update or commit the lockfile. The commands activate only the target workstation.

### Shared folders

Declare each share once in the personal flake with its source on the VM host, mount point in the guest, and access mode. The host uses the declaration to enforce the export. The guest uses it to mount the directory at installation or on a later rebuild. For a planned hardware or share change, stop the VM, apply the host declaration, then start the VM and apply its guest mount configuration. A routine host update leaves a running VM and its shares alone, and stages the QEMU launcher and share services for the next start. The host can withdraw an export independently of a guest rebuild.

For example, Ant can export `/home/markus/projects/my-setup` read-write and `agent-ant` can mount it at the same path. Edits on either workstation affect the same files immediately. A VM can boot with zero shares, in which case the user can set up a workstation configuration checkout inside it.

## Development features

Herdr over SSH, development tools, rootless containers, VPN clients and private HTTPS service registration must be available on physical and virtual workstations. The two personal agent VMs retain these capabilities and use a terminal environment. A virtual workstation can also select desktop features.

### Private HTTPS service registration

The workstation's development configuration can enable HTTPS service registration and name the local users trusted to publish. These users share one service namespace. Each can add, replace or remove any registration in that namespace and point it at a local HTTP backend.

The administrator can configure the base hostname for service URLs, the DNS-01 provider and the protected runtime file supplying its token. For example, the base hostname `agent-ant.envs.frkl.dev` gives the service `web` the URL `https://web.agent-ant.envs.frkl.dev`. The proxy uses a wildcard certificate. An account with unrestricted sudo on the workstation can read the DNS credentials and TLS private keys.

Enabling the feature dedicates TCP port 443 to the development proxy. Its default ingress is loopback and selected VPN interfaces. Additional ingress is explicit, including access over a VM's direct link from its host.

A physical workstation can opt in through its ordinary development module:

```nix
{
  imports = [ workstation.nixosModules.dev ];
  workstation.privateHttps = {
    enable = true;
    publishers = [ "markus" ];
    baseHostname = "dev.example.net";
    vpnInterfaces = [ "tailscale0" ];
    acmeEmail = "admin@example.net";
    dnsProvider = "cloudflare";
    dnsCredentialFiles.CF_DNS_API_TOKEN = "/run/secrets/development-dns-token";
  };
}
```

Provision wildcard DNS for the base hostname and make the runtime token available to the proxy. A publisher running `agent-service register web --port 3000` receives `https://web.dev.example.net`. The application listens on port 3000 on the workstation. The feature also accepts `baseDomain` to derive the base hostname as `<workstation hostname>.<baseDomain>`.

## Future management

Physical and virtual workstations both activate and update their own systems. A future management app can receive status from either kind of workstation and request the same local operations that the operator uses today. The `agent-env` host helper is one caller of those operations. This first implementation can operate entirely through the local commands and SSH.

## Acceptance checks

- Create `agent-ant`, activate a generation with a different kernel inside it, then stop and start it from Ant. Verify the running kernel and system generation match the guest's selection while Ant stays on its original generation.
- Boot a VM with zero shares. Then configure a shared checkout, edit a file through the guest and verify the host sees the edit. Withdraw the host export and verify the guest loses access with its existing system generation.
- Enable private HTTPS on a physical workstation configuration and on a VM configuration. In both, a declared publisher can register a loopback application and reach it by its service URL over a selected interface.

## Installing and operating a workstation

Export the guest with `workstation.lib.mkHost` and import `workstation.nixosModules.workstation-vm` in its system configuration. Set `workstation.vm` there. On the host, import `workstation.nixosModules.agent-environments` and assign the same hardware declaration to `workstation.virtualMachines.<guest-name>`. The host's configuration contains only the hardware values. The guest flake output supplies the installation image when requested.

From the personal checkout on the VM host:

```sh
agent-env create agent-ant
agent-env start agent-ant
agent-env trust-host-key agent-ant
agent-env ssh agent-ant
agent-env public-ssh-key --user markus agent-ant
agent-env switch agent-ant
```

Use `create --flake PATH NAME` to select a different checkout. Creation builds a bootable GRUB/QEMU image as the caller and installs an independent writable copy in `/var/lib/workstation-vms/NAME/system.qcow2`. Each disk contains its own Nix store. Starting an installed workstation requires neither the checkout nor its seed image. To reinstall, explicitly run `agent-env delete NAME` before `create`. Deletion stops that VM and removes its private disk.

During transition, stop the old agent VM before switching its host configuration. Legacy disks under `/var/lib/microvms` are independent of the new disks. A fresh installation generates new identities. Review the new server key on the host console and remove the previous SSH pin for that VM before trusting the replacement.

## Bootstrap a standalone home for `agent`

The personal flake declares the unprivileged `agent` account, its private home and workspace, and incoming SSH keys. Give it ordinary Nix daemon access. Keep the workstation configuration checkout used for privileged rebuilds outside any folder writable by `agent`.

1. Configure guest-local SSH key generation for `agent`, then apply the personal flake on the guest as the administrator. With the `workstation-keys` module, add `agent` to `workstation.generatedKeys.users`. The guest keeps the private key in `/home/agent/.ssh` on its persistent disk.
2. After trusting the VM's SSH host key, retrieve the agent account's outgoing public key from the VM host.

   ```sh
   agent-env public-ssh-key --user agent agent-ant
   ```

   Add the public key as an authentication key to the dedicated GitHub account with access to the private home configuration repository. [Add an SSH key to a GitHub account](https://docs.github.com/en/authentication/connecting-to-github-with-ssh/adding-a-new-ssh-key-to-your-github-account)
3. Seed the repository with a locked flake exporting `homeConfigurations.agent` for `/home/agent`, with `programs.home-manager.enable = true`. The [standalone example](../examples/standalone) shows the `workstation.lib.mkHome` wiring.
4. Open an SSH session with `agent-env ssh --user agent agent-ant`. Save the verified Git host key in the agent account's `~/.ssh/known_hosts`. [GitHub SSH host keys](https://docs.github.com/en/authentication/keeping-your-account-and-data-secure/githubs-ssh-key-fingerprints)

Run the following in a POSIX shell as `agent` once the GitHub key is enrolled. Replace `OWNER` with the repository owner. The command reuses an existing checkout after checking its origin.

```sh
(
  set -eu
  remote='git@github.com:OWNER/agent-home.git'
  checkout="$HOME/.config/home-manager"
  if [ ! -e "$checkout" ]; then
    git clone "$remote" "$checkout"
  fi
  cd "$checkout"
  if [ "$(git remote get-url origin)" != "$remote" ]; then
    printf '%s\n' "Unexpected Git remote for $checkout" >&2
    exit 1
  fi
  activation=$(nix build --no-link --print-out-paths .#homeConfigurations.agent.activationPackage)
  "$activation/activate"
)
```

For later changes, edit the checkout as `agent` and run `home-manager switch --flake ~/.config/home-manager#agent` without sudo. Commit and push changes to back them up. Ordinary reboots use the installed generation. If you replace the VM disk, remove the old authentication key from GitHub, enroll the newly generated public key, and repeat the bootstrap from the backed-up repository.
