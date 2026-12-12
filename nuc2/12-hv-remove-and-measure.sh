#!/bin/bash
# Remove Hyper-V in the VM, verify offline boots (twice), then measure totals for 15 minutes.
cd ~/kubeedge; IP=$(cat win11vm/vm-ip)
r() { bash vmrun.sh ps/$1 2>&1 | grep -v -e 5901 -e "local forwarding" | grep -v '^$'; }
waitup() { sleep 60; for i in $(seq 1 60); do ssh -o ConnectTimeout=6 -o BatchMode=yes edge@$IP 'echo up' </dev/null >/dev/null 2>&1 && break; sleep 15; done; echo "ssh back $(date +%T)"; }
waitpods() { for i in $(seq 1 14); do sleep 30; o=$(r off-quick.ps1 | tail -1); echo "$o" | grep -q "running=4" && break; done; echo "$o"; }
echo "=== remove Hyper-V $(date +%T)"; r hv-remove.ps1
r off-block.ps1
for n in 1 2; do
  echo "=== offline reboot $n $(date +%T)"; ssh -o ConnectTimeout=8 edge@$IP 'shutdown /r /t 3' </dev/null; waitup; waitpods
  r hns.ps1 | sed -n '/HNS networks/,/hns service/p' | grep -v -e '^$' -e '^---' -e '^Name' -e '^----'
done
ssh edge@$IP 'powershell -NoProfile -Command "Get-WindowsOptionalFeature -Online | Where-Object { $_.FeatureName -match \"Hyper-V-All|^Containers$\" } | ForEach-Object { $_.FeatureName + \"=\" + $_.State }"' </dev/null
r off-unblock.ps1; sleep 60; kubectl get nodes --no-headers | awk '{print "  "$1, $2}'; kubectl get pods --no-headers | awk '{print "  "$1, $2, $3, $4}'
echo "=== measuring 17 min from $(date +%T)"; r mon-task.ps1 | tail -1; sleep 960
r total-report.ps1
