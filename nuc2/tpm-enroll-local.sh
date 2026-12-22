#!/usr/bin/env bash
# Enrols THIS host's TPM (Linux) with a DevID certificate, so that its SPIRE agent attests with
# tpm_devid like the edge nodes. The same steps as for a Windows node, all on one machine.
#   tpm-enroll-local.sh [name]      default name: nuc2
# Everything touching the TPM runs in a container with /dev/tpmrm0; nothing is installed on the host.
set -euo pipefail
N=${1:-nuc2}; S=~/kubeedge/spire; D=$S/enroll/$N
mkdir -p $D; chmod 700 $D
T() { docker run --rm --user $(id -u):$(id -g) --group-add $(stat -c %g /dev/tpmrm0) --device /dev/tpmrm0 -v $S/devid/devid:/devid:ro -v $D:/d --entrypoint /devid golang:1.25 "$@"; }
T ek-chain -out /d/ek-chain.pem
cp $D/ek-chain.pem $S/work/endorsement-ca-$N.pem
H=$(T probe | awk -F': ' '/inventory value/ {print $2}')
grep -q "^$H " $S/inventory.txt || echo "$H $N" >> $S/inventory.txt
T request -dir /d
bash ~/kubeedge/spire-server.sh                     # rebuilds the endorsement bundle with the new chain
$S/devid/devid challenge -dir $D -inventory $S/inventory.txt -endorsement-ca $S/run/conf/endorsement-ca.pem
T activate -dir /d
$S/devid/devid issue -dir $D -ca $S/ca
chmod 600 $D/*
openssl x509 -in $D/devid.crt.pem -noout -subject -enddate
