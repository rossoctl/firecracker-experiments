function fc_microvm_mksnapshot() {
    local kernel
    local rootfs
    local fc_dir

    local fc_socket=${fc_dir}/firecracker.sock
    local fc_pid=${fc_dir}/firecracker.pid
    local fc_fifo1=${fc_dir}/firecracker.fifo1
    local fc_uptimepid=${fc_dir}/uptime.pid

}

# #######################################
# create a firecracker microVM
# set up bidirectional communication with a pair of FIFOs
# pipe "uptime" into the input
# wait for "load average" to be printed on output
# #######################################

function fc_microvm_create() {
    local fc_dir=${1}    
    local fc_socket=${fc_dir}/firecracker.sock
    local fc_pid=${fc_dir}/firecracker.pid
    local fc_fifo0=${fc_dir}/firecracker.fifo0
    local fc_fifo1=${fc_dir}/firecracker.fifo1
    local fc_uptimepid=${fc_dir}/uptime.pid

    mkdir -p ${fc_dir}
    rm -f ${fc_socket}
    rm -f ${fc_fifo0}
    rm -f ${fc_fifo1}
    if test -f ${fc_pid} ; then kill -9 ${fc_pid} >/dev/null 2>&1 ; fi
    mkfifo ${fc_fifo0}
    mkfifo ${fc_fifo1}
    (firecracker --api-sock ${fc_socket} < ${fc_fifo0} > ${fc_fifo1} 2>&1) &    
    echo $! > ${fc_pid}
    echo "uptime" > ${fc_fifo0}
    (sed '/load average:/q' ${fc_fifo1} >/dev/null 2>&1)  &
    echo $! > ${fc_uptimepid}
}

# #######################################
# destroy the microVM
# #######################################

function fc_microvm_destroy() {
    local fc_dir=${1}    
    local fc_socket=${fc_dir}/firecracker.sock
    local fc_pid=${fc_dir}/firecracker.pid
    local fc_fifo0=${fc_dir}/firecracker.fifo0
    local fc_fifo1=${fc_dir}/firecracker.fifo1
    local fc_uptimepid=${fc_dir}/uptime.pid

    kill -9 $(cat ${fc_pid}) > /dev/null 2>&1
    wait $(cat ${fc_pid}) > /dev/null 2>&1
    kill -9 $(cat ${fc_uptimepid}) > /dev/null 2>&1
    rm -f ${fc_fifo0}
    rm -f ${fc_fifo1}
    rm -f ${fc_socket}
}

# #######################################
# start the microVM: set up snapshot files and root disk
# #######################################

function fc_microvm_resume() {
    local fc_dir=${1}
    local fc_snapshot_file=${2}
    local fc_snapshot_mem=${3}
    local fc_rootdisk=${4}
    local fc_socket=${fc_dir}/firecracker.sock

    curl -s --unix-socket "$fc_socket" -X PUT "http://localhost/snapshot/load" \
         -H "Content-Type: application/json" \
         -d "{ 
         \"snapshot_path\": \"${fc_snapshot_file}\",
         \"mem_file_path\": \"${fc_snapshot_mem}\",
         \"enable_diff_snapshots\": false,
         \"resume_vm\": false
         }" && \
    curl -s --unix-socket "$fc_socket" -X PATCH "http://localhost/drives/rootfs" \
     -H "Content-Type: application/json" \
     -d "{
       \"drive_id\": \"rootfs\",
       \"path_on_host\": \"${fc_rootdisk}\"
       }" && \
    curl -s --unix-socket "$fc_socket" -X PATCH "http://localhost/vm" \
     -H "Content-Type: application/json" \
     -d '{
       "state": "Resumed"
     }'
}

# #######################################
# wait until the process monitoring the output FIFO exits
# #######################################

function fc_microvm_wait() {
    local fc_dir=${1}
    local fc_uptimepid=${fc_dir}/uptime.pid
    wait $(cat ${fc_uptimepid})
}
