#!/usr/bin/env bash
# Takes the lab VM win11-edge out of use; naiwo-edge does the work. Nothing is deleted.
# To use the VM again: virsh start, kubectl uncordon, scale the deployments, and "virbr0" in ke-port-guard.sh.
set -euo pipefail
V="virsh -c qemu:///system"; N=win11-edge; T=naiwo-edge
kubectl patch deploy edgeapp -p "{\"spec\":{\"template\":{\"spec\":{\"nodeSelector\":{\"kubernetes.io/hostname\":\"$T\"}}}}}"
kubectl rollout status deploy/edgeapp --timeout=100s          # the old pod stays until the new one is ready
kubectl cordon $N
kubectl scale deploy camgrab camsim ovms ovms-accel --replicas=0   # naiwo-edge has camgrab-naiwo, camsim-naiwo, ovms-gpu
for i in $(seq 20); do [ -z "$(kubectl get pods -o name --field-selector spec.nodeName=$N)" ] && break; sleep 3; done
left=$(kubectl get pods -o name --field-selector spec.nodeName=$N)
[ -z "$left" ] || { echo "still on $N, VM not shut down: $left"; exit 1; }
$V shutdown $N
for i in $(seq 25); do [ "$($V domstate $N | head -1)" = "shut off" ] && break; sleep 3; done
echo "$N: $($V domstate $N | head -1)"
