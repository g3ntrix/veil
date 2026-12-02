#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
out="$root/vendor/tun2socks"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$out"
for arch in arm64 amd64; do
    asset="tun2socks-darwin-$arch"
    curl -fsSL --retry 3 "https://github.com/xjasonlyu/tun2socks/releases/download/v2.6.0/$asset.zip" -o "$work/$asset.zip"
    unzip -oq "$work/$asset.zip" -d "$work"
done
lipo -create "$work/tun2socks-darwin-arm64" "$work/tun2socks-darwin-amd64" -output "$out/tun2socks"
