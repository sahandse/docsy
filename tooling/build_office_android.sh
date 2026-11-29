#!/usr/bin/env bash
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
: "${ANDROID_NDK_HOME:=${ANDROID_NDK_LATEST_HOME:-}}"
export ANDROID_NDK_HOME
if [[ ! -d "$ANDROID_NDK_HOME" ]]; then
  echo 'An Android NDK is required.' >&2
  exit 1
fi
cd "$root/native/office_bridge"
# 16 KiB page alignment is required on recent Android devices.
export RUSTFLAGS="${RUSTFLAGS:-} -C link-arg=-Wl,-z,max-page-size=16384"
cargo ndk -t arm64-v8a -t x86_64 --platform 29 \
  -o "$root/android/app/src/main/jniLibs" build --release
for abi in arm64-v8a x86_64; do
  test -s "$root/android/app/src/main/jniLibs/$abi/libdocsy_office_bridge.so"
done
