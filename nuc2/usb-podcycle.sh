#!/bin/bash
# Deletes the camgrab-usb pod N times and reports how long each new pod needs to find the camera.
n=${1:-3}
for i in $(seq 1 "$n"); do
  t0=$(date +%s)
  kubectl delete pod -l app=camgrab-usb --wait=true >/dev/null
  ok=""
  for _ in $(seq 1 60); do
    line=$(kubectl logs deploy/camgrab-usb --tail=200 2>/dev/null | grep -m1 'camera: ')
    [ -n "$line" ] && { ok=1; break; }
    sleep 2
  done
  echo "cycle $i: $(( $(date +%s) - t0 )) s -> ${line:-NO CAMERA LINE}"
  [ -n "$ok" ] || kubectl logs deploy/camgrab-usb --tail=15
  sleep 20
  kubectl logs deploy/camgrab-usb --tail=400 | grep -c 'camera error' | sed 's/^/  camera errors so far: /'
done
kubectl get pods | grep usb
