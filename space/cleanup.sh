#!/bin/bash

# Manual cleanup for the space backend.
#
# The driver only deletes sandboxes whose labels it recorded
# (snapshots/space/sbx-*.id); sandboxes from aborted runs whose ID
# files were lost are otherwise left behind. This script sweeps the
# SPACE_NODE directly: it deletes every sandbox on that node —
# including any not started by fctest, so check
# `space-sbxmgr list` first if in doubt.

cd $(dirname $0)
. ./space.sh

labels=$(ssh ${SPACE_SSH_OPTS} ${SPACE_HOST} "docker exec ${SPACE_NODE} /space/bin/space-sbxmgr list 2>/dev/null" | awk -F'│' '/^│/ { gsub(/ /, "", $2); if ($2 != "" && $2 != "ID(short)") print $2 }')

if [ -z "${labels}" ] ; then
    echo "space cleanup: no sandboxes on ${SPACE_HOST}/${SPACE_NODE}"
    exit 0
fi

for label in ${labels} ; do
    echo "deleting ${label}"
    space_cli delete --blocking ${label} > /dev/null 2>&1
done
