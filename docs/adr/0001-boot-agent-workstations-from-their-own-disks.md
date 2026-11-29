---
status: accepted
---

# Boot agent workstations from their own disks

The existing VM launcher selects the kernel, initrd and system generation for each start, even though the guest already has a persistent root disk. The VM host will bootstrap a bootable disk once. From then on, the virtual workstation selects its own boot generation. After a kernel update inside the VM, stopping and starting it from the host must boot the guest's chosen generation without a host rebuild.

`agent-env create` installs the named workstation's complete configuration from the personal flake onto a new disk. The install can use store paths already available on the VM host. `agent-env start` requires an installed disk and directs the operator to `create` if it is missing. Routine host rebuilds manage the VM's resources independently of building its operating system.

For the transition, the existing personal agent VMs can be installed fresh with new identities. The implementation can omit data migration and key transfer.
