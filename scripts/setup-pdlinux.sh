#!/bin/bash
# Use the prebuilt PureDarwin userland; only the Linux loader is compiled.
set -euo pipefail

install_dir=$(realpath -m "${1:?Usage: $0 INSTALL_DIR}")
runtime_version=2026.12
image_version=2026.12.20261212.1945.24f0058
loader_revision=8528ee0f8241a0758249911396046c7e5c5c60a6
image="puredarwin-full-$image_version-x86_64.img.zst"
image_sha=a2a5faba0e847b21c572636dbac5784c398a3a6ec17a1287322fec6e1579fff1
if [[ $(uname -s) != Linux || $(uname -m) != x86_64 ]]; then
  echo 'pdlinux setup requires x86_64 Linux.' >&2
  exit 1
fi

work_dir=$(mktemp -d)
trap 'rm -rf "$work_dir"' EXIT
mkdir -p "$install_dir/bin" "$install_dir/root" "$work_dir/source" "$work_dir/partition"
curl -fL --retry 3 -o "$work_dir/image.zst" \
  "https://github.com/PureDarwin/PureDarwin/releases/download/v$runtime_version/$image"
printf '%s  %s\n' "$image_sha" "$work_dir/image.zst" | sha256sum -c -
zstd -d --sparse "$work_dir/image.zst" -o "$work_dir/image.img"
7z e "$work_dir/image.img" '*ext4*.img' -o"$work_dir/partition" -y
partitions=("$work_dir/partition/"*.img)
[[ ${#partitions[@]} == 1 && -f ${partitions[0]} ]]
debugfs -R "rdump / \"$install_dir/root\"" "${partitions[0]}"

curl -fL --retry 3 -o "$work_dir/loader.tar.gz" \
  "https://github.com/PureDarwin/pdlinux/archive/$loader_revision.tar.gz"
tar -xzf "$work_dir/loader.tar.gz" --strip-components=1 -C "$work_dir/source"
(
  cd "$work_dir/source/src"
  gcc -O2 -pthread -o "$install_dir/bin/pdlinux" ./*.c
)

# The release's sh launcher otherwise tries missing shells and warns on stderr.
if [[ ! -e "$install_dir/root/usr/bin/sh" && ! -L "$install_dir/root/usr/bin/sh" ]]; then
  ln -s /bin/zsh "$install_dir/root/usr/bin/sh"
fi
test -f "$install_dir/root/usr/lib/dyld"
test -x "$install_dir/root/bin/zsh"
