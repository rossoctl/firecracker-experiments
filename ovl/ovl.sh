# ###########################################
# create a base system for making overlays for microvms
# ###########################################

export FC_OVL_GOLDENIMAGE=fc_ovl_goldenimage
export FC_OVL_SIZE=1200

function fc_ovl_setup() {
    local SNAPSHOTDIR=${1}
    local BASEROOTIMG=${2}
    if ! (sudo dmsetup ls | grep -q ${FC_OVL_GOLDENIMAGE})
    then
        local base_loop=$(sudo losetup --find --show --read-only ${BASEROOTIMG})
        local base_sz=$(blockdev --getsz ${BASEROOTIMG})
        printf "0 $base_sz linear $base_loop 0\n$base_sz $FC_OVL_SIZE zero" | \
        sudo dmsetup create ${FC_OVL_GOLDENIMAGE}
        if [[ $? != 0 ]]
        then
            echo "dmsetup failed for goldenimage"
            exit 1
        fi
        sudo chown -R root:kvm /dev/mapper/${FC_OVL_GOLDENIMAGE}
        sudo chown -R root:kvm $(readlink -f /dev/mapper/${FC_OVL_GOLDENIMAGE})
        sudo chmod g+w $(readlink -f /dev/mapper/${FC_OVL_GOLDENIMAGE})
    fi
    return 0
}

# #######################################
# destroy the overlay system
# #######################################

function fc_ovl_destroy() {
    sudo dmsetup remove /dev/mapper/overlay-* > /dev/null 2>&1
    sudo dmsetup remove /dev/mapper/${FC_OVL_GOLDENIMAGE} >/dev/null 2>&1
    return 0
}

# #######################################
# create an overlay file, mount it on a loop, create a device mapper entry
# #######################################

function fc_ovl_provision() {
    local fc_dir=${1}
    local fc_overlayname=${2}
    local fc_overlayimg=${fc_dir}/overlay.ext4
    if ! (sudo dmsetup ls | grep -q ${fc_overlayname})
    then
        # create overlay image and loop device
        mkdir -p ${fc_dir}
        qemu-img create -f raw ${fc_overlayimg} 1200M > /dev/null 2>&1
        if [[ $? != 0 ]]
        then
            echo "Failed to create overlay file ${fc_overlayimg}"
            exit 1
        fi
        local OVERLAY_LOOP=$(sudo losetup --find --show ${fc_overlayimg})
        if [[ ${fc_overlaysize} != $(blockdev --getsz ${fc_overlayimg}) ]]
        then
            echo "Mismatched overlay size"
            exit 1
        fi
        # create overlay mapper image
        echo "0 ${fc_overlaysize} snapshot /dev/mapper/${FC_OVL_GOLDENIMAGE} $OVERLAY_LOOP P 8" | \
        sudo dmsetup create ${fc_overlayname} && \
            sudo chown -R root:kvm /dev/mapper/${fc_overlayname} && \
            sudo chown -R root:kvm $(readlink -f /dev/mapper/$fc_overlayname) && \
            sudo chmod g+w $(readlink -f /dev/mapper/$fc_overlayname)        
        if [[ $? != 0 ]]
        then
            echo "dmsetup failed for VM overlay"
            exit 1
        fi
    fi
    return 0
}

# #######################################
# deprovision and destroy an overlay file
# #######################################

function fc_overlay_deprovision() {
    local fc_dir=${1}
    local fc_overlayname=${2}
    local fc_overlayimg=${fc_dir}/overlay.ext4
    sudo dmsetup remove ${fc_overlayname} > /dev/null 2>&1
    loopdevice=$(sudo losetup | grep ${fc_dir} | awk '{ print $1 }')
    sudo losetup -d ${loopdevice} > /dev/null 2>&1
    rm -f ${fc_overlayimg}
}


