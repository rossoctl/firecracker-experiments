#!/bin/bash

if [ $0 != "-bash" ] ; then
    pushd `dirname "$0"` > /dev/null 2>&1
fi
export WORKDIR=$(pwd)
if [ $0 != "-bash" ] ; then
    popd > /dev/null  2>&1
fi

. ${WORKDIR}/tp2.sh
export SNAPSHOTDIR=${WORKDIR}/../snapshots
fc_disk_finalize ${SNAPSHOTDIR}
