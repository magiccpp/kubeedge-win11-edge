#!/usr/bin/env bash
# Builds the CredentialComposer plugin (static Linux binary for the spire-server container) on nuc2.
set -euo pipefail
cd ~/kubeedge/spire/kubeedge-subject
[ -f go.mod ] || cat > go.mod <<'M'
module kubeedge-subject

go 1.24
M
docker run --rm -v "$PWD:/src" -v ke-gomod:/go/pkg/mod -w /src -e CGO_ENABLED=0 -e GOTOOLCHAIN=auto golang:1.25 sh -c '
  go get github.com/spiffe/spire-plugin-sdk@v1.16.1 && go mod tidy && go vet ./... &&
  GOOS=linux GOARCH=amd64 go build -ldflags "-s -w" -o kubeedge-subject .'
ls -la kubeedge-subject; sha256sum kubeedge-subject
