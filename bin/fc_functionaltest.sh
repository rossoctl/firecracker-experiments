#!/bin/bash

if [ $0 != "-bash" ] ; then
    pushd `dirname "$0"` > /dev/null 2>&1
fi
export WORKDIR=$(pwd)
if [ $0 != "-bash" ] ; then
    popd > /dev/null  2>&1
fi

. ${WORKDIR}/../tp2/tp2.sh
. ${WORKDIR}/../microvm/microvm.sh

#. ${WORKDIR}/../qcow2/qcow2.sh
#. ${WORKDIR}/../qemu/qemu.sh

export SNAPSHOTDIR=$(realpath ${WORKDIR}/../snapshots)
export BASEROOTIMG=${SNAPSHOTDIR}/rootfs.ext4
export SNAPSHOT_FILE=${SNAPSHOTDIR}/snapshot_file.latest
export SNAPSHOT_MEM=${SNAPSHOTDIR}/snapshot_mem.latest

echo "Functional test with a single VM"
echo "========"

echo ">>>> Cleaning up previous tp2 snapshots"
killall -9 firecracker
fc_disk_destroy ${SNAPSHOTDIR}

set -x

echo ">>>> Setting up snapshotting system"
fc_disk_setup ${SNAPSHOTDIR} ${BASEROOTIMG} || exit 1

echo ">>>> Creating a snapshot for VM 1"
vmno=1
fc_dir=${SNAPSHOTDIR}/temp-${vmno}
fc_thinvolume=/dev/dm-$((vmno+100))
fc_disk_provision ${vmno} || exit 1

echo ">>>> Starting a microVM"
fc_microvm_create ${fc_dir} || exit 1

echo ">>>> Resuming microVM"
fc_microvm_resume ${fc_dir} ${SNAPSHOT_FILE} ${SNAPSHOT_MEM} ${fc_thinvolume} || exit 1

echo ">>>> Waiting for command completion"
fc_microvm_wait ${fc_dir} || exit 1

echo ">>>> Destroying microvm"
fc_microvm_destroy ${fc_dir}

echo ">>>> Destroying snapshot"
fc_disk_deprovision ${vmno}

echo ">>>> Cleaning up the overlay system"
fc_disk_destroy ${SNAPSHOTDIR}

rm -rf ${fc_dir}
