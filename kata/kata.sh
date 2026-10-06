# #######################################
# Kata Containers VM layer — drop-in replacement for microvm/microvm.sh.
# Same function names (fc_vm_*) and calling convention.
#
# Uses ctr (containerd CLI) directly, bypassing nerdctl.
# Pair with nostore/nostore.sh (no-op storage layer).
# #######################################

function fc_vm_setup() {
    local snapshotdir=${1}
    FC_VM_SNAPSHOTDIR=${snapshotdir}/kata
}

# #######################################
# create a Kata container via ctr
# #######################################

function fc_vm_create() {
    local vmno=${1}
    local ctrname=$(printf 'kat%06d' ${vmno})

    sudo ctr tasks delete -f ${ctrname} > /dev/null 2>&1 || true
    sudo ctr containers delete ${ctrname} > /dev/null 2>&1 || true

    sudo ctr containers create \
         --runtime io.containerd.kata.v2 \
         docker.io/library/alpine:latest \
         ${ctrname} \
         /usr/bin/uptime > /dev/null 2>&1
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
    local ctrname=$(printf 'kat%06d' ${vmno})

    sudo ctr tasks start --null-io ${ctrname} > /dev/null 2>&1 || true
}

# #######################################
# #######################################

function fc_vm_destroy() {
    local vmno=${1}
    local ctrname=$(printf 'kat%06d' ${vmno})

    sudo ctr tasks delete -f ${ctrname} > /dev/null 2>&1 || true
    sudo ctr containers delete ${ctrname} > /dev/null 2>&1 || true
}

# #######################################
# reap all remaining Kata containers
# #######################################

function fc_vm_destroyall() {
    local ctrlist
    ctrlist=$(sudo ctr tasks list 2>/dev/null | awk 'NR>1 && /^kat[0-9]/ {print $1}')
    for ctr in ${ctrlist}
    do
        sudo ctr tasks kill -s SIGKILL ${ctr} > /dev/null 2>&1 || true
        sudo ctr tasks delete -f ${ctr} > /dev/null 2>&1 || true
    done

    ctrlist=$(sudo ctr containers list 2>/dev/null | awk 'NR>1 && /^kat[0-9]/ {print $1}')
    for ctr in ${ctrlist}
    do
        sudo ctr containers delete ${ctr} > /dev/null 2>&1 || true
    done
    true
}
