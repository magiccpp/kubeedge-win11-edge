#!/usr/bin/env bash
# The cloud end of the node tunnel, in containers on the CloudCore host:
#   spire-agent       SPIRE agent of this host, attested by this host's TPM (tpm-enroll-local.sh first)
#   ghostunnel-10000  mTLS listener on LAN port 11000 -> CloudCore 10000 (CloudHub websocket)
#   ghostunnel-10002  11002 -> 10002 (CloudHub https: CA, certificates for joining and rotating nodes)
#   ghostunnel-10004  11004 -> 10004 (stream tunnel: kubectl logs/exec)
# Ghostunnel gets its own certificate and the trusted CA from the agent (SPIFFE Workload API), keeps the
# key in memory only, and accepts clients whose certificate says spiffe://kubeedge.lab/kubeedge/node/*.
#   spire-gateway.sh [name of this host in SPIRE, default nuc2]      set up / update, then start
#   spire-gateway.sh -s                                               state and the last refusals
set -euo pipefail
S=~/kubeedge/spire; R=$S/run; GT=ghostunnel/ghostunnel:v1.12.0-distroless; GTUID=18300
PORTS="10000 10002 10004"; TD=spiffe://kubeedge.lab
cli() { docker exec spire-server /opt/spire/bin/spire-server "$@"; }
if [ "${1:-}" = -s ]; then
  docker ps -a --filter name=spire- --filter name=ghostunnel- --filter name=ke-port-guard --format '{{.Names}}\t{{.Status}}\t{{.Ports}}'
  for p in $PORTS; do echo "-- $p"; docker logs --since 30m ghostunnel-$p 2>&1 | grep -v "opening pipe\|closed pipe" | tail -${2:-3} | cut -c1-260; done
  exit 0
fi
N=${1:-nuc2}; A=$R/agent; mkdir -p $A/conf $A/sock
cp $S/enroll/$N/devid.crt.pem $S/enroll/$N/devid.priv.blob $S/enroll/$N/devid.pub.blob $S/ca/spire-root.crt $A/conf/
cat > $A/conf/agent.conf <<C
agent {
    data_dir = "/tmp/agent-data"
    log_level = "INFO"
    server_address = "192.168.4.51"
    server_port = "18081"
    trust_domain = "kubeedge.lab"
    trust_bundle_path = "/conf/spire-root.crt"
    socket_path = "/run/spire/sockets/agent.sock"
}
plugins {
    NodeAttestor "tpm_devid" {
        plugin_data {
            tpm_device_path = "/dev/tpmrm0"
            devid_cert_path = "/conf/devid.crt.pem"
            devid_priv_path = "/conf/devid.priv.blob"
            devid_pub_path = "/conf/devid.pub.blob"
        }
    }
    KeyManager "memory" { plugin_data {} }
    WorkloadAttestor "unix" { plugin_data {} }
}
C
docker rm -f spire-agent >/dev/null 2>&1 || true
# --pid host: the agent identifies the calling process (its uid) through /proc
docker run -d --name spire-agent --restart unless-stopped --pid host --device /dev/tpmrm0 \
  -v $A/conf:/conf:ro -v $A/sock:/run/spire/sockets ghcr.io/spiffe/spire-agent:1.17.0 -config /conf/agent.conf >/dev/null

id_of() { cli entry show -spiffeID "$1" | awk '/^Entry ID/ {print $4; exit}'; }
[ -n "$(id_of $TD/node/$N)" ] || cli entry create -node -spiffeID $TD/node/$N -selector tpm_devid:subject:cn:$N >/dev/null
[ -n "$(id_of $TD/ghostunnel/cloudcore)" ] || cli entry create -parentID $TD/node/$N -spiffeID $TD/ghostunnel/cloudcore \
  -x509SVIDTTL 3600 -selector unix:uid:$GTUID >/dev/null

for p in $PORTS; do
  docker rm -f ghostunnel-$p >/dev/null 2>&1 || true
  docker run -d --name ghostunnel-$p --restart unless-stopped --network kubeedge --user $GTUID:$GTUID --read-only --cap-drop ALL \
    -p $((p+1000)):$((p+1000)) -v $A/sock:/run/spire/sockets:ro $GT server \
    --use-workload-api-addr unix:///run/spire/sockets/agent.sock --use-workload-api-timeout 0 \
    --listen 0.0.0.0:$((p+1000)) --target kubeedge:$p --unsafe-target --skip-resolve \
    --allow-uri "$TD/kubeedge/node/*" >/dev/null
done
for i in $(seq 20); do ss -ltn | grep -q ':11004 ' && docker logs ghostunnel-10004 2>&1 | grep -q -i "listening" && break; sleep 1; done
bash "$0" -s 4
