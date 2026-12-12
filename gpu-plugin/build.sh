#!/usr/bin/env bash
# Cross-compile the device plugin for Windows in a Go container on nuc2.
set -euo pipefail
cd ~/kubeedge/gpu-plugin
[ -f go.mod ] || cat > go.mod <<'M'
module win-accel-device-plugin

go 1.24
M
docker run --rm -v "$PWD:/src" -v ke-gomod:/go/pkg/mod -w /src -e GOOS=windows -e GOARCH=amd64 -e CGO_ENABLED=0 golang:1.25 \
  sh -c 'go get k8s.io/kubelet@v0.32.0 google.golang.org/grpc@v1.67.3 && go mod tidy && go vet ./... && go build -ldflags "-s -w" -o win-accel-device-plugin.exe .'
ls -la win-accel-device-plugin.exe
