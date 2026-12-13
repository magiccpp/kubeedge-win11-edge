#!/bin/bash
# Adds the current ovms/start.ps1 as one small layer on top of an existing OVMS image.
#   patch-image.sh <from-tag> <to-tag>
set -euo pipefail
cd ~/kubeedge/ovms
REG=localhost:5005; F="--insecure --allow-nondistributable-artifacts"
crane() { docker run --rm --network host -v "$PWD:/w" -w /w gcr.io/go-containerregistry/crane:latest "$@"; }
rm -rf patch && mkdir -p patch/ovms && cp start.ps1 patch/ovms/ && tar -C patch -cf patch.tar ovms
crane append $F -b $REG/ovms:$1 -f patch.tar -t $REG/ovms:$2 >/dev/null
crane config --insecure $REG/ovms:$2 | python3 -c 'import json,sys; c=json.load(sys.stdin); print(c["config"]["Entrypoint"], len(c["rootfs"]["diff_ids"]), "layers")'
