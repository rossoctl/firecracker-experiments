# tp2 — Thin-Provisioning Storage Layer API

## Overview

tp2 provides copy-on-write block storage for firecracker microVMs using
device-mapper thin provisioning. A single "golden" rootfs image (thin device 0)
is snapshotted per VM; each snapshot gets its own dm device node.

### Configuration

The pool name is controlled by the environment variable `FC_DISK_POOL`
(default: `fc-disk`). All naming below uses `$POOL` as shorthand for its value.
The C binaries require it as an explicit `-p <pool_name>` argument (no default).

### Naming conventions

| Entity | Name / Path |
|---|---|
| Thin pool | `/dev/mapper/$POOL` (data + metadata) |
| Base rootfs (device 0) | `/dev/mapper/$POOL-base-rootfs` |
| Snapshot for volid V | `/dev/mapper/$POOL-snap-V` |
| Device node for volid V | `/dev/dm-(V+100)` (minor = volid + 100) |
| Pool data backing file | `<snapshotdir>/$POOL-data.img` (20 GB sparse) |
| Pool metadata backing file | `<snapshotdir>/$POOL-meta.img` (64 MB sparse) |

### Constants

- `ROOTFS_SECTORS` = 5 GB in 512-byte sectors (5 × 1024 × 1024 × 2)
- `VOLID_MIN` = 1, `VOLID_MAX` = 9999
- Minor number = volid + 100

---

## Shell API (`tp2/tp2.sh` — source this file)

All functions use `FC_DISK_POOL` (set it before sourcing, or accept the default `fc-disk`).

### `fc_disk_setup <snapshotdir>`

Initialize the thin pool from scratch. Must be called once before any
provisioning. Stores `snapshotdir` in `FC_DISK_SNAPSHOTDIR` for use by
`fc_disk_provision` and `fc_disk_deprovision`. The golden rootfs image
is `<snapshotdir>/rootfs.ext4`.

| Parameter | Description |
|---|---|
| `snapshotdir` | Directory for pool backing files and per-VM working dirs |

**What it does:**
1. Sets `FC_DISK_SNAPSHOTDIR=${snapshotdir}`
2. Creates sparse data (20 GB) and metadata (64 MB) backing files
3. Attaches them as loop devices
4. Creates the `$POOL` thin-pool via `dmsetup create`
5. Creates thin device 0 in the pool (`create_thin 0`)
6. Activates it as `$POOL-base-rootfs`
7. `dd`s the golden rootfs onto it

**Requires:** root (uses `sudo`)

---

### `fc_disk_provision <volid>`

Create a thin snapshot of the base rootfs for one VM. The per-VM working
directory is derived internally as `${FC_DISK_SNAPSHOTDIR}/temp-${volid}`.

| Parameter | Description |
|---|---|
| `volid` | Integer in [1, 9999]. Identifies this snapshot. |

**What it does:** Calls `tp2prov -p $POOL <volid>` (the suid C binary), which:
1. Sends `create_snap <volid> 0` to the pool (snapshots device 0)
2. Activates the snapshot as `$POOL-snap-<volid>` with major/minor pinned
3. Waits for udev to finish (cookie sync)
4. `chown root:kvm` and `chmod 0660` on `/dev/dm-<volid+100>`

**Result:** `/dev/dm-<volid+100>` is ready for firecracker to use as a block device.

---

### `fc_disk_deprovision <volid>`

Tear down a single snapshot.

| Parameter | Description |
|---|---|
| `volid` | The volume to destroy (same integer passed to provision) |

**What it does:** Calls `tp2prov -p $POOL -d <volid>`, which:
1. Waits up to 5 s for `open_count` on the dm device to reach 0 (firecracker must have exited)
2. Removes `$POOL-snap-<volid>` via `DM_DEVICE_REMOVE` (with udev cookie sync)
3. Sends `delete <volid>` to the pool to free the thin device ID

**Errors:** Returns non-zero if the device is still in use after the timeout (-2) or if the dm operations fail (-1).

---

### `fc_disk_finalize <snapshotdir>`

Tear down the entire pool — all snapshots, base device, pool, and loop devices.
Takes the snapshot directory as an explicit argument so it can be called even
when `fc_disk_setup` was never invoked.

| Parameter | Description |
|---|---|
| `snapshotdir` | Same directory passed to `fc_disk_setup` |

**What it does:**
1. Removes all `$POOL*` thin devices
2. Removes `$POOL-base-rootfs`
3. Removes the `$POOL` pool
4. Detaches the loop devices for data and metadata images

Safe to call even if some devices are already gone (errors are suppressed).

---

## C Binary — `tp2prov` / `tp2prov_opt`

Both are suid-root binaries built from `tp2/Makefile`.

### Usage

```
tp2prov -p <pool_name> <volid>        # provision
tp2prov -p <pool_name> -d <volid>     # deprovision
```

`-p <pool_name>` is **required** (no default). The pool name determines all
derived dm names: snapshots are `<pool_name>-snap-<volid>`.

### `tp2prov` (tp2prov.c) — udev-synchronized version

Uses `dm_task_set_cookie` / `dm_udev_wait` for device create and remove.
The cookie guarantees that by the time `tp2prov` returns, udev has finished
processing the device node. Ownership is set after the wait.

### `tp2prov_opt` (tp2prov_opt.c) — no-udev version

Calls `dm_udev_set_sync_support(0)` at startup. No cookies, no semaphores.
Polls `/dev/dm-<minor>` with `stat()` (1 ms interval, 1 s timeout) to wait
for devtmpfs to create the node. Faster but may race with udev rules that
reset ownership.

### Error codes (provision)

| Code | Meaning |
|---|---|
| -11 | Failed to create DM_DEVICE_TARGET_MSG task |
| -12 | `create_snap` message to pool failed |
| -13 | Failed to create DM_DEVICE_CREATE task |
| -14 | Device activation failed |
| -15 | Device node did not appear (opt) / `getgrnam("kvm")` failed (std) |
| -16 | `getgrnam("kvm")` failed (opt) / `chown` failed (std) |
| -17 | `chown` failed (opt) / `chmod` failed (std) |
| -18 | `chmod` failed (opt only) |

### Error codes (deprovision)

| Code | Meaning |
|---|---|
| -2 | Timed out waiting for device to have zero openers (5 s) |
| -1 | DM remove or delete message failed |

---

## MicroVM layer (`microvm/microvm.sh` — source this file)

These functions manage the firecracker process itself. They use the dm device
created by the disk layer as the VM's rootfs block device. All per-VM
functions take only `<vmno>` and derive `fc_dir` as
`${FC_VM_SNAPSHOTDIR}/temp-${vmno}` internally.

### `fc_vm_setup <snapshotdir>`

Initialize state for microvm operations. Must be called once before any
create/resume/wait/destroy calls. Snapshot files are derived as
`<snapshotdir>/snapshot_file.latest` and `<snapshotdir>/snapshot_mem.latest`.

| Parameter | Description |
|---|---|
| `snapshotdir` | Directory containing per-VM working dirs and snapshot files |

**What it does:** Sets `FC_VM_SNAPSHOTDIR`, `FC_VM_SNAPSHOT_FILE`,
`FC_VM_SNAPSHOT_MEM` for use by all subsequent microvm calls.

### `fc_vm_create <vmno>`

Start a firecracker process with communication FIFOs.

| Parameter | Description |
|---|---|
| `vmno` | VM number. Working directory is `${FC_VM_SNAPSHOTDIR}/temp-${vmno}`. |

Creates `firecracker.sock`, `firecracker.fifo0` (stdin), `firecracker.fifo1`
(stdout), writes PID to `firecracker.pid`. Sends `uptime` as initial command
and starts a background process watching for the output.

### `fc_vm_resume <vmno>`

Load a snapshot and resume the VM.

| Parameter | Description |
|---|---|
| `vmno` | VM number. Rootfs device is `/dev/dm-<vmno+100>`. |

Issues three API calls to the firecracker socket: load snapshot (using
`FC_VM_SNAPSHOT_FILE` and `FC_VM_SNAPSHOT_MEM`), patch rootfs drive to
point at `/dev/dm-<vmno+100>`, resume VM.

### `fc_vm_wait <vmno>`

Block until the VM's output monitor (the `sed` watching for `load average`)
exits.

| Parameter | Description |
|---|---|
| `vmno` | VM number |

### `fc_vm_destroy <vmno>`

Kill the VM process (`kill -9`), wait for it to exit, clean up FIFOs and socket.

| Parameter | Description |
|---|---|
| `vmno` | VM number |

### `fc_vm_destroyall`

Reap all accidentally remaining VM processes. Takes no arguments.
Currently an empty stub (`true`) in both `microvm/microvm.sh` and
`qemu/qemu.sh`.

---

## Alternative: qemu VM layer (`qemu/qemu.sh`)

`qemu/qemu.sh` is a **drop-in replacement** for `microvm/microvm.sh`. It
exposes the same five functions (`fc_vm_setup`, `fc_vm_create`,
`fc_vm_resume`, `fc_vm_wait`, `fc_vm_destroy`) with the same
calling convention. Callers switch by sourcing `qemu/qemu.sh` instead of
`microvm/microvm.sh`.

| | microvm (firecracker) | qemu |
|---|---|---|
| Hypervisor | firecracker (API-driven) | qemu-system-x86_64 |
| Snapshot restore | curl to firecracker API socket | `-incoming "exec:cat <statefile>"` |
| Resume | curl PATCH `{"state": "Resumed"}` | `echo "cont"` via monitor socket |
| Rootfs device | `/dev/dm-<vmno+100>` (dm block device) | `rootfs-clone.qcow2` (qcow2 overlay) |
| Output monitor | sed on FIFO watching for `load average` | stub (not yet implemented) |
| Shutdown | `SendCtrlAltDel` via API | `kill` + `wait` on qemu PID |

Kernel, initrd, and VM state file paths are derived from
`FC_VM_SNAPSHOTDIR`.

---

## Full VM lifecycle (calling order)

```
export FC_DISK_POOL="my-pool"                         # set pool name

fc_disk_setup     <snapshotdir>                       # once: pool + base image + FC_DISK_SNAPSHOTDIR
fc_vm_setup       <snapshotdir>                       # once: FC_VM_SNAPSHOTDIR + snapshot paths

# per VM (all paths derived from vmno):
fc_disk_provision   <vmno>                            # create snapshot / overlay
fc_vm_create   <vmno>                            # start VM process
fc_vm_resume   <vmno>                            # load snapshot + resume
fc_vm_wait     <vmno>                            # wait for workload completion
fc_vm_destroy  <vmno>                            # kill VM, clean up
fc_disk_deprovision <vmno>                            # remove snapshot + device

fc_disk_finalize  <snapshotdir>                          # once at end, tears down pool
```

**Important:** `fc_vm_destroy` must complete before `fc_disk_deprovision`
— the dm device must have zero openers. `tp2prov -d` will wait up to 5 s
for this, but the firecracker process should already be terminated.

---

## Alternative: Overlay storage layer (`ovl/ovl.sh`)

`ovl/ovl.sh` is a **drop-in replacement** for `tp2/tp2.sh`. It exposes the
same four functions (`fc_disk_setup`, `fc_disk_provision`, `fc_disk_deprovision`,
`fc_disk_finalize`) with the same calling convention and uses `FC_DISK_POOL` for
all naming. Callers (e.g. `poptest.sh`) can switch by sourcing `ovl/ovl.sh`
instead of `tp2/tp2.sh` with no other changes.

### How it differs from tp2

| | tp2 (thin provisioning) | ovl (dm-snapshot) |
|---|---|---|
| Pool type | dm thin-pool (shared metadata + data) | No pool — each VM gets its own CoW file |
| Golden image | Thin device 0 in the pool | dm linear+zero over a loop-mounted rootfs |
| Per-VM snapshot | `create_snap` in thin pool | `qemu-img create` raw file → losetup → dm snapshot |
| Provisioner | `tp2prov` suid-root C binary (udev sync) | Pure shell (`dmsetup`, `losetup`, `qemu-img`) |
| Deprovision | `tp2prov -d` (waits for zero openers) | `dmsetup remove` + `losetup -d` (no open-count wait) |
| Storage efficiency | Thin pool shares common blocks | Each CoW file is independent |

### Naming conventions (same as tp2)

| Entity | Name |
|---|---|
| Golden image | `/dev/mapper/$POOL-base-rootfs` |
| Snapshot for volid V | `/dev/mapper/$POOL-snap-V` |
| Device node for volid V | `/dev/dm-(V+100)` |
| CoW backing file | `<fc_dir>/overlay.ext4` |

### `fc_disk_setup <snapshotdir>`

Sets `FC_DISK_SNAPSHOTDIR=${snapshotdir}`. Creates the golden image as a dm
linear device backed by a read-only loop mount of the rootfs, with a small
zero-sector pad. Idempotent — skips creation if the device already exists.
Saves the total sector count to `<snapshotdir>/.ovl_snap_sectors` for use
by provision.

### `fc_disk_provision <volid>`

Derives `fc_dir` as `${FC_DISK_SNAPSHOTDIR}/temp-${volid}`. Creates a raw
CoW file (`<fc_dir>/overlay.ext4`), attaches it via losetup, and creates a
dm-snapshot device combining the golden image with the CoW store. The device
node is `/dev/dm-<volid+100>`, owned by `root:kvm` mode `0660`.

### `fc_disk_deprovision <volid>`

Reads the dm table to find the backing loop device, removes the dm-snapshot
device, then detaches the loop. Does not delete the CoW file (cleanup is the
caller's responsibility via `rm -rf` of the fc_dir).

### `fc_disk_finalize <snapshotdir>`

Removes all `$POOL-snap-*` devices, the golden image, and detaches any loop
devices associated with the snapshot directory. Safe to call even if some
devices are already gone.

### Limitations

- No open-count wait on deprovision — the caller must ensure firecracker has
  exited before calling `fc_disk_deprovision`. The tp2 C binary handles this
  with a 5-second poll; ovl relies on `fc_vm_destroy` completing first.
- Each CoW file is independent, so storage is less efficient than thin
  provisioning when many VMs share mostly-identical data.
