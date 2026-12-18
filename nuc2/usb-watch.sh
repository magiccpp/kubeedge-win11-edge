#!/bin/bash
# Watches camgrab-usb through an unplug/replug: prints every state change with a timestamp and ends
# when the camera streams again after an interruption, or after the timeout.
# usage: usb-watch.sh [timeout-seconds=1800]
limit=${1:-1800}
t0=$(date +%s); last=""; interrupted=""
while [ $(( $(date +%s) - t0 )) -lt "$limit" ]; do
  pod=$(kubectl get pods -l app=camgrab-usb --no-headers 2>/dev/null | awk '{print $1" "$2" "$3" restarts="$4}')
  cap=$(kubectl get node naiwo-edge -o jsonpath='{.status.allocatable.usb3vision\.org/camera}' 2>/dev/null)
  line=$(kubectl logs deploy/camgrab-usb --tail=3 2>/dev/null | grep -E 'camera|fps' | tail -1 | cut -c1-150)
  kind=$(echo "$line" | grep -oE 'camera error|camera:|fps frames' | head -1)
  frames=$(echo "$line" | grep -oE 'cam [0-9.]+ fps' )
  state="$pod | node camera slots=$cap | $kind $frames"
  if [ "$state" != "$last" ]; then echo "$(date +%T) $state"; [ "$kind" = "camera error" ] && echo "         $line"; last="$state"; fi
  case "$state" in *"camera error"*|*Pending*|*CrashLoop*|*Error*|*"slots=0"*) interrupted=1;; esac
  # recovered = after the last "camera error" there is a "camera:" line followed by a report with frames
  if [ -n "$interrupted" ]; then
    rec=$(kubectl logs deploy/camgrab-usb --tail=60 2>/dev/null | awk '/camera error/{ok=0;l=""} /camera: /{ok=1} ok&&/fps frames/&&!/cam 0.0 fps/{l=$0} END{print l}')
    if [ -n "$rec" ] && [ "$cap" = "1" ]; then echo "$(date +%T) RECOVERED: $(echo "$rec" | cut -c1-110)"; kubectl logs deploy/camgrab-usb --tail=60 | grep 'camera: ' | tail -1; exit 0; fi
  fi
  sleep 4
done
echo "$(date +%T) timeout after ${limit}s; interrupted=${interrupted:-no}"
kubectl logs deploy/camgrab-usb --tail=8
