# Edge Cloudinit Utility VM Blueprint
Utility blueprint for edge-cloudinit-linux multi-vm deployments. 
This blueprint can be used stand-alone or deployed as a ServiceComponent

## Features
- Deploys a VM using edge-plugin NativeEdgeVM component
- Supports cloudinit config
- Supports multiple disk and network configurations
- gathers proxy connection and VP IP details

## Versions and upload

Upload this blueprint with the name **`edge-cloudinit-utility-vm`** and the
**revision equal to its version** (top of `CHANGELOG.md`, also the `version`
label), for example `1.3.0.0`. Parent blueprints pin the exact revision they
were tested with (`Utility VM Blueprint Revision` in edge-cloudinit-linux), so
uploading a newer revision doesn't change running VMs until their parent is
updated to it.

Versions are `MAJOR.MINOR.PATCH.BUILD`. Within a MAJOR the inputs and
capabilities only grow (MINOR adds, PATCH fixes, BUILD is docs only), so a
parent built for 1.2 works with any later 1.x revision.

The release page of edge-cloudinit-linux has a package that uploads that
blueprint and this one together, with the right names and revisions.

## Compatibility Matrix

| Release | DAP | DDPC | Blueprint version |
|---|---|---|---|
| [`1.3.0.0`](https://github.com/tme-tech-ops/edge-cloudinit-utility-vm/releases/tag/1.3.0.0) | 2.1.1.3 | 4.4.0.0 | 1.3.0.0 |
| [`1.2.0.0`](https://github.com/tme-tech-ops/edge-cloudinit-utility-vm/releases/tag/1.2.0.0) | 2.1.1.0 | 4.3.0.0 | 1.2.0.0 |
| [`1.1.5.0`](https://github.com/tme-tech-ops/edge-cloudinit-utility-vm/releases/tag/1.1.5.0) | 2.0.0.1 | 4.2.0.0 | 1.1.5.0 |

Download the zip attached to the release that matches your DAP and DDPC versions (not "Source code"); its notes give the blueprint name, revision and upload order.

## Requirements
This blueprint must be deployed with a VM image that supports ssh login to a shell environment via ssh-key authorization. The ssh authorized_keys must be pre-created on the VM. For that reason it is easiest to use this VM with a cloudinit configuration and pass the ssh public key info at runtime to the cloudinit config and the ssh private key for ssh authentication during vm_info.

**Required Inputs**
- service_tag
- name
- image
- disk
- ssh_private_key_secret

**Requirements for edge-cloudinit-linux blueprint**
- when using with the `edge-cloud-init-linux` top-level blueprint, by default it looks for the blueprint named `edge-cloudinit-utility-vm`. If uploading this utility blueprint with a different name, make sure to update `Utility VM Blueprint Name` input accordingly

## Updating a deployment

**A utility deployment created by a parent blueprint** (edge-cloudinit-linux,
rke2-tech-ops multi-node; label `csys-component=true`) **is updated through its
parent.** An update started on the utility deployment itself that changes
something fails with "This VM is managed by the parent deployment ..." and the
VM stays as it is, because the parent's next update would send its own values
back. A utility deployment left in "failed update" while an app is deployed on
it can't be healed by its parent (DAP refuses the heal); repair it with
**Heal** and **Force** on the utility deployment itself, or an update with no
changes and Force (allowed, because it changes nothing).

A standalone utility deployment can be updated directly. Only these inputs can
change on a running VM; everything else is set when the VM is created:

| Input | Change | Notes |
|---|---|---|
| `cpu`, `memory` | up or down | The VM reboots. |
| `storage` | grow only | The Endpoint refuses to shrink a disk. The root file system grows at boot. |
| `network_settings` | segment, NAT port-forward rules | The VM reboots and keeps its MAC; with DHCP it gets an address on the new segment. Don't add or remove NICs (the guest's netplan matches NICs by name). |
| `usb` | add or remove | The VM reboots. |
| `additional_disks` | add, grow, remove | Removing a disk deletes it and its data. |

- A disk can only grow. An update with a smaller disk fails with "Disks can
  only grow" and the VM stays as it is, with or without "Run automatic
  reinstall".
- Keep **Run automatic reinstall** unchecked anyway: if the Endpoint refuses a
  change this blueprint doesn't check for, the orchestrator would delete and
  recreate the VM.
- If an app is deployed on the VM (it is the "Deploy On" target), tick
  **Force**: DAP refuses updates of a deployment that others depend on.
- After a failed update, the deployment keeps the new input values. Run another
  update with the values the VM really has.

## VMs that move between cluster nodes

On a DDPC cluster, a VM with its disks on the shared datastore can move to
another node. Three things keep it reachable and changeable:

- **Every update looks up the node** the VM runs on, and refreshes the
  `proxy_target_id` capability.
- **`mgmt-lease-watch`, a service in the VM,** renews the management address
  within seconds of a move. Each node gives the VM a different one, and the VM
  isn't told. The service is set up at install and at every update, without a
  reboot. It needs systemd-networkd (the Ubuntu default), DHCP on the
  management interface and passwordless sudo for the VM user. Without them, the
  VM may be out of reach for up to an hour after a move, and the log says why
  the service isn't there. Look at it in the VM with
  `journalctl -u mgmt-lease-watch`.
- **One update that changes nothing, at install.** On DDPC 4.4, a VM whose
  first change comes after a move loses its management NIC for good. A VM that
  was changed once before the move keeps it. This update restarts the VM once,
  after cloud-init has finished. VMs that can't move don't get it (standalone
  Endpoint, or a disk on a node's own datastore).

**VMs created by 1.2.0.0 or earlier:**

- Update them to 1.3.0.0 to get the lookup and the service. If the VM has just
  moved, wait up to an hour first, until it can be reached again.
- This update doesn't restart the VM, so it doesn't protect the management NIC.
  Change such a VM once (for example its vCPUs) while it is still on its first
  node.
- If it has already moved and was never changed, this blueprint refuses to
  change it. Deploy a new VM if you need other settings. It can't detect a VM that
  moved and came back to its first node, so don't change that one either.

Apps on the VM that store the node themselves need their own lookup.

## Example ServiceComponent definition for an upstream blueprint

```
node_templates:
  vm:
    type: dell.nodes.ServiceComponent
    properties:
      resource_config:
        blueprint:
          external_resource: true
          id: { get_input: utility_blueprint_id }
          revision_id: { get_input: utility_blueprint_revision }
        deployment:
          inputs:
            service_tag: { get_environment_capability: ece_service_tag }
            name: { get_input: vm_name }
            image: { get_attribute: [binary_image, binary_details, extra, artifact_id] }
            os_type: { get_input: os_type }
            cpu: { get_input: vcpus }
            memory: { get_input: memory_size }
            storage: { get_input: os_disk_size }
            disk: { get_input: datastore_name }
            disk_controller: { get_input: disk_controller }
            hardware_options.vTPM: { get_input: hardware_options.vTPM }
            hardware_options.secure_boot: { get_input: hardware_options.secure_boot }
            hardware_options.firmware_type: { get_input: hardware_options.firmware_type }
            enable_management: { get_input: enable_management }
            network_settings: { get_input: network_settings }
            cloudinit: { get_attribute: [cloudinit, cloudinit_config] }
            vm_user_name: { get_input: vm_user_name }
            ssh_private_key_secret:
              concat:
                - get_attribute: [ssh_keys, secret_key_name]
                - "_private"
            vm_hostname: { get_input: vm_hostname }
            additional_disks: { get_input: additional_disks }
```

## Enhancements
- Enable pcie passthrough - TBD