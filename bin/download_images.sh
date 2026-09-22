#!/bin/bash

if [ $0 != "-bash" ] ; then
    pushd `dirname "$0"` > /dev/null 2>&1
fi
export WORKDIR=$(pwd)
if [ $0 != "-bash" ] ; then
    popd > /dev/null  2>&1
fi

BASE_URL="https://s3.amazonaws.com/spec.ccfc.min/img/quickstart_guide/x86_64"
KERNEL="${WORKDIR}/../downloads/vmlinux.bin"
ROOTFS="${WORKDIR}/../downloads/rootfs.ext4"

if ! test -f ${KERNEL}
then
    echo ">>> Downloading kernel..."
    curl -fsSL -o "${KERNEL}" "${BASE_URL}/kernels/vmlinux.bin"
else
    echo ">>> Kernel already present."
fi

if ! test -f ${ROOTFS}
then
    echo ">>> Downloading rootfs..."
    curl -fsSL -o "${ROOTFS}" "${BASE_URL}/rootfs/bionic.rootfs.ext4"
else
    echo ">>> rootfs already present."
fi
