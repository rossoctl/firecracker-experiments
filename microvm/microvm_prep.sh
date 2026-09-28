#!/bin/bash

set -euo pipefail

if [ $0 != "-bash" ] ; then
    pushd `dirname "$0"` > /dev/null 2>&1
fi
export WORKDIR=$(pwd)
if [ $0 != "-bash" ] ; then
    popd > /dev/null  2>&1
fi

export DOWNLOADDIR=${WORKDIR}/../downloads/microvm
export SNAPSHOTDIR=${WORKDIR}/../snapshots/microvm
mkdir -p ${DOWNLOADDIR}
mkdir -p ${SNAPSHOTDIR}

# download parameters for firecracker VMs
export BASE_URL="https://s3.amazonaws.com/spec.ccfc.min/img/quickstart_guide/x86_64"
export DL_KERNEL="${DOWNLOADDIR}/vmlinux.bin"
export DL_ROOTFS="${DOWNLOADDIR}/rootfs.ext4"

# #############################################
# running  downloads
# #############################################

function fc_microvm_ensure_downloads() {
    mkdir -p ${DOWNLOADDIR}
    
    if ! test -f ${DL_KERNEL}
    then
        echo -n ">>> Downloading FC kernel..."
        curl -fsSL -o "${DL_KERNEL}" "${BASE_URL}/kernels/vmlinux.bin" || exit 1
        echo "done"
    else
        echo ">>> Downloading FC kernel: already present."
    fi
    
    if ! test -f ${DL_ROOTFS}
    then
        echo -n ">>> Downloading FC rootfs..."
        curl -fsSL -o "${DL_ROOTFS}" "${BASE_URL}/rootfs/bionic.rootfs.ext4" || exit 1
        echo "done"
    else
        echo ">>> Downloading FC rootfs: already present."
    fi
}

function fc_microvm_mksnapshot() {
    local fc_config_template=${WORKDIR}/config.json.in

    # copy the root file system into the snapshot directory
    echo ">>> Making FC snapshot: 1. copying rootfs to snapshot dir"
    mkdir -p ${SNAPSHOTDIR}
    local fc_snfile=${SNAPSHOTDIR}/snapshot_file.latest
    local fc_memfile=${SNAPSHOTDIR}/snapshot_mem.latest
    local fc_rootfs=${SNAPSHOTDIR}/rootfs.ext4
    cp -f ${DL_ROOTFS} ${fc_rootfs} || exit 1

    # preliminaries: patch firecracker configuration
    # with locations of kernel and rootfs
    # the kernel is readonly, we don't copy it
    # the rootfs changes, so we use the copy
    echo ">>>> Patching firecracker configuration"
    cat ${fc_config_template} | \
        sed "s^%%kernel_img%%^${DL_KERNEL}^" | \
        sed "s^%%rootfs_img%%^${fc_rootfs}^" > \
            ${SNAPSHOTDIR}/config.json || exit 1

    # snapshot directory
    local fc_socket=${SNAPSHOTDIR}/firecracker.sock
    local fc_pid=${SNAPSHOTDIR}/firecracker.pid
    local fc_fifo1=${SNAPSHOTDIR}/firecracker.fifo1
    killall -9 firecracker >/dev/null 2>&1 || true
    rm -f ${fc_socket}
    rm -f ${fc_fifo1}

    # start firecracker process
    echo ">>>> Starting firecracker"
    (firecracker --api-sock ${fc_socket} --config-file ${SNAPSHOTDIR}/config.json < /dev/null > ${fc_fifo1} 2>&1) &
    echo $! > ${fc_pid}

    if ps auxw | grep -q "$(cat ${fc_pid})"
    then
        echo "     firecracker is running"
    fi

    # wait for the login prompt
    echo ">>>> Waiting for login prompt"
    (tail -f ${fc_fifo1} | sed "/automatic login/q" | tail -1) || true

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

    echo ">>>> Killing microVM"
    kill $(cat ${fc_pid}) || exit 1
    echo ">>>> Waiting on microvm process"
    wait $(cat ${fc_pid}) || true
    echo ">>>> Removing all pid files"
    rm -f ${fc_pid}
    rm -f ${fc_socket}
    rm -f ${fc_fifo1}
    test -f ${fc_snfile}
}

fc_microvm_ensure_downloads
fc_microvm_mksnapshot
