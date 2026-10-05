#!/bin/bash

# #######################################
# #######################################

function fc_disk_setup() {
    local snapshotdir=${1}
    return 0
}

function fc_disk_provision() {
    local fc_volid=${1}
    return 0
}

function fc_disk_deprovision() {
    local fc_volid=${1}
    return 0
}

function fc_disk_finalize() {
    local snapshotdir=${1}
    return 0
}
