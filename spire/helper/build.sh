#!/usr/bin/env bash
# Builds spiffe-helper for Windows (the project publishes Linux binaries only) in a Go container on nuc2.
set -euo pipefail
V=${1:-v0.12.4}
mkdir -p ~/kubeedge/spire/helper && cd ~/kubeedge/spire/helper
[ -d src ] || git clone -q --depth 1 -b "$V" https://github.com/spiffe/spiffe-helper.git src
docker run --rm -v "$PWD/src:/src" -v ke-gomod:/go/pkg/mod -w /src -e CGO_ENABLED=0 -e GOTOOLCHAIN=auto golang:1.25 sh -c '
  GOOS=windows GOARCH=amd64 go build -buildvcs=false -ldflags "-s -w" -o /src/spiffe-helper.exe ./cmd/spiffe-helper'
mv src/spiffe-helper.exe . && ls -la spiffe-helper.exe
grep -n -i -e "npipe\|windows\|named pipe" src/README.md | head -8
