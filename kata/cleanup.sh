#!/bin/bash

for ctr in $(sudo ctr tasks list 2>/dev/null | awk 'NR>1 && /^kat[0-9]/ {print $1}')
do
    echo "killing task ${ctr}"
    sudo ctr tasks kill -s SIGKILL ${ctr} > /dev/null 2>&1
    sudo ctr tasks delete -f ${ctr} > /dev/null 2>&1
done

for ctr in $(sudo ctr containers list 2>/dev/null | awk 'NR>1 && /^kat[0-9]/ {print $1}')
do
    echo "removing container ${ctr}"
    sudo ctr containers delete ${ctr} > /dev/null 2>&1
done
