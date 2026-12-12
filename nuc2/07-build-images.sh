#!/usr/bin/env bash
# Build edgeapp:v1, edgeapp:v2 and ovms on a given Server Core base in the local registry.
#   07-build-images.sh servercore:26100.2033        (base tag inside the local registry)
# No Windows builder needed: crane appends one layer and sets env/entrypoint.
set -euo pipefail
REG=localhost:5005
BASE=${1:?base image tag in the local registry, e.g. servercore:ltsc2025}
OVMS_TAG=${OVMS_TAG:-2026.5.1}
cd ~/kubeedge
crane() { docker run --rm --network host -v "$PWD:/w" -w /w gcr.io/go-containerregistry/crane:latest "$@"; }
F="--insecure --allow-nondistributable-artifacts"
echo "base $BASE os.version $(crane config --insecure $REG/$BASE | python3 -c 'import json,sys; print(json.load(sys.stdin).get("os.version"))')"

rm -rf layer && mkdir -p layer/app && cp app.ps1 layer/app/ && tar -C layer -cf app-layer.tar app
for v in v1 v2; do
  crane append $F -b $REG/$BASE -f app-layer.tar -t $REG/edgeapp:$v >/dev/null
  crane mutate $F $REG/edgeapp:$v -t $REG/edgeapp:$v --env APP_VERSION=$v \
    --entrypoint 'powershell,-NoLogo,-NoProfile,-ExecutionPolicy,Bypass,-File,C:\app\app.ps1' >/dev/null
  echo "edgeapp:$v $(crane digest --insecure $REG/edgeapp:$v)"
done

cd ovms
crane() { docker run --rm --network host -v "$PWD:/w" -w /w gcr.io/go-containerregistry/crane:latest "$@"; }
[ -d layer/ovms ] || (mkdir -p layer && cd layer && unzip -q ../ovms_windows.zip)
cp start.ps1 layer/ovms/start.ps1
mkdir -p layer/models/yolov5su/1
cp ~/edge-inspect/models/yolov5su_openvino_model/yolov5su.xml ~/edge-inspect/models/yolov5su_openvino_model/yolov5su.bin layer/models/yolov5su/1/
[ -d extra-dll ] && cp extra-dll/* layer/ovms/ || true
tar -C layer -cf ovms-layer.tar ovms models
crane append $F -b $REG/$BASE -f ovms-layer.tar -t $REG/ovms:$OVMS_TAG >/dev/null
crane mutate $F $REG/ovms:$OVMS_TAG -t $REG/ovms:$OVMS_TAG --env OVMS_TARGET_DEVICE=AUTO:GPU,CPU \
  --entrypoint 'powershell,-NoLogo,-NoProfile,-ExecutionPolicy,Bypass,-File,C:\ovms\start.ps1' >/dev/null
echo "ovms:$OVMS_TAG $(crane digest --insecure $REG/ovms:$OVMS_TAG)"
