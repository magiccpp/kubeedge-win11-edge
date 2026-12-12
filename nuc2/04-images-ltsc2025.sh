#!/usr/bin/env bash
# Images for the Windows 11 LTSC 2024 (build 26100) edge VM, process isolation:
#   servercore:ltsc2025 (build 26100, same as the host), edgeapp:v1/v2 on top of it,
#   pause:3.10 = upstream ltsc2022 variant (allowed on newer hosts).
set -euo pipefail
REG=localhost:5005
cd ~/kubeedge
crane() { docker run --rm --network host -v "$PWD:/w" -w /w gcr.io/go-containerregistry/crane:latest "$@"; }
digest_for() {
  crane manifest "$1" | python3 -c "
import json,sys
for e in json.load(sys.stdin)['manifests']:
    p=e['platform']
    if p['os']=='windows' and p.get('os.version','').startswith('$2'):
        print(p['os.version'], e['digest']); break"
}
set -- $(digest_for mcr.microsoft.com/windows/servercore:ltsc2025 10.0.26100); echo "servercore:ltsc2025 $1 $2"
crane copy --insecure --allow-nondistributable-artifacts mcr.microsoft.com/windows/servercore@$2 $REG/servercore:ltsc2025
set -- $(digest_for registry.k8s.io/pause:3.10 10.0.20348); echo "pause:3.10 $1 $2"
crane copy --insecure --allow-nondistributable-artifacts registry.k8s.io/pause@$2 $REG/pause:3.10

rm -rf layer && mkdir -p layer/app && cp app.ps1 layer/app/ && tar -C layer -cf app-layer.tar app
for v in v1 v2; do
  crane append --insecure --allow-nondistributable-artifacts -b $REG/servercore:ltsc2025 -f app-layer.tar -t $REG/edgeapp:$v
  crane mutate --insecure --allow-nondistributable-artifacts $REG/edgeapp:$v -t $REG/edgeapp:$v \
    --env APP_VERSION=$v \
    --entrypoint 'powershell,-NoLogo,-NoProfile,-ExecutionPolicy,Bypass,-File,C:\app\app.ps1'
done
for i in servercore:ltsc2025 pause:3.10 edgeapp:v1 edgeapp:v2; do
  echo "== $i $(crane digest --insecure $REG/$i)"; crane manifest --insecure $REG/$i | python3 -c "
import json,sys
m=json.load(sys.stdin)
print(' ', m['mediaType'].split('.')[-1], 'layers MB:', [round(l['size']/1e6,1) for l in m['layers']])"
done
