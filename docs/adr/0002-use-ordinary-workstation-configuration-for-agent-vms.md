---
status: accepted
---

# Use ordinary workstation configuration for agent VMs

The personal configuration repository declares each named workstation, its accounts, and its feature selections. `workstation-modules` supplies the reusable features and VM support. In `my-workstations`, the usual interactive account for an agent VM will be `markus`. Coding agents started under that account have its guest administration privileges. An operator can also declare an unprivileged `agent` account for work that needs fewer permissions.

The VM host can explicitly share its workstation configuration checkout read-write. Edits from either workstation then affect the files both use for their next rebuild. With no such share, the user sets up a checkout inside the VM as they would on a new laptop.
