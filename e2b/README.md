# e2b backend — E2B sandboxes driven over SSH

This directory contains the e2b backend for fctest (`e2b.sh`, the
`fc_vm_*` API). Every "VM" is an E2B sandbox — a Firecracker microVM
managed by an [E2B](https://e2b.dev) deployment — created, driven and
destroyed through the `e2b` command line.

Unlike the other backends, nothing runs on the test machine: each
`fc_vm_*` call is one `e2b` CLI invocation, executed over SSH on
`E2B_HOST` (default `e2btest2`), a host that has the CLI installed and
pointed at the deployment. Every operation therefore carries an
ssh + CLI startup overhead (~0.5 s observed) on top of the deployment's
own latency — keep that in mind when comparing latencies with the
local backends.

E2B manages sandbox storage itself, so the backend pairs with
`nostore/nostore.sh` (no-op storage layer), like kata/smolvm/gvisor.

## Lifecycle mapping

| fctest phase | e2b CLI | notes |
|---|---|---|
| `fc_vm_setup` | `sandbox list` (health check) | fails if CLI/deployment unreachable |
| `fc_vm_create` | `sandbox create -d --timeout T <template>` | prints the sandbox ID; recorded in `snapshots/e2b/sbx-<vmno>.id` |
| `fc_vm_resume` | — | `create -d` already returns a running sandbox |
| `fc_vm_wait` | `sandbox exec <id> uptime` | blocks until the workload exits |
| `fc_vm_destroy` | `sandbox kill <id>` | |
| `fc_vm_destroyall` | `sandbox kill` per recorded ID | never a template-wide sweep |

## Prerequisites

| Component | Version | Note |
|---|---|---|
| `E2B_HOST` | `e2btest2` | ssh key auth from the test machine (BatchMode) |
| e2b CLI on `E2B_HOST` | 2.21.2 | `/usr/bin/e2b`, npm package `@e2b/cli` |
| jq on `E2B_HOST` | any | parses `sandbox list --format json` |
| E2B stack | self-hosted | checkout at `~/e2b-runtime`, see its `DEV-LOCAL.md` |

The deployment on e2btest2 is a self-hosted E2B stack run from the
source checkout `~/e2b-runtime` (`make local-infra`, then the api,
orchestrator and client-proxy services). Its client-facing endpoints
are local to that host, which is why the CLI must run there:

| Service | URL (on e2btest2) |
|---|---|
| e2b API | `http://localhost:3000` |
| e2b client proxy | `http://localhost:3002` |
| orchestrator | `http://localhost:5008` |

Templates available on that deployment: `base` (2 vCPU, 512 MiB) and
`base-128m` (2 vCPU, 128 MiB). Check with `e2b template list`.

## Configuration

All optional, set in the environment when running the tests:

| Variable | Default | Meaning |
|---|---|---|
| `E2B_HOST` | `e2btest2` | host with the e2b CLI (may be `user@host`) |
| `E2B_TEMPLATE` | `base` | sandbox template to create from |
| `E2B_TIMEOUT` | `1800` | sandbox auto-kill timeout, seconds |
| `E2B_WAIT_RETRIES` | `5` | workload exec retries (envd boot races) |
| `E2B_SSH_OPTS` | batch mode, accept-new, 10 s connect timeout | extra ssh options |
| `E2B_API_KEY` | local-dev seed key | API key for the deployment |
| `E2B_API_URL` | `http://localhost:3000` | set empty for the e2b cloud |
| `E2B_SANDBOX_URL` | `http://localhost:3002` | set empty for the e2b cloud |

The credential defaults are the local-dev seed values of the
self-hosted stack (`e2b-runtime`'s `DEV-LOCAL.md`). For the public e2b
cloud instead, set `E2B_HOST` to a host with a logged-in CLI (or
`E2B_API_KEY` to your key) and `E2B_API_URL`/`E2B_SANDBOX_URL` to
empty.

## Usage

```
bin/functionaltest.sh -b e2b
bin/latencytest.sh -b e2b -m 3
bin/poptest.sh -b e2b -n 20 -a 1.0 -d 1.0 -t 120
bin/concurrencytest.sh -b e2b -c "1 4 16" -n 5
E2B_TEMPLATE=base-128m bin/latencytest.sh -b e2b -m 2
```

## Notes

- **Memory ladder.** `latencytest` normally stops when local `free(1)`
  grows past `-m` GB; e2b sandboxes run on `E2B_HOST`, so the backend
  supplies `fc_memuse()`, which sums the `memoryMB` of all
  running/paused sandboxes instead. Size `-m` to the deployment's
  sandbox memory budget (e2btest2 has 64 GB RAM but only ~4 GB of
  reserved hugepages for guest memory: `base` uses 512 MiB per
  sandbox, `base-128m` 128 MiB — beyond that budget, sandbox creation
  starts failing rather than the ladder stopping).
- **Stray sandboxes.** Every sandbox gets `--timeout ${E2B_TIMEOUT}`,
  so orphans self-destruct. `fc_vm_destroyall` only kills sandboxes
  whose IDs are recorded under `snapshots/e2b/`. For an immediate
  template-wide sweep, run `e2b/cleanup.sh` — it kills *every*
  sandbox of `E2B_TEMPLATE`, including ones fctest did not start.
- **Auth.** The CLI must be able to reach the deployment with
  `E2B_API_KEY`; `fc_vm_setup` fails fast (exit 1) otherwise.
