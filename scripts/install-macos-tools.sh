#!/bin/bash
# Linux tools used to sign application bundles and create compressed DMGs.
set -euo pipefail

install_dir=$(realpath -m "${1:?Usage: $0 INSTALL_DIR}")
mkdir -p "$install_dir/bin"
tools_work=$(mktemp -d)
trap 'rm -rf "$tools_work"' EXIT

codesign_package=apple-codesign-0.29.0-x86_64-unknown-linux-musl
curl -fL --retry 3 -o "$tools_work/codesign.tar.gz" \
  "https://github.com/indygreg/apple-platform-rs/releases/download/apple-codesign/0.29.0/$codesign_package.tar.gz"
printf '%s  %s\n' \
  dbe85cedd8ee4217b64e9a0e4c2aef92ab8bcaaa41f20bde99781ff02e600002 \
  "$tools_work/codesign.tar.gz" | sha256sum -c -
tar -xzf "$tools_work/codesign.tar.gz" -C "$install_dir/bin" \
  --strip-components=1 "$codesign_package/rcodesign"

dmg_revision=1cc791e4173da9cb0b0cc16c5a1aaa25d5eb5efa
curl -fL --retry 3 -o "$tools_work/dmg.tar.gz" \
  "https://github.com/fanquake/libdmg-hfsplus/archive/$dmg_revision.tar.gz"
mkdir "$tools_work/dmg"
tar -xzf "$tools_work/dmg.tar.gz" --strip-components=1 -C "$tools_work/dmg"
# The converter leaves the logical disk size unset in its UDIF footer.
sed -i 's/koly.fUDIFSectorCount = 0;/koly.fUDIFSectorCount = iso->getLength(iso) \/ 512;/' \
  "$tools_work/dmg/dmg/dmglib.c"
cmake -S "$tools_work/dmg" -B "$tools_work/build" \
  -DCMAKE_BUILD_TYPE=Release
cmake --build "$tools_work/build" --parallel 2
install -m755 "$tools_work/build/dmg/dmg" "$install_dir/bin/dmg"

# Linux Clang lacks compiler-rt's Darwin helper for @available checks.
# Build that component for both targets, without needing the full LLVM tree.
curl -fL --retry 3 -o "$tools_work/os_version_check.c" \
  https://raw.githubusercontent.com/llvm/llvm-project/llvmorg-18.1.8/compiler-rt/lib/builtins/os_version_check.c
printf '%s  %s\n' \
  8ed75fa38482b18f17797c1530739688b6939b7c6495b2ffc1361114b1184c1c \
  "$tools_work/os_version_check.c" | sha256sum -c -
for arch in x86_64 arm64; do
  minimum=10.11
  if [[ $arch == arm64 ]]; then minimum=11.0; fi
  xcrun clang -arch "$arch" -mmacosx-version-min="$minimum" \
    -std=c11 -include stdbool.h -O2 -fPIC -c "$tools_work/os_version_check.c" \
    -o "$tools_work/$arch.o"
  llvm-ar rcs "$tools_work/$arch.a" "$tools_work/$arch.o"
done
llvm-lipo -create "$tools_work/x86_64.a" "$tools_work/arm64.a" \
  -output "$(xcrun --show-sdk-path)/usr/lib/libclang_rt.os_version_check.a"
