# #######################################
# gVisor VM layer — drop-in replacement for microvm/microvm.sh.
# Same function names (fc_vm_*) and calling convention.
#
# Calls runsc directly (OCI create/start/wait/delete lifecycle),
# bypassing the containerd shim which has a version incompatibility
# with containerd v2.4.  Each container gets its own OCI bundle
# under FC_VM_SNAPSHOTDIR/bundle-<vmno>.
#
# Pair with nostore/nostore.sh (no-op storage layer).
# #######################################

FC_GVISOR_ROOT=/run/gvisor-test
FC_GVISOR_ALPINE_FS=""

# #######################################
# #######################################

function fc_vm_setup() {
    local snapshotdir=${1}
    FC_VM_SNAPSHOTDIR=${snapshotdir}/gvisor
    sudo mkdir -p ${FC_VM_SNAPSHOTDIR}
    sudo mkdir -p ${FC_GVISOR_ROOT}

    # locate the alpine image's unpacked layer in containerd's snapshot store
    FC_GVISOR_ALPINE_FS=$(sudo find /var/lib/containerd/io.containerd.snapshotter.v1.overlayfs/snapshots \
        -maxdepth 2 -name 'fs' | while read d; do
            sudo test -e "${d}/bin/busybox" 2>/dev/null && echo "${d}" && break
        done)
    if [ -z "${FC_GVISOR_ALPINE_FS}" ]; then
        echo "gvisor: cannot find alpine rootfs layer in containerd snapshots" >&2
        return 1
    fi
}

# #######################################
# create a gVisor container via runsc OCI lifecycle
# #######################################

function fc_vm_create() {
    local vmno=${1}
    local bundle=${FC_VM_SNAPSHOTDIR}/bundle-${vmno}
    local ctrname=$(printf 'gvt%06d' ${vmno})

    # clean up any stale state from a previous aborted run
    sudo runsc --root=${FC_GVISOR_ROOT} delete --force ${ctrname} > /dev/null 2>&1 || true
    sudo rm -rf ${bundle}

    # build an OCI bundle with an overlayfs rootfs over the alpine image layer
    sudo mkdir -p ${bundle}/rootfs ${bundle}/upper ${bundle}/work
    local lower=${FC_GVISOR_ALPINE_FS}
    sudo mount -t overlay overlay \
        -o lowerdir=${lower},upperdir=${bundle}/upper,workdir=${bundle}/work \
        ${bundle}/rootfs

    sudo tee ${bundle}/config.json > /dev/null << 'SPEC'
{
  "ociVersion": "1.0.0",
  "process": {
    "terminal": false,
    "user": {"uid": 0, "gid": 0},
    "args": ["/usr/bin/uptime"],
    "env": ["PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"],
    "cwd": "/"
  },
  "root": {"path": "rootfs", "readonly": false},
  "linux": {
    "namespaces": [
      {"type": "pid"},
      {"type": "ipc"},
      {"type": "uts"},
      {"type": "mount"}
    ]
  }
}
SPEC

    sudo runsc --root=${FC_GVISOR_ROOT} create \
        --bundle ${bundle} \
        --pid-file ${bundle}/init.pid \
        ${ctrname} > /dev/null 2>&1
    return 0
}

# #######################################
# #######################################

function fc_vm_resume() {
    local vmno=${1}
    :
}

# #######################################
# start + wait for the container workload
# #######################################

function fc_vm_wait() {
    local vmno=${1}
    local ctrname=$(printf 'gvt%06d' ${vmno})

    sudo runsc --root=${FC_GVISOR_ROOT} start ${ctrname} > /dev/null 2>&1
    sudo runsc --root=${FC_GVISOR_ROOT} wait ${ctrname} > /dev/null 2>&1 || true
}

# #######################################
# #######################################

function fc_vm_destroy() {
    local vmno=${1}
    local ctrname=$(printf 'gvt%06d' ${vmno})
    local bundle=${FC_VM_SNAPSHOTDIR}/bundle-${vmno}

    sudo runsc --root=${FC_GVISOR_ROOT} delete --force ${ctrname} > /dev/null 2>&1 || true
    sudo umount ${bundle}/rootfs 2>/dev/null || true
    sudo rm -rf ${bundle}
}

# #######################################
# reap all remaining gVisor containers
# #######################################

function fc_vm_destroyall() {
    local ctrlist
    ctrlist=$(sudo runsc --root=${FC_GVISOR_ROOT} list -q 2>/dev/null)
    for ctr in ${ctrlist}
    do
        sudo runsc --root=${FC_GVISOR_ROOT} delete --force ${ctr} > /dev/null 2>&1 || true
    done

    # unmount any remaining bundle rootfs mounts
    mount | grep "${FC_VM_SNAPSHOTDIR}/bundle-" | awk '{print $3}' | while read mnt; do
        sudo umount "${mnt}" 2>/dev/null || true
    done
    sudo rm -rf ${FC_VM_SNAPSHOTDIR}/bundle-* 2>/dev/null || true
    true
}
