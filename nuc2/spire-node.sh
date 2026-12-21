#!/usr/bin/env bash
# Registers a KubeEdge edge node in SPIRE: the machine whose DevID certificate has CN=<node> (the name
# the DevID CA took from the inventory) may obtain the node certificate CN=system:node:<node>.
#   spire-node.sh <node> [ttl-seconds]    create, or change the certificate lifetime (default 86400)
#   spire-node.sh -l                      list agents and entries
#   spire-node.sh -d <node>               remove the node: entries deleted, its agents evicted and banned
set -euo pipefail
cli() { docker exec spire-server /opt/spire/bin/spire-server "$@"; }
TD=spiffe://kubeedge.lab
id_of() { cli entry show -spiffeID "$1" | awk '/^Entry ID/ {print $4; exit}'; }
if [ "${1:-}" = -l ]; then cli agent list; cli entry show; exit 0; fi
if [ "${1:-}" = -d ]; then
  N=${2:?node name}
  for s in $TD/kubeedge/node/$N $TD/node/$N; do e=$(id_of $s); [ -n "$e" ] && cli entry delete -entryID $e; done
  for a in $(cli agent list -selector tpm_devid:subject:cn:$N | awk '/^SPIFFE ID/ {print $4}'); do cli agent ban -spiffeID $a; done
  exit 0
fi
N=${1:?node name}; TTL=${2:-86400}
# node alias: any agent attested with that DevID subject
[ -n "$(id_of $TD/node/$N)" ] || cli entry create -node -spiffeID $TD/node/$N -selector tpm_devid:subject:cn:$N >/dev/null
# the certificate helper on that node (runs as SYSTEM from the protected install directory)
SEL=(-selector 'windows:user_name:NT AUTHORITY\SYSTEM' -selector 'windows:path:C:\Program Files\spire\bin\spiffe-helper.exe')
E=$(id_of $TD/kubeedge/node/$N)
if [ -z "$E" ]; then
  cli entry create -parentID $TD/node/$N -spiffeID $TD/kubeedge/node/$N -x509SVIDTTL $TTL "${SEL[@]}" >/dev/null
else
  cli entry update -entryID $E -parentID $TD/node/$N -spiffeID $TD/kubeedge/node/$N -x509SVIDTTL $TTL "${SEL[@]}" >/dev/null
fi
cli entry show -spiffeID $TD/kubeedge/node/$N
