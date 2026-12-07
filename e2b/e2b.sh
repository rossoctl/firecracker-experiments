# #######################################
# E2B VM layer — drop-in replacement for microvm/microvm.sh.
# Same function names (fc_vm_*) and calling convention.
#
# Each "VM" is an E2B sandbox — a Firecracker microVM managed by an
# E2B deployment — driven through the e2b command line. The CLI is not
# run locally: every call goes over SSH to E2B_HOST, a machine with the
# CLI installed and pointed at the deployment (default: e2btest2, which
# runs a self-hosted E2B stack — see README.md).
#
# E2B manages sandbox storage itself, so pair with nostore/nostore.sh
# (no-op storage layer).
#
# Lifecycle mapping:
#   fc_vm_create   -> e2b sandbox create -d --timeout T <template>
#   fc_vm_resume   -> no-op (create -d returns a running sandbox)
#   fc_vm_wait     -> e2b sandbox exec <id> uptime
#   fc_vm_destroy  -> e2b sandbox kill <id>
#
# Sandbox IDs are recorded in ${FC_VM_SNAPSHOTDIR}/sbx-<vmno>.id;
# fc_vm_destroyall only kills recorded IDs, so sandboxes whose ID file
# was lost (aborted runs) are left to their --timeout to self-destruct.
#
# Configuration (environment variables, all optional):
#   E2B_HOST         host with the e2b CLI (default: e2btest2)
#   E2B_TEMPLATE     sandbox template to create from (default: base)
#   E2B_TIMEOUT      sandbox auto-kill timeout, seconds (default: 1800)
#   E2B_WAIT_RETRIES retries when exec'ing the workload (default: 5)
#   E2B_SSH_OPTS     ssh options (default: batch mode, accept-new keys)
#   E2B_API_KEY      API key for the deployment (default: local-dev seed key)
#   E2B_API_URL      deployment API URL (default: local stack on E2B_HOST;
#                    set to empty to use the CLI's built-in cloud default)
#   E2B_SANDBOX_URL  deployment sandbox URL (default: local stack; empty
#                    means the CLI's built-in default)
# #######################################

E2B_HOST=${E2B_HOST:-e2btest2}
E2B_TEMPLATE=${E2B_TEMPLATE:-base}
E2B_TIMEOUT=${E2B_TIMEOUT:-1800}
E2B_WAIT_RETRIES=${E2B_WAIT_RETRIES:-5}
E2B_SSH_OPTS=${E2B_SSH_OPTS:--o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=10}

# credentials for the deployment behind E2B_HOST; the defaults are the
# local-dev seed values of a self-hosted stack (e2b-runtime DEV-LOCAL.md)
E2B_API_KEY=${E2B_API_KEY:-e2b_53ae1fed82754c17ad8077fbc8bcdd90}
E2B_API_URL=${E2B_API_URL-http://localhost:3000}
E2B_SANDBOX_URL=${E2B_SANDBOX_URL-http://localhost:3002}

# #######################################
# run one e2b CLI command on E2B_HOST with the deployment credentials
# in the environment. Arguments are spliced into the remote command
# line, so they must need no remote-shell quoting (true for the IDs,
# template names and flags used here). A single quoted argument may
# contain a remote pipeline, e.g. e2b_cli "sandbox list -f json | jq ..."
# #######################################

function e2b_cli() {
    ssh ${E2B_SSH_OPTS} ${E2B_HOST} "E2B_API_KEY=${E2B_API_KEY} E2B_API_URL=${E2B_API_URL} E2B_SANDBOX_URL=${E2B_SANDBOX_URL} e2b $*"
}

# #######################################
# fc_vm_setup: initialize state for e2b operations.
# Must be called once before create/resume/wait/destroy.
# Fails if the CLI on E2B_HOST is unreachable or not authenticated.
# #######################################

function fc_vm_setup() {
    local snapshotdir=${1}
    FC_VM_SNAPSHOTDIR=${snapshotdir}/e2b
    mkdir -p ${FC_VM_SNAPSHOTDIR}

    if ! e2b_cli sandbox list --limit 1 > /dev/null 2>&1 ; then
        echo "e2b: cannot run the e2b CLI on ${E2B_HOST} against the deployment (connectivity or auth failure)" >&2
        return 1
    fi
}

# #######################################
# create a sandbox for VM <vmno> and record its ID
# #######################################

function fc_vm_create() {
    local vmno=${1}
    local idfile=${FC_VM_SNAPSHOTDIR}/sbx-${vmno}.id

    # clean up stale state from a previous aborted run
    if test -f ${idfile} ; then
        e2b_cli sandbox kill $(cat ${idfile}) > /dev/null 2>&1 || true
        rm -f ${idfile}
    fi

    local sbxid
    sbxid=$(e2b_cli sandbox create -d --timeout ${E2B_TIMEOUT} ${E2B_TEMPLATE} 2>/dev/null)
    if [ -z "${sbxid}" ] ; then
        echo "e2b: sandbox create failed for VM ${vmno} (template '${E2B_TEMPLATE}' on ${E2B_HOST})" >&2
        return 1
    fi
    echo "${sbxid}" > ${idfile}
}

# #######################################
# #######################################

function fc_vm_resume() {
    local vmno=${1}
    # nothing to do: `sandbox create -d` returns a running sandbox
    :
}

# #######################################
# wait for the VM workload to complete.
# exec blocks until the command exits; the uptime output matches what
# the other backends print on their consoles.
# #######################################

function fc_vm_wait() {
    local vmno=${1}
    local idfile=${FC_VM_SNAPSHOTDIR}/sbx-${vmno}.id
    local sbxid=$(cat ${idfile} 2>/dev/null)

    if [ -z "${sbxid}" ] ; then
        echo "e2b: no sandbox ID recorded for VM ${vmno} (create failed?)" >&2
        return 0
    fi

    # retry briefly in case envd is not accepting connections yet
    local tries=0
    until e2b_cli sandbox exec ${sbxid} uptime > /dev/null 2>&1 ; do
        tries=$(( tries + 1 ))
        if [ ${tries} -ge ${E2B_WAIT_RETRIES} ] ; then
            echo "e2b: workload did not complete in VM ${vmno} (sandbox ${sbxid})" >&2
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
        e2b_cli sandbox kill $(cat ${idfile}) > /dev/null 2>&1 || true
        rm -f ${idfile}
    fi
}

# #######################################
# reap all remaining sandboxes recorded by this driver.
# Only recorded IDs are killed — a template-wide sweep would catch
# sandboxes that do not belong to fctest; strays whose ID file was
# lost are left to their sandbox timeout (E2B_TIMEOUT).
# #######################################

function fc_vm_destroyall() {
    # functionaltest calls this before fc_vm_setup, so derive the state
    # dir from SNAPSHOTDIR when FC_VM_SNAPSHOTDIR is not set yet
    local dir=${FC_VM_SNAPSHOTDIR:-${SNAPSHOTDIR:-}/e2b}
    local idfile
    for idfile in ${dir}/sbx-*.id ; do
        test -f ${idfile} || continue
        e2b_cli sandbox kill $(cat ${idfile}) > /dev/null 2>&1 || true
        rm -f ${idfile}
    done
    true
}

# #######################################
# memory currently held by sandboxes, in MB — the hook latencytest's
# memory ladder uses via memuse(). The sandboxes run on E2B_HOST, so
# the local free(1) the test normally reads cannot see them; sum the
# memoryMB of all running/paused sandboxes instead.
# #######################################

function fc_memuse() {
    e2b_cli "sandbox list --state running,paused --limit 0 --format json | jq '[.[].memoryMB] | add // 0'"
}
