#!/usr/bin/env bash
# Builds libusb-1.0.dll (v1.0.30 + apply.py) for Windows x64 in a Debian container on nuc2.
# Result: ~/kubeedge/libusb-container/out/libusb-1.0.dll and container-single-class.patch
set -euo pipefail
cd ~/kubeedge/libusb-container
[ -d libusb ] || git clone -q --depth 1 -b v1.0.30 https://github.com/libusb/libusb.git
git -C libusb checkout -q -- . && python3 apply.py libusb
git -C libusb diff > container-single-class.patch
mkdir -p out
docker run --rm -v "$PWD:/w" -w /w/libusb debian:13 bash -c '
  set -e
  apt-get update -qq >/dev/null && apt-get install -y -qq --no-install-recommends gcc-mingw-w64-x86-64 autoconf automake libtool make >/dev/null
  rm -rf /tmp/b && cp -r /w/libusb /tmp/b && cd /tmp/b
  ./bootstrap.sh >/dev/null 2>&1
  ./configure --host=x86_64-w64-mingw32 --disable-static --enable-shared LDFLAGS="-static-libgcc" >/dev/null
  make -j8 2>&1 | grep -E "warning|error" || true
  cp libusb/.libs/libusb-1.0.dll /w/out/
  x86_64-w64-mingw32-objdump -p /w/out/libusb-1.0.dll | grep "DLL Name"
'
ls -la out/libusb-1.0.dll; wc -l container-single-class.patch
