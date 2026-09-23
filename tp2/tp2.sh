#!/bin/bash

# #######################################
# set up a thin pool making copies of the root file system
# hard coded stuff: 20G thin pool size
# the thin pool is called fc-tp2-data and fc-tp2-meta
# the original FS is /dev/mapper/fc-tp2-base-rootfs
# the snapshots are tp2-snap-<volid> and are associated with dev mapper <volid>+100
# #######################################

function fc_tp2_setup() {
    local snapshotdir=${1}
    local rootfsimg=${2:-${snapshotdir}/rootfs.ext4}

    # local decisions: total storage for thin pools
    local datasize=20G
    local DATA_SECTORS=$((20 * 1024 * 1024 * 2))   # 20GB in 512-byte sectors
    local BLOCK_SIZE=128                             # 64KB in 512-byte sectors
    local metadatasize=64M
    
    # Data device — 20GB sparse (takes ~0 bytes on disk initially)
    truncate -s ${datasize} ${snapshotdir}/fc-tp2-data.img
    local DATA_LOOP=$(sudo losetup --find --show ${snapshotdir}/fc-tp2-data.img)

    # Metadata sizing formula: 48 * data_size / block_size. For 20GB data with 64KB
    # blocks that's ~15MB — 64MB gives headroom.
    truncate -s ${metadatasize} ${snapshotdir}/fc-tp2-meta.img
    local META_LOOP=$(sudo losetup --find --show ${snapshotdir}/fc-tp2-meta.img)

    # zero out the meta device
    sudo dd if=/dev/zero of=${META_LOOP} bs=4096 count=1 > /dev/null 2>&1

    # setup the pool
    sudo dmsetup create fc-tp2 --table "0 ${DATA_SECTORS} thin-pool ${META_LOOP} ${DATA_LOOP} ${BLOCK_SIZE} 0"

    # Create thin device ID 0 in the pool
    sudo dmsetup message /dev/mapper/fc-tp2 0 "create_thin 0"

    # Activate it (5GB = 10485760 sectors)
    local ROOTFS_SECTORS=$((5 * 1024 * 1024 * 2))
    sudo dmsetup create fc-tp2-base-rootfs --table "0 ${ROOTFS_SECTORS} thin /dev/mapper/fc-tp2 0"

    # Write the golden rootfs
    sudo dd if=${rootfsimg} of=/dev/mapper/fc-tp2-base-rootfs bs=4M > /dev/null 2>&1
}

# #######################################
# fc_tp2_destroy: delete everything
# #######################################

function fc_tp2_destroy() {
    
    # remove all thin devices
    for device in $(sudo dmsetup status --target thin | grep ^fc-tp2 | awk '{ print $1 }' | sed "s/:$//")
    do
        sudo dmsetup remove ${device} > /dev/null 2>&1 || true
    done
    
    # assume all other snapshots are taken care of
    sudo dmsetup remove fc-tp2-base-rootfs > /dev/null 2>&1 || true

    # delete pool
    sudo dmsetup remove fc-tp2 > /dev/null 2>&1 || true

    # delete loop devices
    (sudo losetup | grep "fc-tp2-data.img" | awk '{ print $1 }' | xargs sudo losetup -d > /dev/null 2>&1) || true
    (sudo losetup | grep "fc-tp2-meta.img" | awk '{ print $1 }' | xargs sudo losetup -d > /dev/null 2>&1) || true
}

# #######################################
# provision a logical volume in the thin pool
# #######################################

export DM_MAJOR=$(grep device-mapper /proc/devices | awk '{print $1}')
export ROOTFS_SECTORS=$((5 * 1024 * 1024 * 2))

function fc_tp2_provision_opt() {
    local fc_dir=${1}
    local fc_volid=${2}
    local MINOR=$((fc_volid+100))

    sudo bash -c "
    dmsetup message /dev/mapper/fc-tp2 0 \"create_snap ${fc_volid} 0\"
    dmsetup create --noudevsync fc-tp2-snap-${fc_volid}  --major ${DM_MAJOR} --minor ${MINOR} --table \"0 ${ROOTFS_SECTORS} thin /dev/mapper/fc-tp2 ${fc_volid}\"
    chown -R root:kvm /dev/dm-${MINOR}
    chmod g+w /dev/dm-${MINOR}
"
}

function fc_tp2_provision_old() {
    local fc_dir=${1}
    local fc_volid=${2}
    local MINOR=$((fc_volid+100))
    sudo dmsetup message /dev/mapper/fc-tp2 0 "create_snap ${fc_volid} 0" || echo "snap create failed"
    sudo dmsetup create --noudevsync fc-tp2-snap-${fc_volid}  --major ${DM_MAJOR} --minor ${MINOR} --table "0 ${ROOTFS_SECTORS} thin /dev/mapper/fc-tp2 ${fc_volid}" || echo "devicemapper create failed"
    sudo chown -R root:kvm /dev/dm-${MINOR}
    sudo chmod g+w /dev/dm-${MINOR}
}

function fc_tp2_provision() {
    tp2prov ${2}
}


# #######################################
# deprovision
# #######################################

function fc_tp2_deprovision_old() {
    local fc_volid=${1}
    sudo dmsetup remove --noudevsync fc-tp2-snap-${fc_volid}
    sudo dmsetup message /dev/mapper/fc-tp2 0 "delete ${fc_volid}"
}

function fc_tp2_deprovision() {
    tp2prov -d ${1}
}

