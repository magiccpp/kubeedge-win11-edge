#!/usr/bin/env bash
# vmrun.sh <script.ps1> [args...]  - copy a PowerShell script into the VM and run it there
set -euo pipefail
ip=$(cat ~/kubeedge/win11vm/vm-ip)
f=$1; shift
o="-o BatchMode=yes -o ConnectTimeout=20 -o StrictHostKeyChecking=accept-new -o LogLevel=ERROR"
ssh $o edge@$ip 'New-Item -ItemType Directory -Force C:\ke\run | Out-Null' </dev/null
scp $o -q "$f" edge@$ip:C:/ke/run/
ssh $o edge@$ip "powershell -NoProfile -ExecutionPolicy Bypass -File C:\\ke\\run\\$(basename "$f") $*" </dev/null
