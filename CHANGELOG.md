# Changelog for edge-cloudinit-utility-vm

All notable changes to this blueprint are recorded here. The version is also
the catalog revision to upload the blueprint as (see the README).

## 1.3.0.0 - 2026-12-13

VMs that move between the nodes of a DDPC cluster. Same input and capability
names as 1.2.0.0.

- Fixed: after a VM moved to another node, updates couldn't reach it ("Error
  reading SSH protocol banner"), because the node was stored at install. Every
  update now looks up the node the VM runs on (`vm/scripts/get_proxy.py`) and
  refreshes the `proxy_target_id` capability. If the lookup fails, the stored
  node is used, with a warning.
- Added: `mgmt-lease-watch`, a small service in the VM. Each node gives the VM
  a different management address, and the VM isn't told when it moves, so it was
  out of reach for up to an hour, on the right node too. The service notices
  the move within seconds and renews the address. It only touches the management
  interface. `vm/scripts/get_vm_info.sh` sets it up at install and at every
  update, without a reboot. It needs systemd-networkd and passwordless sudo;
  without them the VM works as before and the log says why it isn't set up.
- Added: protection against losing the management NIC. On DDPC 4.4, a VM whose
  first change (CPU, memory, disk, NIC) comes after a move loses that NIC for
  good, and no blueprint can reach it any more. One change before the move
  prevents it. At install, a VM that can move now gets one update that changes
  nothing, after cloud-init has finished (`vm/scripts/keep_mgmt_nic.py`). **This
  restarts the new VM once** and adds less than a minute. It never fails an
  install.
- Added: an update that would cost a moved VM its management NIC is refused with
  the reason, and the VM stays as it is. This concerns VMs created by 1.2.0.0 and
  earlier that moved before they were ever changed.

## 1.2.0.0 - 2026-10-31

Deployment updates (Day-2). Same input and capability names as 1.1.0.4, so parents
built for 1.1 work with it.

- Fixed: the VM's drift check always reported drift (the edge-plugin's own
  check is synthetic). Every update sent the VM a no-op update, which reboots
  it or never completes, and the deployment stayed "drifted" afterwards, which
  failed the parent's update. A real check (`vm/scripts/vm_check_drift.py`)
  compares the requested VM config with the one last applied.
- Added: after a VM update, `update_postapply` reads the VM record from the
  Endpoint and fails the update if the change wasn't applied
  (`vm/scripts/vm_postupdate.py`).
- Fixed: the IP capabilities (`vm_primary_ip`, `tap_ip`, `vm_add_nics`) went
  stale after an update. `get_vm_info.sh` now saves them as one top-level
  runtime property (nested writes are dropped in update operations).
  `vm_add_nics` is now a list (or "N/A") instead of a string.
- Added: `cloudinit` and `format_serial_ports` report no drift (they only
  apply when the VM is created), so an update never reinstalls them.
- Added: refused updates fail with the reason and leave the VM as it is. A
  user's update that changes a utility deployment created by a parent
  blueprint (label `csys-component=true`) is refused: update the parent
  instead. An update with no change is allowed, to repair a deployment left
  in "failed update". In a standalone deployment, a disk that would shrink is
  refused (the Endpoint can't shrink disks). The VM's drift check skips the VM
  in these cases and `update_guard` fails the update; with "Run automatic
  reinstall" the guard is reinstalled and fails the same way. Updates started
  by the parent never fail here, so a refused change can never make the
  parent recreate the VM.
- Changed: inputs have display groups, labels, descriptions and constraints
  with error messages. Only inputs the edge-plugin can change on a running VM
  are updatable: vCPUs, memory, OS disk size (grow only), network settings
  (segment and NAT rules), USB devices and additional disks.
- Changed: `CHANGELOG.yaml` is now `CHANGELOG.md`.

## 1.1.5.0

Release and tag restructure (2026-11-01). No code change.

- The `rel-4.2.0.0` tag is now `1.1.5.0`, on the same commit (`77b5644`): the
  snapshot tested on DAP 2.0.0.1 with DDPC 4.2.0.0. That code predates this
  changelog and the version labels.
- The `rel-4.3.0.0` tag (1.1.0.4) is removed; 1.2.0.0 is the release for DAP
  2.1.1.0 with DDPC 4.3.0.0.
- Tags are now blueprint versions. Each has a GitHub release named after the
  DAP and DDPC versions it was tested on, with an upload-ready zip.

## 1.1.0.4

- Return the configured VM name from the `vm_name` capability using the
  current VM configuration schema and centralize plugin imports.
