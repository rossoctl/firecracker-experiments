#!/bin/bash

if [ $0 != "-bash" ] ; then
    pushd `dirname "$0"` > /dev/null 2>&1
fi
export WORKDIR=$(pwd)
if [ $0 != "-bash" ] ; then
    popd > /dev/null  2>&1
fi

export fc_dir=${WORKDIR}/..

. ${fc_dir}/microvm/microvm.sh

fc_microvm_mksnapshot ${fc_dir}

