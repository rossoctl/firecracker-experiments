# space backend — Perplexity SPACE sandboxes driven over SSH

This directory contains the space backend for fctest (`space.sh`, the
`fc_vm_*` API). Every "VM" is a SPACE sandbox — a Firecracker microVM
managed by a [SPACE](https://github.com/perplexityai/SPACE) deployment
(the source checkout lives at `~/repo/perplexityai/SPACE`) — created,
driven and destroyed through the `space-sbxmgr` command line.

Like e2b, nothing runs on the test machine: every `fc_vm_*` call goes
over SSH to `SPACE_HOST` (default `spacetest1`), which hosts the
deployment's kind cluster (`space-local`), and from there via
`docker exec` into `SPACE_NODE` (default `space-local-worker`), the
kind node container that carries `/space/bin/space-sbxmgr`. Every
operation therefore carries an ssh + docker exec overhead on top of
the deployment's own latency — keep that in mind when comparing
latencies with the local backends.

SPACE manages sandbox storage itself, so the backend pairs with
`nostore/nostore.sh` (no-op storage layer), like kata/smolvm/gvisor/e2b.

## Lifecycle mapping

| fctest phase | space-sbxmgr | notes |
|---|---|---|
| `fc_vm_setup` | `templates` (health check) | fails if CLI/deployment/template unreachable |
| `fc_vm_create` | `create --template seed --runtime fc --auto-lifecycle-off` | prints the sandbox label; recorded in `snapshots/space/sbx-<vmno>.id` |
| `fc_vm_resume` | `start --blocking <label>` | records the slot netns + guest IP in `sbx-<vmno>.net` |
| `fc_vm_wait` | ssh `uptime` in the guest | via `sudo nsenter` into the slot netns (see below) |
| `fc_vm_destroy` | `delete --blocking <label>` | |
| `fc_vm_destroyall` | `delete --blocking` per recorded label | never a node-wide sweep |

`fc_vm_create` deliberately does **not** use `--autostart`: warm
network slots are disabled in the kind deployment
(`SPACE_NODEMGR_NETWORK_POOL_TARGET=0` in
`infra/space/kind/charts/space-node-manager-local`), and an autostart
create is rejected outright with "no ready network slots". Create and
start are therefore separate steps, mapped onto fctest's
create/resume split.

## Workload execution

`space-sbxmgr exec` is not usable locally: `SpacedStartProcess`
requires a SPACE API route token, which only the data plane mints.
The backend instead uses the same access path as SPACE's own
`space-ssh` tool (crates/apps/ssh/cli): each sandbox's guest is
reachable at 169.254.0.21 inside the slot's network namespace
(`sns-N`), so `fc_vm_wait` runs, on `SPACE_HOST`:

```
sudo nsenter --net=/proc/<node-pid>/root/run/netns/<sns-N> \
    ssh -i ~/.space-devbox/kind/ssh/sandbox_ed25519 user@169.254.0.21 uptime
```

`nsenter` through the node container's `/proc/<pid>/root` keeps the
host's ssh binary while entering the netns created inside the kind
node. The key is the kind bootstrap key
(`infra/space/kind/scripts/bootstrap.sh`, `~/.space-devbox/kind/ssh/`)
whose public half is baked into the seed template's authorized_keys.

## Prerequisites

| Component | Version | Note |
|---|---|---|
| `SPACE_HOST` | `spacetest1` | ssh key auth (BatchMode) + passwordless sudo from the test machine |
| kind cluster on `SPACE_HOST` | `space-local` | 6 nodes; sandbox workers are `space-local-worker` / `space-local-worker2` |
| `space-sbxmgr` | from the node image | `/space/bin/space-sbxmgr` inside each kind node container |
| `seed` template | published | the only template; check with `space-sbxmgr templates` |

## Configuration

All optional, set in the environment when running the tests:

| Variable | Default | Meaning |
|---|---|---|
| `SPACE_HOST` | `spacetest1` | host with the kind cluster (may be `user@host`) |
| `SPACE_NODE` | `space-local-worker` | kind node container to drive |
| `SPACE_TEMPLATE` | `seed` | sandbox template to create from |
| `SPACE_RUNTIME` | `fc` | runtime selector for create |
| `SPACE_SSH_KEY` | `~/.space-devbox/kind/ssh/sandbox_ed25519` (on `SPACE_HOST`) | guest ssh key |
| `SPACE_GUEST_USER` | `user` | guest ssh user |
| `SPACE_WAIT_RETRIES` | `30` | workload ssh retries (guest sshd boot races) |
| `SPACE_SSH_OPTS` | batch mode, accept-new, 10 s connect timeout | ssh options for `SPACE_HOST` |

## Usage

```
bin/functionaltest.sh -b space
bin/latencytest.sh -b space -m 3
bin/poptest.sh -b space -n 20 -a 1.0 -d 1.0 -t 120
bin/concurrencytest.sh -b space -c "1 4 16" -n 5
```

## Notes

- **Memory ladder.** `latencytest` normally stops when local `free(1)`
  grows past `-m` GB; SPACE sandboxes run on `SPACE_HOST`, so the
  backend supplies `fc_memuse()`, which sums the `mem_size_mib` of
  every live sandbox's Firecracker machine config on the node (the
  seed template uses 1024 MiB per sandbox). All sandboxes land on the
  single `SPACE_NODE`, so the ladder measures that node's budget, not
  the cluster's.
- **One node.** The CLI always drives `SPACE_NODE`; the deployment's
  scheduler is bypassed, so `space-local-worker2` stays idle. Switch
  `SPACE_NODE` to spread runs.
- **Stray sandboxes.** Sandboxes are created with
  `--auto-lifecycle-off`, so orphans do not self-destruct.
  `fc_vm_destroyall` only deletes sandboxes whose labels are recorded
  under `snapshots/space/`. For an immediate node-wide sweep, run
  `space/cleanup.sh` — it deletes *every* sandbox on `SPACE_NODE`,
  including ones fctest did not start.
- **Slot reuse.** Network slots are torn down on release and recreated
  on the next start, so consecutive sandboxes reuse `sns-000000`; the
  netns is re-read from the `start` output at every `fc_vm_resume`.
