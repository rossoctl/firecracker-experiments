#!/bin/bash

set -euo pipefail

if [ $0 != "-bash" ] ; then
    pushd `dirname "$0"` > /dev/null 2>&1
fi
export WORKDIR=$(pwd)
if [ $0 != "-bash" ] ; then
    popd > /dev/null  2>&1
fi

export SNAPSHOTDIR=${WORKDIR}/../snapshots/smolvm
mkdir -p ${SNAPSHOTDIR}

. ${WORKDIR}/smolvm.sh

fc_vm_destroyall
