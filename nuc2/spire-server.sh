#!/usr/bin/env bash
# SPIRE server for TPM-based node identity, as a container next to CloudCore.
#   spire-server.sh            set up (idempotent) and (re)start
#   spire-server.sh cli ...    run a spire-server CLI command in the container
#   AGENT_TTL=10m spire-server.sh   (tests) shorter lifetime of the agents' own certificates
# Needs: spire/devid/build.sh run once; the node's manufacturer CA
# chain in spire/work/endorsement-ca.pem (naiwo/ek-chain.ps1); more machines: endorsement-ca-<name>.pem.
set -euo pipefail
S=~/kubeedge/spire; R=$S/run; IMG=ghcr.io/spiffe/spire-server:1.17.0
if [ "${1:-}" = cli ]; then shift; exec docker exec spire-server /opt/spire/bin/spire-server "$@"; fi
mkdir -p $R/conf/secret $R/data $S/ca $S/work; chmod 700 $R/conf/secret $S/ca

# 1. SPIRE root CA (20 years). The key never leaves this host. Its certificate is what every agent needs
#    to recognise the server: $S/ca/spire-root.crt
if [ ! -f $S/ca/spire-root.key ]; then
  ( umask 077; openssl ecparam -name prime256v1 -genkey -noout -out $S/ca/spire-root.key )
  openssl req -x509 -new -key $S/ca/spire-root.key -sha256 -days 7300 -subj "/O=kubeedge-lab/CN=SPIRE root" \
    -addext "basicConstraints=critical,CA:TRUE" -addext "keyUsage=critical,keyCertSign,cRLSign" -out $S/ca/spire-root.crt
fi
cp $S/ca/spire-root.crt $S/ca/spire-root.key $R/conf/secret/; chmod 600 $R/conf/secret/spire-root.key

# 2. DevID CA (signs the TPM-bound DevID certificates of the nodes)
[ -f $S/ca/devid-ca.key ] || $S/devid/devid ca-init -ca $S/ca
cp $S/ca/devid-ca.crt $R/conf/devid-ca.crt

# 3. Endorsement trust: Intel OnDie root and intermediates from Intel, plus the chain read from the
#    machines' TPMs (work/endorsement-ca*.pem), but only certificates that verify up to the Intel root.
I=$S/work/intel; E=$S/work/ek; ROOT=OnDie_CA_RootCA_Certificate.pem
mkdir -p $I; rm -rf $E; mkdir -p $E; cd $E
get() { local n; n=$(basename "$1" .cer); [ -s $I/$n.cer ] || curl -fsS --max-time 30 -o $I/$n.cer "$1"; openssl x509 -inform der -in $I/$n.cer -out $E/$n.pem; }
get https://tsci.intel.com/content/OnDieCA/certs/OnDie_CA_RootCA_Certificate.cer
get https://tsci.intel.com/content/OnDieCA/certs/ODCA_CA2_CSME_Intermediate.cer
cat $S/work/endorsement-ca*.pem | csplit -s -z -f dev- -b '%02d.pem' - '/BEGIN CERT/' '{*}'
for f in dev-*.pem; do   # issuing CAs named in the device chain
  u=$(openssl x509 -in $f -noout -ext authorityInfoAccess 2>/dev/null | grep -o 'http[^ ]*\.cer' | head -1 || true)
  if [ -n "$u" ]; then get "$u"; fi
done
CAND=$(ls *.pem | grep -v $ROOT)
cat $CAND > untrusted.txt
cp $ROOT $R/conf/endorsement-ca.pem
for f in $CAND; do
  if openssl verify -CAfile $ROOT -untrusted untrusted.txt $f >/dev/null 2>&1; then
    cat $f >> $R/conf/endorsement-ca.pem; echo "endorsement CA ok: $(openssl x509 -in $f -noout -subject)"
  else echo "endorsement CA REJECTED (does not chain to the Intel root): $(openssl x509 -in $f -noout -subject)"; fi
done

# 4. config
sed -e "s/agent_ttl = \"24h\"/agent_ttl = \"${AGENT_TTL:-24h}\"/" $S/server/server.conf > $R/conf/server.conf

# 5. container
docker rm -f spire-server >/dev/null 2>&1 || true
docker run -d --name spire-server --restart unless-stopped -p 18081:18081 \
  -v $R/conf:/conf:ro -v $R/data:/data $IMG -config /conf/server.conf >/dev/null
sleep 6
docker exec spire-server /opt/spire/bin/spire-server healthcheck
docker logs spire-server 2>&1 | grep -i -e error -e "level=warn" | tail -5 || true
