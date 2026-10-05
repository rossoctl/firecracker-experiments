# kata backend — installation and system prerequisites

This directory contains the kata-containers backend for fctest
(`kata.sh`, the `fc_vm_*` API). kata runs each VM as a pod sandbox driven
by containerd + nerdctl: every "VM" is a nerdctl container using the
`io.containerd.kata.v2` runtime, which spawns a
`containerd-shim-kata-v2` → `qemu-system-x86_64` + `virtiofsd` triple
per pod.

## Installation

### Tested versions

| Component | Version | Note |
|---|---|---|
| Ubuntu | 24.04.4 LTS | kernel 6.8.0-138-generic |
| kata-containers | 3.32.0 | static tarball → `/opt/kata` |
| containerd | v2.4.1 | from `containerd/containerd` releases, `/usr/local/bin` |
| nerdctl | 2.4.0 | `/usr/local/bin` |
| guest image | `docker.io/library/alpine:latest` | pulled via nerdctl |

### kata-containers (static tarball)

kata ships as a self-contained static tarball containing the shims,
hypervisors (qemu, cloud-hypervisor, firecracker), kernels/initrds and
default configs — no package-manager dependency needed:

```
kata_version=3.32.0
kata_tarball="kata-static-${kata_version}-x86_64.tar.xz"

curl -LO "https://github.com/kata-containers/kata-containers/releases/download/${kata_version}/${kata_tarball}"
sudo tar -xvf "${kata_tarball}" -C /
```

The tarball unpacks to `/opt/kata`. Then expose the CLIs on PATH:

```
sudo ln -sf /opt/kata/bin/containerd-shim-kata-v2 /usr/local/bin/
sudo ln -sf /opt/kata/bin/kata-runtime /usr/local/bin/
```

### containerd and nerdctl

Install containerd v2.x and nerdctl 2.x (standard static release
tarballs into `/usr/local/bin`, or distribution packages at these
versions or newer). Register the kata runtime with containerd — add to
`/etc/containerd/config.toml`:

```toml
[plugins.'io.containerd.cri.v1.runtime'.containerd.runtimes.kata]
  runtime_type = 'io.containerd.kata.v2'
  runtime_path = '/opt/kata/bin/containerd-shim-kata-v2'
  privileged_without_host_devices = true
  pod_annotations = ["io.katacontainers.*"]
  [plugins.'io.containerd.cri.v1.runtime'.containerd.runtimes.kata.options]
    ConfigPath = '/opt/kata/share/defaults/kata-containers/configuration.toml'
```

Restart and verify:

```
sudo systemctl restart containerd
nerdctl run --rm --runtime io.containerd.kata.v2 docker.io/library/alpine uname -m
```

### Guest image

```
sudo nerdctl pull docker.io/library/alpine
```

`kata.sh` references the image as `docker.io/library/alpine`; adjust
`fc_vm_create` if a different image/tag is used.

## System changes

Everything below is a one-time host setup that the default
OS/containerd configuration does not provide; the stock limits wall
out the tests at a few hundred VMs.

### 1. inotify instances (hard requirement)

kata daemons run as root and each pod's shim/virtiofsd triple holds
several inotify instances. The default limit (128) is charged **per
UID**, so root's budget covers every kata VM on the host. At the
default ~2.7 instances per VM the pool is exhausted around ~47 VMs —
the first wall we hit. Symptom: `failed to create shim task: Creating
watcher returned error too many open files` from nerdctl.

Raise the limit persistently:

```
# /etc/sysctl.d/99-inotify.conf
fs.inotify.max_user_instances = 8192

# apply now
sudo sysctl --system
```

Verify: `sysctl fs.inotify.max_user_instances` → 8192. Live per-root
usage can be sampled with `bin/katawatch.sh` (column `inotify_root`).

### 2. No networking (`--network none`) — default in kata.sh

The workload containers only run `uptime` and the fc/qemu/smolvm
backends give their VMs no network either, so `fc_vm_create` passes
`--network none` to nerdctl. This is both a fairness fix and a hard
scaling limit removed:

- nerdctl's default `bridge` network is **10.4.0.0/24 → 254
  allocatable IPs**. A kata container **holds its CNI IP from `start`
  until `rm`** — workload exit does not release it — and the latency
  test holds all N containers of a batch simultaneously, so any batch
  with N ≥ ~250 hits `failed to call cni.Setup: ... no IP addresses
  available in range set: 10.4.0.1-10.4.0.254` mid-batch.
- The fix removes the ceiling entirely (0 IP allocations per VM). If
  networked kata is ever needed, create a wider subnet instead of
  falling back to the default bridge:

  ```
  sudo nerdctl network create --subnet 10.5.0.0/16 katatest-net
  # kata.sh: --network katatest-net instead of --network none
  ```

### 3. Open-file limits (raise if pushing past ~500 VMs)

Each kata pod is a shim + qemu + virtiofsd triple, roughly 8–10 fds
per VM held inside containerd. The containerd default
(`LimitNOFILE=524288`) has been fine for our runs (well under 2,000
VMs); `sudo ls /proc/$(pidof containerd)/fd | wc -l` in katawatch's
`ctrd_fds` column shows live usage. If the count ever approaches the
limit, raise it with a drop-in:

```
# /etc/systemd/system/containerd.service.d/limits.conf
[Service]
LimitNOFILE=1048576

sudo systemctl daemon-reload
sudo systemctl restart containerd
```

(Also ensure the shell running the tests has a raised `ulimit -n`; the
test driver itself forks a nerdctl per VM operation.)

### 4. KVM access

qemu needs `/dev/kvm` — the box already exposes it (this is the same
requirement as the fc and qemu backends).

## Benign error noise (do not chase)

These journal/terminal messages appear on **every healthy kata run**
and are normal teardown chatter, not failures:

- `Block device not supported` — ~10 per sandbox during device
  teardown, double-logged through the containerd and kata journal
  tags.
- `QEMU exited with an error: signal: killed` — kata's normal stop
  path: after the workload exits, the shim SIGKILLs qemu to tear the
  VM down. Correlates 1:1 with clean `Exited (0)` containers.
- `Could not read qemu pid file` — same teardown, after qemu is gone.
- `async network rescan failed — container may lack networking` —
  expected with `--network none`: kata's post-start netns rescan finds
  no interface.
- `forward signal child exited, error="Sandbox not running"` — rare
  race between nerdctl's attach-mode signal forwarder and kata's fast
  teardown; cosmetic. `fc_vm_wait` redirects nerdctl's stderr so this
  no longer reaches the terminal.

A run is healthy if containers report `Exited (0)` and there are no
`level=fatal` journal entries. `bin/katawatch.sh` samples per-second
shim/qemu/virtiofsd/inotify/RAM/fd counters to a CSV for diagnosis.

## Not changed (knobs worth knowing)

- `default_memory = 2048` (MiB) in
  `/opt/kata/share/defaults/kata-containers/configuration.toml` —
  per-VM **cgroup reservation**. Actual touched memory is ~13 MB/VM
  for the alpine/uptime workload, so the 50 GB memory ladder climbs
  far below reservation. Reduce this (or pass an explicit memory
  limit per container) if reservation ever becomes the binding
  constraint.
- `default_vcpus = 1`, `shared_fs = "virtio-fs"` — stock values, left
  as-is.

## Leaked-IP cleanup (pre-`--network none` runs only)

Containers killed uncleanly before the `--network none` change could
leave orphaned CNI IP allocations (IP files in
`/var/lib/cni/networks/bridge/` whose holder IDs no longer exist).
Release them with:

```
sudo rm -f /var/lib/cni/networks/bridge/10.4.0.{157,158,159,160}
sudo nerdctl ps -aq | xargs -r sudo nerdctl rm -f
```

`kata/cleanup.sh` reaps all test containers if a run is aborted.
