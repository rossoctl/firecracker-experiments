function fc_microvm_mksnapshot() {
    local fc_dir=${1}
    local downloaddir=${fc_dir}/downloads
    local snapshotdir=${fc_dir}/snapshots
    local fc_config_template=${fc_dir}/microvm/config.json.in

    # copy the root file system into the snapshot directory
    echo ">>> Copying rootfs to snapshot dir"
    mkdir -p ${snapshotdir}
    local fc_snfile=${snapshotdir}/snapshot_file.latest
    local fc_memfile=${snapshotdir}/snapshot_mem.latest
    local fc_rootfs=${snapshotdir}/rootfs.ext4
    if ! cp -f ${downloaddir}/rootfs.ext4 ${fc_rootfs}
    then
        echo "    copying ${downloaddir}/rootfs.ext4} failed"
        exit 1
    fi

    # preliminaries: patch firecracker configuration
    # with locations of kernel and rootfs
    # the kernel is readonly, we don't copy it
    # the rootfs changes, so we use the copy
    echo ">>>> Patching firecracker configuration"
    local fc_kernel=${downloaddir}/vmlinux.bin
    cat ${fc_config_template} | \
        sed "s^%%kernel_img%%^${fc_kernel}^" | \
        sed "s^%%rootfs_img%%^${fc_rootfs}^" > \
            ${snapshotdir}/config.json || exit 1

    # snapshot directory
    local fc_socket=${snapshotdir}/firecracker.sock
    local fc_pid=${snapshotdir}/firecracker.pid
    local fc_fifo1=${snapshotdir}/firecracker.fifo1
    killall -9 firecracker
    rm -f ${fc_socket}
    rm -f ${fc_fifo1}

    # start firecracker process
    echo ">>>> Starting firecracker"
    (firecracker --api-sock ${fc_socket} --config-file ${snapshotdir}/config.json < /dev/null > ${fc_fifo1} 2>&1) &
    echo $! > ${fc_pid}

    if ps auxw | grep -q "$(cat ${fc_pid})"
    then
        echo "     firecracker is running"
    fi

    # wait for the login prompt
    echo ">>>> Waiting for login prompt"
    tail -f ${fc_fifo1} | sed "/automatic login/q" | tail -1

    # pause the microvm
    echo ">>>> Pause microVM"
    curl -s --unix-socket "${fc_socket}" -X PATCH "http://localhost/vm" \
         -H "Content-Type: application/json" \
         -d '{"state": "Paused"}'

    # take the snapshot
    echo ">>>> Taking snapshot"
    curl -s --unix-socket "${fc_socket}" -X PUT "http://localhost/snapshot/create" \
     -H "Content-Type: application/json" \
     -d "{
           \"snapshot_type\": \"Full\",
           \"snapshot_path\": \"${fc_snfile}\",
           \"mem_file_path\": \"${fc_memfile}\"
         }"

    # resume and kill the microvm
    echo ">>>> Killing microVM"
    curl -s --unix-socket "$SOCKET" -X PATCH "http://localhost/vm" \
         -H "Content-Type: application/json" \
         -d '{"state": "Resumed"}'
    curl -s --unix-socket "${SOCKET}" -X PUT "http://localhost/actions" \
         -H "Content-Type: application/json" \
         -d '{"action_type": "SendCtrlAltDel"}'

    # wait for the microvm to die
    #wait $(cat ${fc_pid}) > /dev/null 2>&1
    #if ! (cat ${fc_fifo1} | grep -q "full snapshot")
    #then
    #    echo "    snapshot was not created"
    #    exit 1
    #fi

    rm -f ${fc_pid}
    rm -f ${fc_socket}
    rm -f ${fc_fifo1}

    test -f ${fc_snfile}
}

# #######################################
# fc_vm_setup: initialize state for microvm operations
# Must be called once before create/resume/wait/destroy.
# #######################################

function fc_vm_setup() {
    local snapshotdir=${1}
    export FC_VM_SNAPSHOTDIR=${snapshotdir}
    export FC_VM_SNAPSHOT_FILE=${snapshotdir}/snapshot_file.latest
    export FC_VM_SNAPSHOT_MEM=${snapshotdir}/snapshot_mem.latest
}

# #######################################
# create a firecracker microVM
# set up bidirectional communication with a pair of FIFOs
# pipe "uptime" into the input
# wait for "load average" to be printed on output
# #######################################

function fc_vm_create() {
    local vmno=${1}
    local fc_vmdir=${FC_VM_SNAPSHOTDIR}/temp-${vmno}
    local fc_socket=${fc_vmdir}/firecracker.sock
    local fc_pid=${fc_vmdir}/firecracker.pid
    local fc_fifo0=${fc_vmdir}/firecracker.fifo0
    local fc_fifo1=${fc_vmdir}/firecracker.fifo1
    local fc_uptimepid=${fc_vmdir}/uptime.pid

    mkdir -p ${fc_vmdir}
    rm -f ${fc_socket}
    rm -f ${fc_fifo0}
    rm -f ${fc_fifo1}
    if test -f ${fc_pid} ; then kill -9 ${fc_pid} >/dev/null 2>&1 ; fi
    mkfifo ${fc_fifo0}
    mkfifo ${fc_fifo1}
    (firecracker --api-sock ${fc_socket} < ${fc_fifo0} > ${fc_fifo1} 2>&1) &
    echo $! > ${fc_pid}
    echo "uptime" > ${fc_fifo0}
    (sed '/load average:/q' ${fc_fifo1} > /dev/null 2>&1)  &
    echo $! > ${fc_uptimepid}
}

# #######################################
# destroy the microVM
# #######################################

function fc_vm_destroy() {
    local vmno=${1}
    local fc_vmdir=${FC_VM_SNAPSHOTDIR}/temp-${vmno}
    local fc_pid=${fc_vmdir}/firecracker.pid
    local fc_uptimepid=${fc_vmdir}/uptime.pid

    kill -9 $(cat ${fc_pid}) > /dev/null 2>&1
    wait $(cat ${fc_pid}) 2>/dev/null
    kill -9 $(cat ${fc_uptimepid}) > /dev/null 2>&1
    rm -f ${fc_vmdir}/firecracker.fifo0
    rm -f ${fc_vmdir}/firecracker.fifo1
    rm -f ${fc_vmdir}/firecracker.sock
}

# #######################################
# reap all remaining firecracker VMs
# #######################################

function fc_vm_destroyall() {
    killall -9 firecracker > /dev/null 2>&1
    true
}

# #######################################
# start the microVM: set up snapshot files and root disk
# #######################################

function fc_vm_resume() {
    local vmno=${1}
    local fc_vmdir=${FC_VM_SNAPSHOTDIR}/temp-${vmno}
    local fc_rootdisk=/dev/dm-$((vmno+100))
    local fc_socket=${fc_vmdir}/firecracker.sock

    # wait for the API socket to appear
    while [ ! -S ${fc_socket} ]; do sleep 0.01; done

    curl -s --unix-socket "$fc_socket" -X PUT "http://localhost/snapshot/load" \
         -H "Content-Type: application/json" \
         -d "{
         \"snapshot_path\": \"${FC_VM_SNAPSHOT_FILE}\",
         \"mem_file_path\": \"${FC_VM_SNAPSHOT_MEM}\",
         \"enable_diff_snapshots\": false,
         \"resume_vm\": false
         }" || return 1

    curl -s --unix-socket "$fc_socket" -X PATCH "http://localhost/drives/rootfs" \
     -H "Content-Type: application/json" \
     -d "{
       \"drive_id\": \"rootfs\",
       \"path_on_host\": \"${fc_rootdisk}\"
       }" || return 1

    curl -s --unix-socket "$fc_socket" -X PATCH "http://localhost/vm" \
     -H "Content-Type: application/json" \
     -d '{
       "state": "Resumed"
     }' || return 1
}

# #######################################
# wait until the process monitoring the output FIFO exits
# #######################################

function fc_vm_wait() {
    local vmno=${1}
    local fc_vmdir=${FC_VM_SNAPSHOTDIR}/temp-${vmno}
    local fc_uptimepid=${fc_vmdir}/uptime.pid
    wait $(cat ${fc_uptimepid})
}
