# Workstation modules

This project provides shared configuration for workstations.

## Language

**Workstation**

A physical or virtual host with its own operating-system installation and user environment. A workstation may be used entirely through a terminal.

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
