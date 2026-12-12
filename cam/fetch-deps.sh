#!/bin/bash
# Fetches Windows binaries for the camera pods (no Windows builder needed):
#  - Python 3.12 embeddable + numpy wheel (win_amd64)
#  - Aravis 0.8 + runtime deps from the MSYS2 mingw64 repo (resolved with pacman in a container)
set -e
cd ~/kubeedge/cam; mkdir -p dl msys py
[ -f dl/python-embed.zip ] || curl -fsSL -o dl/python-embed.zip https://www.python.org/ftp/python/3.12.10/python-3.12.10-embed-amd64.zip
docker run --rm -v $PWD/dl:/dl python:3.12-slim pip download -q --only-binary=:all: --platform win_amd64 --python-version 3.12 --implementation cp -d /dl numpy==2.3.3
cat > dl/pacman.conf <<'P'
[options]
Architecture = x86_64
SigLevel = Never
[mingw64]
Server = https://repo.msys2.org/mingw/mingw64
P
docker run --rm -v $PWD/dl:/dl -v $PWD/msys:/out archlinux:latest bash -c '
  mkdir -p /out/var/lib/pacman && pacman --config /dl/pacman.conf --root /out --dbpath /out/var/lib/pacman --cachedir /dl/pkg --noconfirm --noscriptlet -Sy mingw-w64-x86_64-aravis 2>&1 | tail -25; chmod -R a+rX /out'
ls msys/mingw64/bin | grep -i -e aravis -e arv | head; du -sh msys/mingw64; ls dl
