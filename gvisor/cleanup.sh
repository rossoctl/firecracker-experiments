#!/bin/bash

GVISOR_ROOT=/run/gvisor-test

for ctr in $(sudo runsc --root=${GVISOR_ROOT} list -q 2>/dev/null)
do
    echo ${ctr}
    sudo runsc --root=${GVISOR_ROOT} delete --force ${ctr} > /dev/null 2>&1
done

# unmount any leftover bundle rootfs overlays
for mnt in $(mount | grep 'snapshots/gvisor/bundle-' | awk '{print $3}')
do
    echo "unmounting ${mnt}"
    sudo umount "${mnt}" 2>/dev/null || true
done

sudo rm -rf /home/galmasi/fctest/snapshots/gvisor/bundle-* 2>/dev/null || true
