function fc_qemuvm_snapshot_start_vm() {
    local fc_dir=${1}
    local downloaddir=${fc_dir}/downloads/qemu
    local snapshotdir=${fc_dir}/snapshots/qemu

    local snapshotfile=${snapshotdir}/qemu-rootfs-snapshot.qcow2
    local statefile=${snapshotdir}/qemu-vm-state.bin
    local monsock=${snapshotdir}/qemu-snapshot-monitor.sock
    local consock=${snapshotdir}/qemu-console.sock

    mkdir -p ${snapshotdir}

    # #####################
    # convert the raw rootfs to qcow2
    # #####################

    echo "Converting rootfs into a qcow2"
    qemu-img convert -f raw -O qcow2 ${downloaddir}/rootfs.img ${snapshotfile}

    # #####################
    # boot the VM with console and monitor on unix sockets
    # #####################

    echo "Booting VM"
    rm -f ${monsock} ${consock}
    
    qemu-system-x86_64 \
        -kernel ${downloaddir}/vmlinuz-6.8.0-31-generic \
        -initrd ${downloaddir}/initrd.img-6.8.0-31-generic \
        -append "root=/dev/vda console=ttyS0" \
        -drive file=${snapshotfile},format=qcow2,if=virtio \
        -nographic \
        -enable-kvm \
        -cpu host \
        -m 128 \
        -smp 1 \
        -monitor unix:${monsock},server,nowait
}

function fc_qemuvm_snapshot_makesnapshot() {
    local fc_dir=${1}
    local snapshotdir=${fc_dir}/snapshots/qemu

    local snapshotfile=${snapshotdir}/qemu-rootfs-snapshot.qcow2
    local statefile=${snapshotdir}/qemu-vm-state.bin
    local monsock=${snapshotdir}/qemu-snapshot-monitor.sock
    local consock=${snapshotdir}/qemu-console.sock

    # #####################
    # save VM state via the monitor using migrate
    # #####################

    echo "Stopping VM and saving state to ${statefile}"
    echo "stop" | socat - UNIX-CONNECT:${monsock}
    sleep 1
    echo "migrate \"exec:cat > ${statefile}\"" | socat - UNIX-CONNECT:${monsock}

    while true; do
        local status
        status=$(echo "info migrate" | socat - UNIX-CONNECT:${monsock} 2>/dev/null)
        if [[ "${status}" == *"completed"* ]]; then
            echo "Migration complete"
            break
        elif [[ "${status}" == *"failed"* ]]; then
            echo "ERROR: migration failed"
            echo "${status}"
            break
        fi
        sleep 1
    done
    echo "Snapshot complete: disk=${snapshotfile} state=${statefile}"
}

# #######################################
# 
# #######################################

function fc_vm_create() {
    local fc_dir=${1}

    # vm specific info
    mkdir -p ${fc_dir}
    local q_pid=${fc_dir}/qemu.pid
    local monsock=${fc_dir}/qemu-monitor.sock
    local consock=${fc_dir}/qemu-console.sock
    local q_rootfs=${fc_dir}/rootfs-clone.qcow2

    # boot info
    local snapshotdir=$(realpath "${fc_dir}/..")

    local kernel=${snapshotdir}/vmlinuz-6.8.0-31-generic
    local initrd=${snapshotdir}/initrd.img-6.8.0-31-generic
    local goldenfs=${snapshotdir}/qemu-rootfs-snapshot.qcow2
    local statefile=${snapshotdir}/qemu-vm-state.bin

    # create a copy-on-write overlay backed by the golden image
    qemu-img create -f qcow2 -b ${goldenfs} -F qcow2 ${q_rootfs} || exit 1

    # start the VM, restoring CPU/RAM state from the migration file
    qemu-system-x86_64 \
        -kernel ${kernel} \
        -initrd ${initrd} \
        -append "root=/dev/vda console=ttyS0" \
        -drive file=${q_rootfs},format=qcow2,if=virtio \
        -serial unix:${consock},server,nowait \
        -display none \
        -enable-kvm \
        -cpu host \
        -m 512 \
        -smp 1 \
        -monitor unix:${monsock},server,nowait \
        -incoming "exec:cat ${statefile}" &

    echo $!  > ${q_pid}
    return 0
}

# #######################################
# destroy the running VM
# #######################################

function fc_vm_destroy() {
    local fc_dir=${1}    

    # vm specific info
    mkdir -p ${fc_dir}
    local q_pid=${fc_dir}/qemu.pid
    local monsock=${fc_dir}/qemu-monitor.sock
    local consock=${fc_dir}/qemu-console.sock
    local q_rootfs=${fc_dir}/rootfs-clone.qcow2

    # kill the process running at q_pid and wait for it
    kill $(cat ${q_pid})
    wait $(cat ${q_pid})
}

# #######################################
# start the microVM: set up snapshot files and root disk
# #######################################

function fc_microvm_resume() {
    local fc_dir=${1}    

    # vm specific info
    mkdir -p ${fc_dir}
    local q_pid=${fc_dir}/qemu.pid
    local monsock=${fc_dir}/qemu-monitor.sock
    local consock=${fc_dir}/qemu-console.sock
    local q_rootfs=${fc_dir}/rootfs-clone.qcow2

    # wait for monitor socket to appear, then resume the VM
    while [ ! -S ${monsock} ]; do sleep 0.1; done
    sleep 1
    echo "cont" | socat - UNIX-CONNECT:${monsock}
    echo "VM resumed as pid ${fc_pid}"
}

# #######################################
# wait until the process monitoring the output FIFO exits
# #######################################

function fc_microvm_wait() {
    local fc_dir=${1}
}
