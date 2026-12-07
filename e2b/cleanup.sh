#!/bin/bash

# Manual cleanup for the e2b backend.
#
# The driver only kills sandboxes whose IDs it recorded
# (snapshots/e2b/sbx-*.id); sandboxes from aborted runs whose ID files
# were lost are otherwise left to their sandbox timeout. This script
# sweeps the deployment directly: it kills every sandbox created from
# E2B_TEMPLATE — including any not started by fctest, so check
# `e2b sandbox list -t ${E2B_TEMPLATE}` first if in doubt.

cd $(dirname $0)
. ./e2b.sh

ids=$(e2b_cli "sandbox list --state running,paused --template ${E2B_TEMPLATE} --limit 0 --format json | jq -r '.[].sandboxId'")

if [ -z "${ids}" ] ; then
    echo "e2b cleanup: no sandboxes for template '${E2B_TEMPLATE}'"
    exit 0
fi

for id in ${ids} ; do
    echo "killing ${id}"
done
e2b_cli sandbox kill ${ids}
