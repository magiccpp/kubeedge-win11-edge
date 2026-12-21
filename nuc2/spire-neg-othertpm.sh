#!/usr/bin/env bash
# Negative test: a SPIRE agent on THIS host (its own TPM) tries to attest with DevID files copied from
# an edge node. Expected: refused, because the DevID key blob only loads in the TPM that created it.
#   spire-neg-othertpm.sh <dir with devid.crt.pem devid.priv.blob devid.pub.blob>
set -uo pipefail
D=$(realpath ${1:?dir}); S=~/kubeedge/spire
cat > $D/agent.conf <<C
agent {
    data_dir = "/tmp/agent-data"
    log_level = "INFO"
    server_address = "192.168.4.51"
    server_port = "18081"
    trust_domain = "kubeedge.lab"
    trust_bundle_path = "/neg/kubeedge-ca.crt"
}
plugins {
    NodeAttestor "tpm_devid" {
        plugin_data {
            tpm_device_path = "/dev/tpmrm0"
            devid_cert_path = "/neg/devid.crt.pem"
            devid_priv_path = "/neg/devid.priv.blob"
            devid_pub_path = "/neg/devid.pub.blob"
        }
    }
    KeyManager "memory" { plugin_data {} }
    WorkloadAttestor "unix" { plugin_data {} }
}
C
cp $S/run/conf/secret/kubeedge-ca.crt $D/kubeedge-ca.crt
echo "this host's TPM: $(cat /sys/class/tpm/tpm0/tpm_version_major 2>/dev/null) $(cat /sys/class/tpm/tpm0/device/description 2>/dev/null)"
timeout 60 docker run --rm --name spire-neg --device /dev/tpmrm0 -v $D:/neg:ro ghcr.io/spiffe/spire-agent:1.17.0 -config /neg/agent.conf 2>&1 | grep -v "level=info" | cut -c1-400 | tail -6
echo "exit: ${PIPESTATUS[0]}"
echo "agents known to the server:"; docker exec spire-server /opt/spire/bin/spire-server agent list | grep -e "SPIFFE ID" -e Found
