#!/bin/bash
# Last lines of a deployment's pod output. usage: usbtail.sh [lines] [deployment] [grep-pattern]
n=${1:-20}
d=${2:-camgrab-usb}
if [ -n "$3" ]; then
  kubectl logs deploy/$d --tail=5000 | grep -E "$3" | tail -n "$n"
else
  kubectl logs deploy/$d --tail="$n"
fi
