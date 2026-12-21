#!/usr/bin/env bash
# One-line state of an edge node as the cloud sees it: Ready?, and whether the stream tunnel works
# (fetching pod output goes through it).   spire-check.sh [node] [pod-name-prefix]
N=${1:-naiwo-edge}; P=${2:-camsim-naiwo}
ready=$(kubectl get node $N -o jsonpath='{.status.conditions[?(@.type=="Ready")].status}')
pod=$(kubectl get pods -o name --field-selector spec.nodeName=$N | grep "$P" | head -1)
if out=$(timeout 20 kubectl logs --tail=1 $pod 2>&1) && [ -n "$out" ]; then tunnel=ok; else tunnel="FAILED ($(echo "$out" | tail -1 | cut -c1-90))"; fi
echo "$(date +%T) node $N Ready=$ready  tunnel=$tunnel"
