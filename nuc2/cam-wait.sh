#!/bin/bash
# Waits until camgrab-usb has opened the camera in a container started after <epoch>, or reports what
# it says instead. usage: cam-wait.sh <epoch> [limit-seconds=120]
since=$1; limit=${2:-120}; t0=$(date +%s)
while [ $(( $(date +%s) - t0 )) -lt "$limit" ]; do
  st=$(kubectl get pods -l app=camgrab-usb --no-headers 2>/dev/null | awk '{print $1" "$3" restarts="$4}' | tr '\n' ';')
  sec=$(( $(date +%s) - since + 1 ))
  hit=$(kubectl logs deploy/camgrab-usb --since=${sec}s 2>/dev/null | grep -m1 'camera: ')
  if [ -n "$hit" ]; then echo "camera opened $(( $(date +%s) - since )) s after the event: $hit | $st"; exit 0; fi
  sleep 3
done
echo "NOT opened within ${limit}s | $st"
kubectl logs deploy/camgrab-usb --tail=4 2>&1 | cut -c1-170
exit 1
