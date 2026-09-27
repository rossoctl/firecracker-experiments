#!/bin/bash

# #######################################
# Overlay-based storage layer for firecracker microVMs.
# Drop-in replacement for tp2/tp2.sh — same function names and calling convention.
#
# Uses dm-snapshot (CoW overlay files) instead of dm thin provisioning.
# The golden image is a dm linear+zero device backed by a loop mount of the rootfs.
# Each VM gets a qemu-img raw file as the CoW store, attached via losetup,
# then exposed as a dm snapshot of the golden image.
# #######################################

FC_DISK_POOL=${FC_DISK_POOL:-fc-disk}

# base image size: golden image is rootfs + 1200 zero sectors for dm-snapshot header room
FC_OVL_COW_SIZE=1200M

function fc_disk_setup() {
    local snapshotdir=${1}
    local rootfsimg=${snapshotdir}/rootfs.ext4
    FC_DISK_SNAPSHOTDIR=${snapshotdir}
    local golden=${FC_DISK_POOL}-base-rootfs

    if sudo dmsetup ls | grep -q "^${golden}\b"; then
        return 0
    fi

    local base_loop=$(sudo losetup --find --show --read-only ${rootfsimg})
    local base_sz=$(blockdev --getsz ${rootfsimg})
    local pad_sectors=1200

    printf "0 ${base_sz} linear ${base_loop} 0\n${base_sz} ${pad_sectors} zero" | \
        sudo dmsetup create ${golden}

    if [[ $? != 0 ]]; then
        echo "dmsetup failed creating golden image ${golden}"
        return 1
    fi

    sudo chown root:kvm /dev/mapper/${golden}
    sudo chown root:kvm $(readlink -f /dev/mapper/${golden})
    sudo chmod g+w $(readlink -f /dev/mapper/${golden})

    # store total sector count for snapshots
    FC_OVL_SNAP_SECTORS=$((base_sz + pad_sectors))
    echo ${FC_OVL_SNAP_SECTORS} > ${snapshotdir}/.ovl_snap_sectors

    return 0
}

function fc_disk_provision() {
    local fc_volid=${1}
    local fc_dir=${FC_DISK_SNAPSHOTDIR}/temp-${fc_volid}
    local MINOR=$((fc_volid + 100))
    local snap_name=${FC_DISK_POOL}-snap-${fc_volid}
    local golden=${FC_DISK_POOL}-base-rootfs
    local cow_img=${fc_dir}/overlay.ext4

    mkdir -p ${fc_dir}

    # read snapshot sector count saved by setup
    local snap_sectors=$(cat ${FC_DISK_SNAPSHOTDIR}/.ovl_snap_sectors 2>/dev/null)
    if [[ -z ${snap_sectors} ]]; then
        snap_sectors=$(sudo blockdev --getsz /dev/mapper/${golden})
    fi

    # create CoW backing file and attach to loop
    qemu-img create -f raw ${cow_img} ${FC_OVL_COW_SIZE} > /dev/null 2>&1
    local cow_loop=$(sudo losetup --find --show ${cow_img})

    # create dm snapshot: golden image + CoW overlay
    export DM_MAJOR=${DM_MAJOR:-$(grep device-mapper /proc/devices | awk '{print $1}')}
    echo "0 ${snap_sectors} snapshot /dev/mapper/${golden} ${cow_loop} P 8" | \
        sudo dmsetup create ${snap_name} --major ${DM_MAJOR} --minor ${MINOR}

    if [[ $? != 0 ]]; then
        echo "dmsetup create failed for snapshot ${snap_name}"
        sudo losetup -d ${cow_loop} > /dev/null 2>&1
        rm -f ${cow_img}
        return 1
    fi

    sudo chown root:kvm /dev/dm-${MINOR}
    sudo chmod 0660 /dev/dm-${MINOR}

    return 0
}

function fc_disk_deprovision() {
    local fc_volid=${1}
    local snap_name=${FC_DISK_POOL}-snap-${fc_volid}

    # grab the CoW loop device from the dm table before removing the device
    local cow_loop=$(sudo dmsetup table ${snap_name} 2>/dev/null | awk '{print $5}')

    sudo dmsetup remove ${snap_name} > /dev/null 2>&1

    # detach the CoW loop device
    if [[ -n ${cow_loop} ]]; then
        sudo losetup -d ${cow_loop} > /dev/null 2>&1
    fi

    return 0
}

function fc_disk_finalize() {
    local snapshotdir=${1}

    # remove all snapshot devices
    for device in $(sudo dmsetup ls | grep "^${FC_DISK_POOL}-snap-" | awk '{print $1}'); do
        sudo dmsetup remove ${device} > /dev/null 2>&1 || true
    done

    # remove golden image
    sudo dmsetup remove ${FC_DISK_POOL}-base-rootfs > /dev/null 2>&1 || true

    # detach loop devices associated with the snapshot directory
    if [[ -n ${snapshotdir} ]]; then
        for loop in $(sudo losetup | grep "${snapshotdir}" | awk '{print $1}'); do
            sudo losetup -d ${loop} > /dev/null 2>&1 || true
        done
        rm -f ${snapshotdir}/.ovl_snap_sectors
    fi

    return 0
}
