#!/usr/bin/env bash
# Adds 127.0.0.1 to the addresses in CloudCore's server certificate. EdgeCore verifies that certificate
# against the address it dials, and behind the tunnel that is 127.0.0.1. Existing addresses stay, the
# CA stays, so nodes that connect directly notice only the restart of CloudCore.
set -euo pipefail
F=~/kubeedge/spire/work; NS="-n kubeedge"
san() { echo | openssl s_client -connect 127.0.0.1:10000 2>/dev/null | openssl x509 -noout -ext subjectAltName 2>/dev/null | tail -1; }
echo "before: $(san)"
if san | grep -q 'IP Address:127.0.0.1'; then echo "nothing to do"; exit 0; fi
( umask 077; [ -f $F/cloudcoresecret.bak.yaml ] || kubectl $NS get secret cloudcoresecret -o yaml > $F/cloudcoresecret.bak.yaml
  kubectl $NS get cm cloudcore -o yaml > $F/cloudcore-cm.bak.yaml )
kubectl $NS get cm cloudcore -o yaml | grep -q '^ *- 127.0.0.1$' || kubectl $NS get cm cloudcore -o yaml \
  | sed -E 's/^( *)- 192\.168\.4\.51$/&\n\1- 127.0.0.1/' | kubectl $NS replace -f - 
# CloudCore signs a new server certificate at start when the secret is missing
kubectl $NS delete secret cloudcoresecret
kubectl $NS delete pod -l kubeedge=cloudcore --wait=true
kubectl $NS rollout status deploy/cloudcore --timeout=90s
for i in $(seq 20); do san | grep -q IP && break; sleep 1; done
echo "after:  $(san)"
