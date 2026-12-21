#!/usr/bin/env bash
# Builds the DevID provisioning tool in a Go container on nuc2: devid.exe (node) and devid (CA host).
set -euo pipefail
cd ~/kubeedge/spire/devid
[ -f go.mod ] || cat > go.mod <<'M'
module devid

go 1.24
M
docker run --rm -v "$PWD:/src" -v ke-gomod:/go/pkg/mod -w /src -e CGO_ENABLED=0 -e GOTOOLCHAIN=auto golang:1.25 sh -c '
  go get github.com/google/go-tpm@v0.9.8 github.com/google/go-tpm-tools@v0.4.11 && go mod tidy && go vet ./... &&
  GOOS=windows GOARCH=amd64 go build -ldflags "-s -w" -o devid.exe . &&
  GOOS=linux GOARCH=amd64 go build -ldflags "-s -w" -o devid .'
ls -la devid devid.exe
