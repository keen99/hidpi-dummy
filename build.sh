#!/bin/bash
# build hidpi-dummy. no xcodeproj needed.
set -e
cd "$(dirname "$0")"
OUT="build/hidpi-dummy"
mkdir -p build
# universal: arm64 (Apple Silicon) + x86_64 (Intel)
clang -fobjc-arc -ObjC \
  -framework Foundation -framework AppKit -framework CoreGraphics \
  -mmacosx-version-min=12.0 \
  -arch arm64 -arch x86_64 \
  -o "$OUT" hidpi-dummy/main.m
echo "built: $OUT"
"$OUT" --list
