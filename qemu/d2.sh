#!/bin/bash

if [ $0 != "-bash" ] ; then
    pushd `dirname "$0"` > /dev/null 2>&1
fi
export WORKDIR=$(pwd)
if [ $0 != "-bash" ] ; then
    popd > /dev/null  2>&1
fi

. ${WORKDIR}/../qemu/qemu_init.sh

#set -x
export FCDIR=$(realpath ${WORKDIR}/..)
fc_qemuvm_snapshot_makesnapshot ${FCDIR}

