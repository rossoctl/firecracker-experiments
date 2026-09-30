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

# #############################################
# create the golden smolvm machine and checkpoint it.
# analogous to microvm_prep.sh: boot a VM once,
# pause it at a known state, capture RAM + CPU + disks
# into snapshots/smolvm/snapshot.checkpoint.
# #############################################

function fc_smolvm_mksnapshot() {
    local checkpoint=${SNAPSHOTDIR}/snapshot.checkpoint
    local machinename=smolgolden

    # clean up any previous golden machine
    smolvm machine stop --name ${machinename} > /dev/null 2>&1 || true
    smolvm machine delete --name ${machinename} > /dev/null 2>&1 || true
    rm -rf ${checkpoint}

    echo ">>> Creating golden smolvm machine"
    # small resources: the test framework runs many of these in parallel.
    # 1 vCPU / 128 MiB matches the firecracker microvm configuration.
    smolvm machine create \
         --net \
         --image alpine \
         --cpus 1 \
         --mem 128 \
         --name ${machinename}

    echo ">>> Starting golden machine"
    smolvm machine start --name ${machinename}

    echo ">>> Waiting for machine to be ready"
    # run a trivial command to confirm the agent is up
    smolvm machine exec --name ${machinename} -- true

    echo ">>> Taking checkpoint"
    smolvm machine checkpoint --name ${machinename} --output ${checkpoint}

    echo ">>> Removing golden machine"
    smolvm machine stop --name ${machinename} > /dev/null 2>&1 || true
    smolvm machine delete --name ${machinename} > /dev/null 2>&1 || true

    test -f ${checkpoint}
    echo ">>> Checkpoint written to ${checkpoint}"
}

fc_smolvm_mksnapshot
