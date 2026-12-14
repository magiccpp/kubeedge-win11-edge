#!/usr/bin/env bash
# Cross-compile the shim wrapper for Windows in a Go container on nuc2 (stdlib only).
set -euo pipefail
cd ~/kubeedge/device-shim
[ -f go.mod ] || printf 'module containerd-shim-devices\n\ngo 1.24\n' > go.mod
docker run --rm -v "$PWD:/src" -w /src -e GOOS=windows -e GOARCH=amd64 -e CGO_ENABLED=0 golang:1.25 \
  sh -c 'go vet ./... && go build -ldflags "-s -w" -o containerd-shim-devices.exe .'
ls -la containerd-shim-devices.exe
