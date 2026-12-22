#!/usr/bin/env bash
# Negative tests of the gateway: who is let through 192.168.4.51:11000? Certificates are minted by the
# SPIRE server for the test, live 2 minutes and are deleted at the end.
S=~/kubeedge/spire; T=$S/work/neg; CA=$S/ca/spire-root.crt; GW=${1:-192.168.4.51:11000}
chk() { echo "## $1"; shift; $S/tlscheck/tlscheck -addr $GW -ca $CA "$@" 2>&1 | cut -c1-230; }
mint() { rm -rf $T/$1; mkdir -p $T/$1
  docker exec spire-server /opt/spire/bin/spire-server x509 mint -spiffeID $2 -ttl 2m > $T/$1/all.pem 2>/dev/null
  awk '/^X509-SVID/{f="svid.pem"} /^Private key/{f="key.pem"} /^Root CAs/{f="ca.pem"} f&&!/:$/{print > d"/"f}' d=$T/$1 $T/$1/all.pem; }
umask 077; mkdir -p $T
mint other spiffe://kubeedge.lab/something/else; mint node spiffe://kubeedge.lab/kubeedge/node/test-control
echo "## 1 no client certificate"; (sleep 2) | timeout 6 openssl s_client -connect $GW -CAfile $CA 2>&1 | grep -E -i "alert|verify return code|error" | sort -u | head -3
chk "2 self-signed, right node name" -selfsigned system:node:naiwo-edge
chk "3 from the same SPIRE CA, other SPIFFE ID" -cert $T/other/svid.pem -key $T/other/key.pem
chk "4 positive control: SPIFFE ID of a node" -cert $T/node/svid.pem -key $T/node/key.pem
rm -rf $T
echo "## 5 client side: gateway with another identity than expected"
docker run -d --rm --name gt-neg --network kubeedge --user 18300:18300 -v $S/run/agent/sock:/run/spire/sockets:ro ghostunnel/ghostunnel:v1.12.0-distroless client \
  --use-workload-api-addr unix:///run/spire/sockets/agent.sock --listen 0.0.0.0:9000 --unsafe-listen --target ghostunnel-10002:11002 --verify-uri spiffe://kubeedge.lab/ghostunnel/other >/dev/null
sleep 4; IP=$(docker inspect -f '{{range .NetworkSettings.Networks}}{{.IPAddress}}{{end}}' gt-neg)
curl -sk -m 5 -o /dev/null -w "curl: %{http_code}\n" https://$IP:9000/ca.crt; docker logs gt-neg 2>&1 | grep -i -E "error|unauth|principal" | tail -2 | cut -c1-250; docker rm -f gt-neg >/dev/null
echo "## gateway's own view"; docker logs --since 40s ghostunnel-10000 2>&1 | grep -i -E "error|unauth" | tail -5 | cut -c1-260
