# Workstation modules

This project provides shared configuration for workstations.

## Language

**Workstation**

A physical or virtual host with its own operating-system installation and user environment. A workstation may be used entirely through a terminal.

**Feature**

A single optional capability, such as development tooling, a desktop session or a VPN client. A capability may require both system and personal settings.

**Profile**

A named composition of **features** for one usage scenario, such as a desktop or a terminal-only development environment. A profile applies either to a **workstation**'s system or to one user's environment on it.

**Platform**

What a **workstation** runs on and boots from: a physical laptop, a virtual machine hosted by a workstation, or a virtual machine on a hypervisor server. A workstation's platform is independent of the profiles selected for it.

**VM host**

The system that provides a virtual **workstation** with compute, storage, network access, and any shared folders. A **workstation** can itself be a VM host.

**Workstation configuration checkout**

The working copy of the user's configuration repository used to manage a **workstation**. Several workstations can use the same checkout.

**Shared folder**

A directory that a **VM host** makes available to a virtual **workstation**. The grant specifies where the directory appears in the guest and whether the guest can change its contents.

**Service namespace**

The DNS subtree assigned to a **workstation** for publishing its development services.

**Service registration**

A mapping from a name in a workstation's **service namespace** to the local HTTP port where an application listens.
