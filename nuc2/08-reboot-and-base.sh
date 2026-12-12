#!/bin/bash
# Reboots the VM to finish the cumulative update, waits for it to come back,
# and copies a Server Core base that matches the patched client build.
cd ~/kubeedge
IP=$(cat win11vm/vm-ip)
V="ssh -o ConnectTimeout=8 -o BatchMode=yes edge@$IP"
$V 'shutdown /r /t 5 /c "LCU"' </dev/null
sleep 90
for i in $(seq 1 120); do
  b=$($V 'powershell -NoProfile -Command "$c=Get-ItemProperty \"HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\"; \"$($c.CurrentBuild).$($c.UBR)\""' </dev/null 2>/dev/null | tr -d '\r')
  [ -n "$b" ] && { echo "$(date +%T) VM up, build $b"; break; }
  sleep 30
done
crane() { docker run --rm --network host gcr.io/go-containerregistry/crane:latest "$@"; }
T=10.0.26100.7462
set -- $(crane manifest mcr.microsoft.com/windows/servercore:$T | python3 -c '
import json,sys
m=json.load(sys.stdin)
if "manifests" in m:
    e=m["manifests"][0]; print(e["digest"], e["platform"].get("os.version"))
else: print("single","-")')
echo "$T: $1 $2"
[ "$1" = single ] && src=mcr.microsoft.com/windows/servercore:$T || src=mcr.microsoft.com/windows/servercore@$1
timeout 3600 docker run --rm --network host gcr.io/go-containerregistry/crane:latest copy --insecure --allow-nondistributable-artifacts $src localhost:5005/servercore:26100.7462 2>&1 | tail -2
echo "copy exit ${PIPESTATUS[0]}"
curl -s localhost:5005/v2/servercore/tags/list; echo
kubectl get nodes --no-headers | cut -c1-70
