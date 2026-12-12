#!/bin/bash
# Autonomy re-test: block the cloud, reboot the node offline, and watch the whole
# camera -> Aravis -> OVMS chain come back and keep running with no control plane.
cd ~/kubeedge
IP=$(cat win11vm/vm-ip)
r() { bash vmrun.sh ps/$1 "${@:2}" 2>&1 | grep -v -e 5901 -e "local forwarding" | grep -v '^$'; }
step() { echo; echo "===== $(date +%T) $*"; }
step "baseline"; r off-state.ps1
step "disconnect"; r off-block.ps1; sleep 60
step "reboot offline"; ssh -o ConnectTimeout=8 edge@$IP 'shutdown /r /t 3' </dev/null; sleep 60
for i in $(seq 1 40); do ssh -o ConnectTimeout=6 -o BatchMode=yes edge@$IP 'echo up' </dev/null >/dev/null 2>&1 && break; sleep 15; done
echo "ssh back at $(date +%T)"
for m in 4 8 12 16; do sleep 240; step "offline, ~$m min after boot"; r off-state.ps1; done
step "cloud view while still offline"; kubectl get nodes --no-headers | awk '{print "  "$1, $2}'
step "camsim errors"; r camlog3.ps1
step "reconnect"; r off-unblock.ps1; sleep 90; kubectl get nodes --no-headers | awk '{print "  "$1, $2}'; kubectl get pods --no-headers | awk '{print "  "$1, $2, $3, $4}'; r off-state.ps1
