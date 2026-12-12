#!/bin/bash
# Edge autonomy test: cut the VM off from the cloud (firewall), then crash a container,
# restart EdgeCore and reboot the node while offline; finally reconnect.
cd ~/kubeedge
IP=$(cat win11vm/vm-ip)
r() { bash vmrun.sh ps/$1 2>&1 | grep -v -e 5901 -e "local forwarding" | grep -v '^$'; }
k() { echo "cloud view $(date +%T):"; kubectl get nodes --no-headers | awk '{print "  "$1, $2}'; kubectl get pods --no-headers | awk '{print "  "$1, $2, $3, $4}'; }
step() { echo; echo "===== $(date +%T) $*"; }
step "0 baseline"; k; r off-state.ps1
step "1 disconnect cloud"; r off-block.ps1; sleep 150; k; r off-state.ps1
step "2 kill ovms.exe while offline (EdgeCore must restart it from the local image)"; r off-kill.ps1; sleep 240; r off-state.ps1
step "3 restart EdgeCore while offline"; r off-edgecore.ps1; sleep 60; r off-state.ps1
step "4 reboot the node while offline"
ssh -o ConnectTimeout=8 edge@$IP 'shutdown /r /t 3' </dev/null; sleep 60
for i in $(seq 1 40); do ssh -o ConnectTimeout=6 -o BatchMode=yes edge@$IP 'echo up' </dev/null >/dev/null 2>&1 && break; sleep 15; done
echo "ssh back at $(date +%T)"; sleep 120; r off-state.ps1; sleep 240; r off-state.ps1; k
step "5 reconnect"; r off-unblock.ps1; sleep 90; k; r off-state.ps1
