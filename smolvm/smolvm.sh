#!/bin/bash

# #######################################
# smolvm VM layer — drop-in replacement for microvm/microvm.sh.
# Same function names (fc_vm_*) and calling convention.
#
# Uses smolvm (libkrun-based VMM, no daemon) instead of firecracker.
# VMs restore from a checkpoint stored in snapshots/smolvm/.
# smolvm manages its own storage, so pair with nostore/nostore.sh.
# #######################################

# #######################################
# fc_vm_setup: initialize state for smolvm operations
# Must be called once before create/resume/wait/destroy.
# #######################################

function fc_vm_setup() {
    local snapshotdir=${1}
    FC_VM_SNAPSHOTDIR=${snapshotdir}/smolvm
    FC_VM_CHECKPOINT=${FC_VM_SNAPSHOTDIR}/snapshot.checkpoint

    test -f ${FC_VM_CHECKPOINT}
}

# #######################################
# create a VM by restoring from the snapshot checkpoint.
# create + resume together map onto `machine create --from`.
# #######################################

function fc_vm_create() {
    local vmno=${1}
    local fc_vmdir=${FC_VM_SNAPSHOTDIR}/temp-${vmno}

    mkdir -p ${fc_vmdir}

    # restore from checkpoint; resources come from the checkpoint
    smolvm machine create \
         --name smoltest-${vmno} \
         --from ${FC_VM_CHECKPOINT} > /dev/null 2>&1
}

# #######################################
# start the VM
# #######################################

function fc_vm_resume() {
    local vmno=${1}
    smolvm machine start --name smoltest-${vmno} > /dev/null 2>&1
}

# #######################################
# wait for the workload to complete.
# exec blocks until the command exits; the uptime output
# matches what the other backends print on their consoles.
# #######################################

function fc_vm_wait() {
    local vmno=${1}

    smolvm machine exec --name smoltest-${vmno} -- uptime | sed '/load average:/q' > /dev/null 2>&1
}

# #######################################
# destroy the VM
# #######################################

function fc_vm_destroy() {
    local vmno=${1}

    smolvm machine stop --name smoltest-${vmno} > /dev/null 2>&1 || true
    smolvm machine delete --name smoltest-${vmno} --force > /dev/null 2>&1 || true
}

# #######################################
# reap all remaining smolvm VMs
# #######################################

function fc_vm_destroyall() {
    for m in $(smolvm machine ls 2>/dev/null | tail -n +2 | grep '^smoltest-' | awk '{ print $1 }')
    do
        smolvm machine stop --name ${m} > /dev/null 2>&1 || true
        smolvm machine delete --name ${m} --force > /dev/null 2>&1 || true
    done
    true
}
