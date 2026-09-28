#!/bin/bash

# #######################################
# qcow2-based storage layer for firecracker/qemu microVMs.
# Drop-in replacement for tp2/tp2.sh — same function names and calling convention.
#
# Uses qemu-img qcow2 copy-on-write overlays backed by a golden qcow2 image.
# No device-mapper involved — each VM gets a qcow2 file that can be passed
# directly to qemu as a block device.
# #######################################

function fc_disk_setup() {
    local snapshotdir=${1}
    FC_DISK_SNAPSHOTDIR=${snapshotdir}/qemu

    local goldenfs=${FC_DISK_SNAPSHOTDIR}/qemu-rootfs-snapshot.qcow2
    test -f ${goldenfs}
}

function fc_disk_finalize() {
    local snapshotdir=${1}
    true
}

function fc_disk_provision() {
    local fc_volid=${1}
    local fc_dir=${FC_DISK_SNAPSHOTDIR}/temp-${fc_volid}
    local q_rootfs=${fc_dir}/rootfs-clone.qcow2
    local goldenfs=${FC_DISK_SNAPSHOTDIR}/qemu-rootfs-snapshot.qcow2

    mkdir -p ${fc_dir}
    qemu-img create -f qcow2 -b ${goldenfs} -F qcow2 ${q_rootfs} > /dev/null 2>&1
}

function fc_disk_deprovision() {
    local fc_volid=${1}
    local fc_dir=${FC_DISK_SNAPSHOTDIR}/temp-${fc_volid}
    local q_rootfs=${fc_dir}/rootfs-clone.qcow2
    rm -f ${q_rootfs} > /dev/null 2>&1
}
