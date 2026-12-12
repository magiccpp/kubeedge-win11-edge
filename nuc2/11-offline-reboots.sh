#!/bin/bash
# N consecutive node reboots with the cloud blocked: all pods must come back each time.
cd ~/kubeedge; IP=$(cat win11vm/vm-ip); N=${1:-3}
r() { bash vmrun.sh ps/$1 2>&1 | grep -v -e 5901 -e "local forwarding" | grep -v '^$'; }
r off-block.ps1
for n in $(seq 1 $N); do
  echo "=== offline reboot $n at $(date +%T)"
  ssh -o ConnectTimeout=8 edge@$IP 'shutdown /r /t 3' </dev/null; sleep 60
  for i in $(seq 1 40); do ssh -o ConnectTimeout=6 -o BatchMode=yes edge@$IP 'echo up' </dev/null >/dev/null 2>&1 && break; sleep 15; done
  for i in $(seq 1 12); do sleep 30; o=$(r off-quick.ps1 | tail -1); echo "$o" | grep -q "running=4" && break; done
  echo "$o"
  sleep 150; r off-state.ps1 | tail -2
done
r off-unblock.ps1; sleep 90
kubectl get nodes --no-headers | awk '{print "  "$1, $2}'; kubectl get pods --no-headers | awk '{print "  "$1, $2, $3, $4}'
