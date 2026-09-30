# #######################################
# qemu VM layer — drop-in replacement for microvm/microvm.sh.
# Same function names (fc_vm_*) and calling convention.
#
# Uses qemu-system-x86_64 with snapshot restore via -incoming,
# instead of firecracker with API-driven snapshot load.
# The rootfs is a qcow2 overlay created by the disk layer
# (qcow2/qcow2.sh), not a dm device.
# #######################################

# #######################################
# fc_vm_setup: initialize state for qemu VM operations
# Must be called once before create/resume/wait/destroy.
# #######################################

function fc_vm_setup() {
    local snapshotdir=${1}
    FC_VM_SNAPSHOTDIR=${snapshotdir}/qemu

    local kernel=${FC_VM_SNAPSHOTDIR}/vmlinuz-6.8.0-31-generic
    local initrd=${FC_VM_SNAPSHOTDIR}/initrd.img-6.8.0-31-generic
    local statefile=${FC_VM_SNAPSHOTDIR}/qemu-vm-state.bin

    test -f ${kernel} && \
        test -f ${initrd} && \
        test -f ${statefile}
}

# #######################################
# create a qemu VM from a pre-existing qcow2 overlay
# The overlay (rootfs-clone.qcow2) must already exist in
# ${FC_VM_SNAPSHOTDIR}/temp-${vmno}/ via fc_disk_provision.
# #######################################

function fc_vm_create() {
    local vmno=${1}
    local fc_dir=${FC_VM_SNAPSHOTDIR}/temp-${vmno}

    local q_pid=${fc_dir}/qemu.pid
    local monsock=${fc_dir}/qemu-monitor.sock
    local consock=${fc_dir}/qemu-console.sock
    local q_rootfs=${fc_dir}/rootfs-clone.qcow2

    local kernel=${FC_VM_SNAPSHOTDIR}/vmlinuz-6.8.0-31-generic
    local initrd=${FC_VM_SNAPSHOTDIR}/initrd.img-6.8.0-31-generic
    local statefile=${FC_VM_SNAPSHOTDIR}/qemu-vm-state.bin

    mkdir -p ${fc_dir}

    qemu-system-x86_64 \
        -kernel ${kernel} \
        -initrd ${initrd} \
        -append "root=/dev/vda console=ttyS0" \
        -drive file=${q_rootfs},format=qcow2,if=virtio \
        -serial unix:${consock},server,nowait \
        -display none \
        -enable-kvm \
        -object memory-backend-memfd,id=mem0,size=128M,prealloc=off \
        -cpu host \
        -m 128 \
        -smp 1 \
        -monitor unix:${monsock},server,nowait \
        -incoming "exec:cat ${statefile}" &

    echo $! > ${q_pid}
    return 0
}

# #######################################
# resume the VM: wait for monitor socket, send cont
# #######################################

function fc_vm_resume() {
    local vmno=${1}
    local fc_dir=${FC_VM_SNAPSHOTDIR}/temp-${vmno}
    local monsock=${fc_dir}/qemu-monitor.sock
    local consock=${fc_dir}/qemu-console.sock

    while [ ! -S ${monsock} ]; do sleep 0.1; done
    while ! (echo "cont" | socat - UNIX-CONNECT:${monsock} > /dev/null 2>&1) ; do sleep 0.1 ; done

    # wait for console socket and send uptime command
    while [ ! -S ${consock} ]; do sleep 0.1; done
    (socat UNIX-CONNECT:${consock} - | sed '/load average:/q' > /dev/null 2>&1) &
    echo $! > ${fc_dir}/uptime.pid
    echo "uptime" | socat - UNIX-CONNECT:${consock} > /dev/null 2>&1
}

# #######################################
# wait for VM workload to complete (stub — qemu layer
# does not yet have an output monitor like firecracker's
# sed-based FIFO watcher)
# #######################################

function fc_vm_wait() {
    local vmno=${1}
    local fc_dir=${FC_VM_SNAPSHOTDIR}/temp-${vmno}
    local uptimepid=${fc_dir}/uptime.pid

    if [[ -f ${uptimepid} ]]; then
        wait $(cat ${uptimepid}) 2>/dev/null
    fi
}

# #######################################
# destroy the running VM
# #######################################

function fc_vm_destroy() {
    local vmno=${1}
    local fc_dir=${FC_VM_SNAPSHOTDIR}/temp-${vmno}
    local q_pid=${fc_dir}/qemu.pid
    local uptimepid=${fc_dir}/uptime.pid

    kill -9 $(cat ${q_pid}) 2>/dev/null
    wait $(cat ${q_pid}) 2>/dev/null
    if [[ -f ${uptimepid} ]]; then
        kill -9 $(cat ${uptimepid}) 2>/dev/null
    fi
}

# #######################################
# reap all remaining qemu VMs
# #######################################

function fc_vm_destroyall() {
    killall -9 qemu-system-x86_64 > /dev/null 2>&1
    true
}
