#!/bin/bash
# usbpod.sh [restart] [lines]  - state and first log lines of the camgrab-usb pod
if [ "$1" = restart ]; then kubectl delete pod -l app=camgrab-usb; sleep 50; fi
kubectl get pods -o wide | grep usb
kubectl describe pod -l app=camgrab-usb | tail -5
kubectl logs deploy/camgrab-usb > /tmp/usbpod.log 2>&1
head -${2:-16} /tmp/usbpod.log
