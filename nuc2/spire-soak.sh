#!/usr/bin/env bash
# Renewal soak: samples the node once a minute (Ready, stream tunnel) into spire/work/soak.txt.
#   spire-soak.sh [minutes] [node]      summary: spire-soak.sh -s
F=~/kubeedge/spire/work/soak.txt
if [ "${1:-}" = -s ]; then
  echo "samples $(wc -l < $F), first $(head -1 $F | cut -d' ' -f1), last $(tail -1 $F | cut -d' ' -f1)"
  echo "Ready=True $(grep -c 'Ready=True' $F), tunnel=ok $(grep -c 'tunnel=ok' $F)"
  echo "not ok:"; grep -v 'Ready=True  tunnel=ok' $F | cut -c1-120 || true; exit 0
fi
M=${1:-40}; N=${2:-naiwo-edge}; : > $F
for i in $(seq 1 $M); do bash ~/kubeedge/spire-check.sh $N >> $F; sleep 55; done
