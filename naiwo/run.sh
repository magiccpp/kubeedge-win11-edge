#!/bin/bash
# run.sh <script.ps1> [args...]  - copies a script to naiwo and runs it elevated over ssh
f=$1; shift
scp -q "$f" naiwo:C:/Users/ken/ke-run.ps1 </dev/null 2>/dev/null
ssh -o BatchMode=yes naiwo "powershell -NoProfile -ExecutionPolicy Bypass -File C:\\Users\\ken\\ke-run.ps1 $*" </dev/null 2>&1 | grep -a -v -e 'local forwarding' -e 'WARNING: connection' -e 'store now' -e 'openssh.com'
