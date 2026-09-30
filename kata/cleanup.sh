#!/bin/bash

for pod in $(sudo nerdctl ps -a | awk '{ print $1 }')
do
    echo ${pod}
    sudo nerdctl kill ${pod} > /dev/null 2>&1
    sudo nerdctl rm ${pod} > /dev/null 2>&1
done 
