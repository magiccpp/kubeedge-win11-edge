#!/usr/bin/env bash
# Minikube (separate profile "kubeedge") + KubeEdge CloudCore v1.23.1 on nuc2.
# The old "minikube" profile is left untouched.
set -euo pipefail
KE_VER=v1.23.1
ADVERTISE=192.168.4.51
PROFILE=kubeedge
mkdir -p ~/kubeedge && cd ~/kubeedge

if ! minikube -p $PROFILE status >/dev/null 2>&1; then
  # Publish the CloudCore ports (hostNetwork pod inside the minikube node) on the LAN.
  minikube start -p $PROFILE --driver=docker --kubernetes-version=v1.32.0 \
    --cpus=4 --memory=8g \
    --ports=10000:10000 --ports=10001:10001/udp --ports=10002:10002 \
    --ports=10003:10003 --ports=10004:10004
fi
kubectl config use-context $PROFILE
kubectl get nodes -o wide

if [ ! -x ./keadm ]; then
  curl -fsSL -o keadm.tgz https://github.com/kubeedge/kubeedge/releases/download/$KE_VER/keadm-$KE_VER-linux-amd64.tar.gz
  tar xzf keadm.tgz --strip-components=2 keadm-$KE_VER-linux-amd64/keadm/keadm
fi
./keadm version

if ! kubectl -n kubeedge get deploy cloudcore >/dev/null 2>&1; then
  ./keadm init --advertise-address=$ADVERTISE --kubeedge-version=$KE_VER \
    --kube-config="$HOME/.kube/config" \
    --set cloudCore.modules.dynamicController.enable=true
fi
kubectl -n kubeedge rollout status deploy/cloudcore --timeout=300s
kubectl -n kubeedge get pods -o wide
echo "TOKEN: $(./keadm gettoken --kube-config="$HOME/.kube/config")"
