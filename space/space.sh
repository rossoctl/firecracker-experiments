# #######################################
# SPACE VM layer — drop-in replacement for microvm/microvm.sh.
# Same function names (fc_vm_*) and calling convention.
#
# Each "VM" is a SPACE sandbox — a Firecracker microVM managed by a
# Perplexity SPACE deployment — driven through the space-sbxmgr command
# line. The CLI is not run locally: every call goes over SSH to
# SPACE_HOST, a machine with the kind cluster of the deployment, and
# from there via `docker exec` into SPACE_NODE, the kind node container
# that runs /space/bin/space-sbxmgr (default: spacetest1 / the kind
# cluster "space-local" — see README.md).
#
# SPACE manages sandbox storage itself, so pair with nostore/nostore.sh
# (no-op storage layer).
#
# Lifecycle mapping:
#   fc_vm_create   -> space-sbxmgr create --template T --runtime fc
#                     (no --autostart: warm network slots are disabled
#                     in the kind deployment, and --autostart requires
#                     a ready slot — create + start are separate steps)
#   fc_vm_resume   -> space-sbxmgr start --blocking <label>
#                     (records the slot netns + guest IP printed here)
#   fc_vm_wait     -> ssh into the guest through the slot's netns and
#                     run uptime (same as SPACE's own space-ssh tool)
#   fc_vm_destroy  -> space-sbxmgr delete --blocking <label>
#
# Sandbox labels are recorded in ${FC_VM_SNAPSHOTDIR}/sbx-<vmno>.id
# and their netns/guest-IP in sbx-<vmno>.net; fc_vm_destroyall only
# deletes recorded labels, so sandboxes whose ID file was lost (aborted
# runs) must be swept with space/cleanup.sh (delete --all).
#
# Configuration (environment variables, all optional):
#   SPACE_HOST       host with the kind cluster (default: spacetest1)
#   SPACE_NODE       kind node container to drive (default:
#                    space-local-worker; must be a sandbox worker with
#                    /space/bin/space-sbxmgr)
#   SPACE_TEMPLATE   sandbox template to create from (default: seed)
#   SPACE_RUNTIME    runtime selector for create (default: fc)
#   SPACE_SSH_KEY    guest ssh key on SPACE_HOST (default: the kind
#                    bootstrap key ~/.space-devbox/kind/ssh/sandbox_ed25519)
#   SPACE_GUEST_USER guest ssh user (default: user)
#   SPACE_SSH_OPTS   ssh options for SPACE_HOST (default: batch mode)
#   SPACE_WAIT_RETRIES retries when sshing the workload (default: 30)
# #######################################

SPACE_HOST=${SPACE_HOST:-spacetest1}
SPACE_NODE=${SPACE_NODE:-space-local-worker}
SPACE_TEMPLATE=${SPACE_TEMPLATE:-seed}
SPACE_RUNTIME=${SPACE_RUNTIME:-fc}
SPACE_SSH_KEY=${SPACE_SSH_KEY:-\$HOME/.space-devbox/kind/ssh/sandbox_ed25519}
SPACE_GUEST_USER=${SPACE_GUEST_USER:-user}
SPACE_SSH_OPTS=${SPACE_SSH_OPTS:--o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10}
SPACE_WAIT_RETRIES=${SPACE_WAIT_RETRIES:-30}

# #######################################
# run one command on SPACE_HOST; docker exec into the kind node first
# #######################################

function space_cli() {
    ssh ${SPACE_SSH_OPTS} ${SPACE_HOST} "docker exec ${SPACE_NODE} /space/bin/space-sbxmgr $*"
}

# #######################################
# fc_vm_setup: initialize state for space operations.
# Must be called once before create/resume/wait/destroy.
# Fails if the CLI on SPACE_HOST/SPACE_NODE is unreachable or the
# template is not published.
# #######################################

function fc_vm_setup() {
    local snapshotdir=${1}
    FC_VM_SNAPSHOTDIR=${snapshotdir}/space
    mkdir -p ${FC_VM_SNAPSHOTDIR}

    if ! space_cli templates 2>/dev/null | grep -q "│ ${SPACE_TEMPLATE} " ; then
        echo "space: cannot run space-sbxmgr on ${SPACE_HOST}/${SPACE_NODE} or template '${SPACE_TEMPLATE}' not published" >&2
        return 1
    fi
}

# #######################################
# create a sandbox for VM <vmno> and record its label
# #######################################

function fc_vm_create() {
    local vmno=${1}
    local idfile=${FC_VM_SNAPSHOTDIR}/sbx-${vmno}.id

    # clean up stale state from a previous aborted run
    if test -f ${idfile} ; then
        space_cli delete --blocking $(cat ${idfile}) > /dev/null 2>&1 || true
        rm -f ${idfile}
    fi
    rm -f ${FC_VM_SNAPSHOTDIR}/sbx-${vmno}.net

    local out
    out=$(space_cli create --template ${SPACE_TEMPLATE} --runtime ${SPACE_RUNTIME} --auto-lifecycle-off 2>/dev/null)
    local label=$(echo "${out}" | awk '/^Sandbox:/ { print $2 }')
    if [ -z "${label}" ] ; then
        echo "space: sandbox create failed for VM ${vmno} (template '${SPACE_TEMPLATE}' on ${SPACE_HOST}/${SPACE_NODE})" >&2
        return 1
    fi
    echo "${label}" > ${idfile}
}

# #######################################
# start the sandbox and record its slot netns + guest IP
# #######################################

function fc_vm_resume() {
    local vmno=${1}
    local idfile=${FC_VM_SNAPSHOTDIR}/sbx-${vmno}.id
    local netfile=${FC_VM_SNAPSHOTDIR}/sbx-${vmno}.net
    local label=$(cat ${idfile} 2>/dev/null)

    if [ -z "${label}" ] ; then
        echo "space: no sandbox label recorded for VM ${vmno} (create failed?)" >&2
        return 1
    fi

    local out
    out=$(space_cli start --blocking ${label} 2>/dev/null)
    if [ -z "${out}" ] ; then
        echo "space: sandbox start failed for VM ${vmno} (sandbox ${label})" >&2
        return 1
    fi

    # "Namespace:  sns-000000" / "Guest IP:  169.254.0.21"
    local ns=$(echo "${out}" | awk '/^Namespace:/ { print $2 }')
    local ip=$(echo "${out}" | awk '/^Guest IP:/ { print $3 }')
    if [ -z "${ns}" ] || [ -z "${ip}" ] ; then
        echo "space: could not parse netns/guest IP from start output for VM ${vmno} (sandbox ${label})" >&2
        return 1
    fi
    echo "${ns} ${ip}" > ${netfile}
}

# #######################################
# wait for the VM workload to complete.
# The slot's netns lives inside the SPACE_NODE container; enter it via
# the node container's /proc <pid> root (nsenter on SPACE_HOST keeps
# the host's ssh binary) and ssh the guest — the same access path as
# SPACE's own space-ssh tool. Retries while the guest sshd comes up.
# #######################################

function fc_vm_wait() {
    local vmno=${1}
    local netfile=${FC_VM_SNAPSHOTDIR}/sbx-${vmno}.net
    local idfile=${FC_VM_SNAPSHOTDIR}/sbx-${vmno}.id

    if ! test -f ${netfile} ; then
        echo "space: no netns/guest IP recorded for VM ${vmno} (start failed?)" >&2
        return 0
    fi
    local ns=$(awk '{ print $1 }' ${netfile})
    local ip=$(awk '{ print $2 }' ${netfile})
    local label=$(cat ${idfile} 2>/dev/null)

    local nodepid
    nodepid=$(ssh ${SPACE_SSH_OPTS} ${SPACE_HOST} "docker inspect -f '{{.State.Pid}}' ${SPACE_NODE}")
    if [ -z "${nodepid}" ] ; then
        echo "space: cannot find ${SPACE_NODE} container pid on ${SPACE_HOST}" >&2
        return 0
    fi

    local guestssh="sudo nsenter --net=/proc/${nodepid}/root/run/netns/${ns} ssh -i ${SPACE_SSH_KEY} -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o BatchMode=yes -o ConnectTimeout=10 ${SPACE_GUEST_USER}@${ip}"

    local tries=0
    until ssh ${SPACE_SSH_OPTS} ${SPACE_HOST} "${guestssh} uptime" 2> /dev/null ; do
        # the sandbox may have died mid-run; stop retrying when it is gone
        if ! space_cli list 2>/dev/null | grep -q "${label}" ; then
            echo "space: workload sandbox ${label} is gone in VM ${vmno}" >&2
            break
        fi
        tries=$(( tries + 1 ))
        if [ ${tries} -ge ${SPACE_WAIT_RETRIES} ] ; then
            echo "space: workload did not complete in VM ${vmno} (sandbox ${label})" >&2
            break
        fi
        sleep 1
    done
}

# #######################################
# destroy the VM
# #######################################

function fc_vm_destroy() {
    local vmno=${1}
    local idfile=${FC_VM_SNAPSHOTDIR}/sbx-${vmno}.id

    if test -f ${idfile} ; then
        space_cli delete --blocking $(cat ${idfile}) > /dev/null 2>&1 || true
        rm -f ${idfile}
    fi
    rm -f ${FC_VM_SNAPSHOTDIR}/sbx-${vmno}.net
}

# #######################################
# reap all remaining sandboxes recorded by this driver.
# Only recorded labels are deleted — a node-wide sweep would catch
# sandboxes that do not belong to fctest; strays whose ID file was
# lost are swept by space/cleanup.sh (delete --all).
# #######################################

function fc_vm_destroyall() {
    # functionaltest calls this before fc_vm_setup, so derive the state
    # dir from SNAPSHOTDIR when FC_VM_SNAPSHOTDIR is not set yet
    local dir=${FC_VM_SNAPSHOTDIR:-${SNAPSHOTDIR:-}/space}
    local idfile
    for idfile in ${dir}/sbx-*.id ; do
        test -f ${idfile} || continue
        space_cli delete --blocking $(cat ${idfile}) > /dev/null 2>&1 || true
        rm -f ${idfile}
    done
    rm -f ${dir}/sbx-*.net 2>/dev/null
    true
}

# #######################################
# memory currently held by sandboxes, in MB — the hook latencytest's
# memory ladder uses via memuse(). The sandboxes run on SPACE_HOST, so
# the local free(1) the test normally reads cannot see them; sum the
# Firecracker mem_size_mib of every sandbox directory on the node
# instead (a directory exists exactly while its sandbox does).
# #######################################

function fc_memuse() {
    ssh ${SPACE_SSH_OPTS} ${SPACE_HOST} \
        "docker exec ${SPACE_NODE} grep -rh mem_size_mib /space/run/firecracker/sandboxes/ 2>/dev/null" \
        | grep -o '[0-9]\+' | awk '{ s += $1 } END { print s+0 }'
}
