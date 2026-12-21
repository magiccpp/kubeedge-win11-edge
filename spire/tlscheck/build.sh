#!/usr/bin/env bash
# Builds tlscheck.exe (Windows) and tlscheck (Linux) in a Go container on nuc2.
set -euo pipefail
cd ~/kubeedge/spire/tlscheck
[ -f go.mod ] || printf 'module tlscheck\n\ngo 1.24\n' > go.mod
docker run --rm -v "$PWD:/src" -w /src -e CGO_ENABLED=0 golang:1.25 sh -c '
  go vet ./... && GOOS=windows GOARCH=amd64 go build -ldflags "-s -w" -o tlscheck.exe . && GOOS=linux go build -ldflags "-s -w" -o tlscheck .'
ls -la tlscheck tlscheck.exe
