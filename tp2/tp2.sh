#!/bin/bash

# #######################################
# set up a thin pool making copies of the root file system
# hard coded stuff: 20G thin pool size
# the thin pool is called ${FC_DISK_POOL}-data and ${FC_DISK_POOL}-meta
# the original FS is /dev/mapper/${FC_DISK_POOL}-base-rootfs
# the snapshots are ${FC_DISK_POOL}-snap-<volid> and are associated with dev mapper <volid>+100
# #######################################

FC_DISK_POOL=${FC_DISK_POOL:-fc-disk}

function fc_disk_setup() {
    local snapshotdir=${1}
    export FC_DISK_SNAPSHOTDIR=${snapshotdir}/microvm
    local rootfsimg=${snapshotdir}/microvm/rootfs.ext4

    # local decisions: total storage for thin pools
    local datasize=20G
    local DATA_SECTORS=$((20 * 1024 * 1024 * 2))   # 20GB in 512-byte sectors
    local BLOCK_SIZE=128                             # 64KB in 512-byte sectors
    local metadatasize=64M

    # Data device — 20GB sparse (takes ~0 bytes on disk initially)
    truncate -s ${datasize} ${snapshotdir}/microvm/${FC_DISK_POOL}-data.img
    local DATA_LOOP=$(sudo losetup --find --show ${snapshotdir}/microvm/${FC_DISK_POOL}-data.img)

    # Metadata sizing formula: 48 * data_size / block_size. For 20GB data with 64KB
    # blocks that's ~15MB — 64MB gives headroom.
    truncate -s ${metadatasize} ${snapshotdir}/microvm/${FC_DISK_POOL}-meta.img
    local META_LOOP=$(sudo losetup --find --show ${snapshotdir}/microvm/${FC_DISK_POOL}-meta.img)

    # zero out the meta device
    sudo dd if=/dev/zero of=${META_LOOP} bs=4096 count=1 > /dev/null 2>&1

    # setup the pool
    sudo dmsetup create ${FC_DISK_POOL} --table "0 ${DATA_SECTORS} thin-pool ${META_LOOP} ${DATA_LOOP} ${BLOCK_SIZE} 0"

    # Create thin device ID 0 in the pool
    sudo dmsetup message /dev/mapper/${FC_DISK_POOL} 0 "create_thin 0"

    # Activate it (5GB = 10485760 sectors)
    local ROOTFS_SECTORS=$((5 * 1024 * 1024 * 2))
    sudo dmsetup create ${FC_DISK_POOL}-base-rootfs --table "0 ${ROOTFS_SECTORS} thin /dev/mapper/${FC_DISK_POOL} 0"

    # Write the golden rootfs
    sudo dd if=${rootfsimg} of=/dev/mapper/${FC_DISK_POOL}-base-rootfs bs=4M > /dev/null 2>&1
}

# #######################################
# fc_disk_finalize: delete everything
# #######################################

function fc_disk_finalize() {
    local snapshotdir=${1}

    # remove all thin devices
    for device in $(sudo dmsetup status --target thin | grep "^${FC_DISK_POOL}" | awk '{ print $1 }' | sed "s/:$//")
    do
        sudo dmsetup remove ${device} > /dev/null 2>&1 || true
    done

    # assume all other snapshots are taken care of
    sudo dmsetup remove ${FC_DISK_POOL}-base-rootfs > /dev/null 2>&1 || true

    # delete pool
    sudo dmsetup remove ${FC_DISK_POOL} > /dev/null 2>&1 || true

    # delete loop devices
    (sudo losetup | grep "${FC_DISK_POOL}-data.img" | awk '{ print $1 }' | xargs sudo losetup -d > /dev/null 2>&1) || true
    (sudo losetup | grep "${FC_DISK_POOL}-meta.img" | awk '{ print $1 }' | xargs sudo losetup -d > /dev/null 2>&1) || true
}

# #######################################
# provision a logical volume in the thin pool
# #######################################

function fc_disk_provision() {
    local fc_volid=${1}
    tp2prov_opt -p ${FC_DISK_POOL} ${fc_volid}
}

export DM_MAJOR=$(grep device-mapper /proc/devices | awk '{print $1}')
export ROOTFS_SECTORS=$((5 * 1024 * 1024 * 2))

function fc_disk_provision_orig() {
    local fc_dir=${1}
    local fc_volid=${2}
    local MINOR=$((fc_volid+100))
    sudo dmsetup message /dev/mapper/${FC_DISK_POOL} 0 "create_snap ${fc_volid} 0" || echo "snap create failed"
    sudo dmsetup create --noudevsync ${FC_DISK_POOL}-snap-${fc_volid}  --major ${DM_MAJOR} --minor ${MINOR} --table "0 ${ROOTFS_SECTORS} thin /dev/mapper/${FC_DISK_POOL} ${fc_volid}" || echo "devicemapper create failed"
    sudo chown -R root:kvm /dev/dm-${MINOR}
    sudo chmod g+w /dev/dm-${MINOR}
}

function fc_disk_provision_opt() {
    local fc_dir=${1}
    local fc_volid=${2}
    local MINOR=$((fc_volid+100))

    sudo bash -c "
    dmsetup message /dev/mapper/${FC_DISK_POOL} 0 \"create_snap ${fc_volid} 0\"
    dmsetup create --noudevsync ${FC_DISK_POOL}-snap-${fc_volid}  --major ${DM_MAJOR} --minor ${MINOR} --table \"0 ${ROOTFS_SECTORS} thin /dev/mapper/${FC_DISK_POOL} ${fc_volid}\"
    chown -R root:kvm /dev/dm-${MINOR}
    chmod g+w /dev/dm-${MINOR}
"
}


# #######################################
# deprovision
# #######################################

function fc_disk_deprovision_old() {
    local fc_volid=${1}
    sudo dmsetup remove --noudevsync ${FC_DISK_POOL}-snap-${fc_volid}
    sudo dmsetup message /dev/mapper/${FC_DISK_POOL} 0 "delete ${fc_volid}"
}

function fc_disk_deprovision() {
    local fc_volid=${1}
    tp2prov -p ${FC_DISK_POOL} -d ${fc_volid}
}
