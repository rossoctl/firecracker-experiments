


# #######################################
# set up a thin pool making copies of the root file system
# #######################################

function fc_thinpool_setup() {
    local rootfsimg=${SNAPSHOTDIR}/rootfs.ext4

    if ! sudo vgdisplay | grep -q firecracker-vg
    then
    
        # Create a 20GB sparse file (takes up 0 bytes initially)                                                                 
        #truncate -s 20G /${SNAPSHOTDIR}/firecracker-backing.img || exit 1
        qemu-img create -f raw /${SNAPSHOTDIR}/firecracker-backing.img 20G > /dev/null 2>&1
        
        # Attach the file to a loop device
        local loopdev=$(sudo losetup --find --show ${SNAPSHOTDIR}/firecracker-backing.img)

        # create a volume group for the backing file    
        sudo pvcreate ${loopdev} >/dev/null 2>&1
        sudo vgcreate firecracker-vg ${loopdev} > /dev/null 2>&1
        
        # create a thin pool with logical volumes
        sudo lvcreate --extents 95%FREE --thinpool firecracker-pool firecracker-vg > /dev/null 2>&1
        
        # copy the original rootfs into the volume group
        sudo lvcreate -V 5G --thin firecracker-vg/firecracker-pool --name base-rootfs > /dev/null 2>&1
        sudo dd if=${rootfsimg} of=/dev/firecracker-vg/base-rootfs bs=4M > /dev/null 2>&1
    fi
}

# #######################################
# destroy the complete thin pool and all logical volumes in it
# #######################################

function fc_thinpool_destroy() {
    # remove the volume group and all logical volumes
    sudo vgremove firecracker-vg --yes > /dev/null 2>&1

    # find the loop device and remove it
    losetup | grep "firecracker-backing.img" | awk '{ print $1 }' | xargs sudo losetup -d > /dev/null 2>&1
}

# #######################################
# provision a logical volume in the thin pool
# #######################################

function fc_thinpool_provision() {
    local fc_thinvolume=${1}

    sudo lvcreate --snapshot --name ${fc_thinvolume} firecracker-vg/base-rootfs  >/dev/null 2>&1
    sudo lvchange -ay -K firecracker-vg/${fc_thinvolume} > /dev/null 2>&1

    sudo chown -R root:kvm /dev/firecracker-vg/${fc_thinvolume}
    sudo chown -R root:kvm $(readlink -f /dev/firecracker-vg/${fc_thinvolume})
}


function fc_thinpool_deprovision() {
    local fc_thinvolume=${1}
    sudo lvremove -y ${fc_thinvolume} > /dev/null 2>&1
}


