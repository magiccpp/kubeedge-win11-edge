#!/usr/bin/env bash
# Samples the node state every ~20 s until a given time, into spire/work/watch.txt (recovery timing).
#   spire-watch.sh <HH:MM:SS> [node]         show: cat ~/kubeedge/spire/work/watch.txt
END=$(date -d "${1:?end time}" +%s); N=${2:-naiwo-edge}; F=~/kubeedge/spire/work/watch.txt; : > $F
while [ $(date +%s) -lt $END ]; do bash ~/kubeedge/spire-check.sh $N >> $F; sleep 15; done
