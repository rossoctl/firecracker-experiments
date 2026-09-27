#!/bin/bash

if [ $0 != "-bash" ] ; then
    pushd `dirname "$0"` > /dev/null 2>&1
fi
export WORKDIR=$(pwd)
if [ $0 != "-bash" ] ; then
    popd > /dev/null  2>&1
fi

#. ${WORKDIR}/../tp2/tp2.sh
#. ${WORKDIR}/../microvm/microvm.sh

. ${WORKDIR}/../qcow2/qcow2.sh
. ${WORKDIR}/../qemu/qemu.sh

export SNAPSHOTDIR=$(realpath ${WORKDIR}/../snapshots)

echo "Functional test with a single VM"
echo "========"

echo ">>>> Cleaning up previous tp2 snapshots"
fc_disk_finalize ${SNAPSHOTDIR}
fc_vm_destroyall

echo ">>>> Setting up snapshotting system"
fc_disk_setup ${SNAPSHOTDIR} || exit 1
fc_vm_setup ${SNAPSHOTDIR}

echo ">>>> Creating a snapshot for VM 1"
vmno=1
fc_disk_provision ${vmno} || exit 1

echo ">>>> Starting a microVM"
fc_vm_create ${vmno} || exit 1

echo ">>>> Resuming microVM"
fc_vm_resume ${vmno} || exit 1

echo ">>>> Waiting for command completion"
fc_vm_wait ${vmno} || exit 1

echo ">>>> Destroying microvm"
fc_vm_destroy ${vmno}

echo ">>>> Destroying snapshot"
fc_disk_deprovision ${vmno}

echo ">>>> Cleaning up the overlay system"
fc_vm_destroyall
fc_disk_finalize ${SNAPSHOTDIR}

rm -rf ${SNAPSHOTDIR}/temp-${vmno}
