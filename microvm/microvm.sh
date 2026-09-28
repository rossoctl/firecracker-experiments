# #######################################
# fc_vm_setup: initialize state for microvm operations
# Must be called once before create/resume/wait/destroy.
# #######################################

function fc_vm_setup() {
    local snapshotdir=${1}
    export FC_VM_SNAPSHOTDIR=${snapshotdir}/microvm
    export FC_VM_SNAPSHOT_FILE=${snapshotdir}/microvm/snapshot_file.latest
    export FC_VM_SNAPSHOT_MEM=${snapshotdir}/microvm/snapshot_mem.latest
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
