#!/usr/bin/env bash
# Builds the two camera images on a Server Core base in the local registry (crane, no Windows builder):
#   camsim   - GigE Vision camera simulator (gvsim.py on Windows Python)
#   camgrab  - Aravis 0.8 (MSYS2 mingw64 build) + arv_infer.py, sends frames to OVMS
#   cam/build.sh servercore:26100.7462      (run fetch-deps.sh once first)
set -euo pipefail
REG=localhost:5005
BASE=${1:?base image tag in the local registry}
TAG=${TAG:-v1}
cd ~/kubeedge/cam
crane() { docker run --rm --network host -v "$PWD:/w" -w /w gcr.io/go-containerregistry/crane:latest "$@"; }
F="--insecure --allow-nondistributable-artifacts"

# Windows Python 3.12 (embeddable) + numpy, shared by both images
rm -rf layer && mkdir -p layer/py/Lib/site-packages
unzip -q dl/python-embed.zip -d layer/py
unzip -q dl/numpy-*.whl -d layer/py/Lib/site-packages
printf 'python312.zip\r\n.\r\nLib\\site-packages\r\nimport site\r\n' > layer/py/python312._pth
cp ../ovms/extra-dll/msvcp140*.dll ../ovms/extra-dll/vcruntime140*.dll ../ovms/extra-dll/concrt140.dll layer/py/

mkdir -p layer/gvsim layer/app layer/aravis/bin
cp sim/gvsim.py sim/genicam.xml layer/gvsim/
cp grab/arv_infer.py usb/usb_probe.py usb/winusb_open.py layer/app/
cp msys/mingw64/bin/*.dll usb/mingw64/bin/*.dll arv/mingw64/bin/*.dll arv/mingw64/bin/arv-tool-0.8.exe arv/mingw64/bin/arv-camera-test-0.8.exe layer/aravis/bin/
# libusb with the single-device-class change (libusb-container/build.sh), if it has been built:
# lets a container that only got the USB device class find a WinUSB camera (no device-shim needed).
# STOCK_LIBUSB=1 keeps the MSYS2 libusb.
[ -z "${STOCK_LIBUSB:-}" ] && [ -f ../libusb-container/out/libusb-1.0.dll ] && cp ../libusb-container/out/libusb-1.0.dll layer/aravis/bin/ && echo "using patched libusb"

tar -C layer -cf camsim-layer.tar py gvsim
tar -C layer -cf camgrab-layer.tar py aravis app
crane append $F -b $REG/$BASE -f camsim-layer.tar -t $REG/camsim:$TAG >/dev/null
crane mutate $F $REG/camsim:$TAG -t $REG/camsim:$TAG --entrypoint 'C:\py\python.exe,-u,C:\gvsim\gvsim.py' >/dev/null
echo "camsim:$TAG $(crane digest --insecure $REG/camsim:$TAG)"
crane append $F -b $REG/$BASE -f camgrab-layer.tar -t $REG/camgrab:$TAG >/dev/null
crane mutate $F $REG/camgrab:$TAG -t $REG/camgrab:$TAG --entrypoint 'C:\py\python.exe,-u,C:\app\arv_infer.py' >/dev/null
echo "camgrab:$TAG $(crane digest --insecure $REG/camgrab:$TAG)"
du -sh camsim-layer.tar camgrab-layer.tar
