#!/bin/bash

if [ $0 != "-bash" ] ; then
    pushd `dirname "$0"` > /dev/null 2>&1
fi
export WORKDIR=$(pwd)
if [ $0 != "-bash" ] ; then
    popd > /dev/null  2>&1
fi

export SNAPSHOTDIR=$(realpath ${WORKDIR}/../snapshots)

# ───────────────────────────────────────────────────────────
# Usage / CLI
# ───────────────────────────────────────────────────────────

function usage() {
    cat <<'EOF'
Usage: functionaltest.sh [OPTIONS]

Single-VM functional test of the full VM lifecycle.

Options:
  -b BACKEND      Backend: "fc" (default), "qemu", "kata", "smolvm", "gvisor", "e2b", "space"
  -h              Show this help
EOF
}

BACKEND=fc

while getopts "b:h" opt; do
    case $opt in
        b) BACKEND=$OPTARG ;;
        h) usage; exit 0 ;;
        *) usage; exit 1 ;;
    esac
done

case ${BACKEND} in
    fc)
        . ${WORKDIR}/../tp2/tp2.sh
        . ${WORKDIR}/../microvm/microvm.sh
        ;;
    qemu)
        . ${WORKDIR}/../qcow2/qcow2.sh
        . ${WORKDIR}/../qemu/qemu.sh
        ;;
    kata)
        . ${WORKDIR}/../kata/kata.sh
        . ${WORKDIR}/../nostore/nostore.sh
        ;;
    smol*)
        . ${WORKDIR}/../smolvm/smolvm.sh
        . ${WORKDIR}/../nostore/nostore.sh
        ;;
    gvisor)
        . ${WORKDIR}/../gvisor/gvisor.sh
        . ${WORKDIR}/../nostore/nostore.sh
        ;;
    e2b)
        . ${WORKDIR}/../e2b/e2b.sh
        . ${WORKDIR}/../nostore/nostore.sh
        ;;
    space)
        . ${WORKDIR}/../space/space.sh
        . ${WORKDIR}/../nostore/nostore.sh
        ;;
    *)
        echo "functionaltest: unknown backend '${BACKEND}'" >&2
        exit 1
        ;;
esac

echo "Functional test with a single VM (backend: ${BACKEND})"
echo "========"

echo ">>>> Cleaning up previous runs"
fc_disk_finalize ${SNAPSHOTDIR}
fc_vm_destroyall

echo ">>>> Setting up snapshotting system"
fc_disk_setup ${SNAPSHOTDIR} || exit 1
fc_vm_setup ${SNAPSHOTDIR} || exit 1

echo ">>>> Creating a snapshot for VM 1"
vmno=1
fc_disk_provision ${vmno} || exit 1

echo ">>>> Starting a VM"
fc_vm_create ${vmno} || exit 1

echo ">>>> Resuming VM"
fc_vm_resume ${vmno} || exit 1

echo ">>>> Waiting for command completion"
fc_vm_wait ${vmno} || exit 1

echo ">>>> Destroying VM"
fc_vm_destroy ${vmno}

echo ">>>> Destroying snapshot"
fc_disk_deprovision ${vmno}

echo ">>>> Cleaning up"
fc_vm_destroyall
fc_disk_finalize ${SNAPSHOTDIR}

rm -rf ${SNAPSHOTDIR}/temp-${vmno}
