# #######################################
# #######################################

function fc_vm_setup() {
    local snapshotdir=${1}
    FC_VM_SNAPSHOTDIR=${snapshotdir}/kata

}

# #######################################
# create a qemu VM from a pre-existing qcow2 overlay
# The overlay (rootfs-clone.qcow2) must already exist in
# ${FC_VM_SNAPSHOTDIR}/temp-${vmno}/ via fc_disk_provision.
# #######################################

function fc_vm_create() {
    local vmno=${1}
    local fc_dir=${FC_VM_SNAPSHOTDIR}/temp-${vmno}

    sudo nerdctl create \
         --runtime io.containerd.kata.v2 \
         --name katatest-${vmno} \
         docker.io/library/alpine \
         uptime > /dev/null 2>&1
    return 0
}

# #######################################
# #######################################

function fc_vm_resume() {
    local vmno=${1}
    :
}

# #######################################
# #######################################

function fc_vm_wait() {
    sudo nerdctl start -a katatest-${vmno} | sed '/load average:/q' > /dev/null 2>&1
}

# #######################################
# #######################################

function fc_vm_destroy() {
    local vmno=${1}
    sudo nerdctl rm katatest-${vmno} > /dev/null 2>&1
}

# #######################################
# reap all remaining qemu VMs
# #######################################

function fc_vm_destroyall() {
    ctrlist=$(sudo nerdctl ps -a | tail -n +2 | grep 'katatest-' | awk '{ print $1 }')
    for ctr in ${crtlist}
    do
        sudo nerdctl kill ${ctr} > /dev/null 2>&1 || true
        sudo nerdctl rm ${ctr} > /dev/null 2>&1 || true
    done
}
