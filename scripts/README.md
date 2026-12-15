# Scripts

Various scripts and configurations used to configure, build, and package Pragtical.

### Build

- **build.sh**
- **build-windows.ps1**: Native x64 MSVC build, tests, ZIP, and Inno Setup installer.
- **build-packages.sh**: In root directory, as all in one script; relies to the
  ones in this directory.

For a native Windows build, use PowerShell 7.3 or newer in an x64 MSVC developer
environment (VS 2022). Install Git, Python, CMake, and Inno Setup 6, then run
from the repository root:

```powershell
python -m pip install 'meson>=1.12' ninja
meson setup build --wrap-mode=forcefallback -Dppm=false -Db_vscrt=mt
meson compile -C build
```

Meson requires libiconv for MSVC and builds the bundled GNU implementation
when fallbacks are enabled and needed. `--wrap-mode=forcefallback` selects
the subproject even if a system copy is available. For native MSVC builds,
keep `-Dppm=false`: PPM's sources require POSIX headers. To compile PPM
with `-Dppm=true` on Windows, use an MSYS2 environment such as UCRT64
with the MinGW-w64 toolchain.

To also test and package the editor, run
`./scripts/build-windows.ps1 -Configuration pr -Version dev`. Use
`-Configuration rolling` or `release` for LTO and PGO builds. The script
runs the Lua suite and native plugin checks, bundles the pinned PPM executable,
and writes a portable ZIP and installer to `artifacts/windows/`. Add
`-TestInstaller` to also install, check, and uninstall a temporary copy.
MSYS2 and the Visual C++ redistributable are not needed for these packages;
the editor and its compiled dependencies use the static MSVC runtime.

For macOS cross-builds on Linux, put an OSXCross toolchain with the macOS 15.5
SDK on `PATH`. Install xorriso and the Python packages `ds_store==1.3.1` and
`mac_alias==2.2.3`, then run from the repository root:

```sh
bash scripts/install-macos-tools.sh /tmp/pragtical-macos-tools
export PATH="/tmp/pragtical-macos-tools/bin:$PATH"
export SDKROOT="$(xcrun --show-sdk-path)"
bash scripts/build.sh --bundle --forcefallback --lto \
  --cross-platform macos --cross-arch x86_64 \
  --cross-file resources/cross/macos-osxcross-x86_64.ini
bash scripts/package.sh --version dev --dmg --release \
  --cross-platform macos --cross-arch x86_64
```

Use `arm64` instead of `x86_64` for Apple Silicon. The Intel deployment target
remains 10.11; ARM64 targets 11.0. The tool installer adds the compiler-rt
availability helper to the selected SDK, so that SDK must be writable.
Packages are ad-hoc signed after stripping. macOS PGO training is not run by
the Linux cross-build jobs.

PR CI tests the macOS x86_64 bundle under pdlinux in its existing Linux build job.
`setup-pdlinux.sh` extracts a checksum-verified PureDarwin release image and
compiles only pdlinux's pinned loader; the composite setup action caches the
prepared runtime. Rolling and release CI only build the packages for now.

To test an x86_64 bundle locally on x86_64 Linux hardware, install GCC, curl,
zstd, 7z and debugfs, then run:

```sh
bash scripts/setup-pdlinux.sh /tmp/pragtical-pdlinux
export PDLINUX_ROOT=/tmp/pragtical-pdlinux/root
export PDLINUX_BIN=/tmp/pragtical-pdlinux/bin/pdlinux
bash scripts/run-macos-tests.sh Pragtical.app
```

The test runner uses SDL's dummy video/audio drivers and surface renderer,
with a private profile. The headless harness exits with the test result and
skips normal editor/Lua teardown, which can hang under pdlinux. The native
lifecycle tests retain their own child processes and shutdown checks.
Nonzero exits and timeouts fail CI; logs are uploaded as artifacts. These
checks exercise PureDarwin's API implementations, so they complement testing
on Apple's actual runtime.

### Package

- **appdmg.sh**:    Create a DMG with [AppDMG][1] on macOS or `appdmg.py` on Linux.
- **appdmg.py**:    Linux DMG packaging with xorriso, libdmg-hfsplus and rcodesign.
- **install-macos-tools.sh**: Install Linux DMG and ad-hoc signing tools locally.
- **appimage.sh**:  [AppImage][2] builder.
- **innosetup.sh**: Creates a 32/64 bit [InnoSetup][3] installer package.
- **package.sh**:   Creates all binary / DMG image / installer / source packages.

### Utility

- **common.sh**:               Common functions used by other scripts.
- **install-dependencies.sh**: Installs required applications to build, package
  and run Pragtical, mainly useful for CI and documentation purpose.
  Preferably not to be used in user systems.
- **fontello-config.json**:    [Fontello][4] project for `data/fonts/icons.ttf`.
- **generate_header.sh**: Generates a header file for native plugin API
- **keymap-generator**: Generates a JSON file containing the keymap

To update the icon font, import `fontello-config.json` into Fontello, add the
required icons without changing existing character codes, and download the
font archive. Save its `font/icons.ttf` to `data/fonts/icons.ttf` and keep the
updated `config.json` as `scripts/fontello-config.json`.

[1]: https://github.com/LinusU/node-appdmg
[2]: https://docs.appimage.org/
[3]: https://jrsoftware.org/isinfo.php
[4]: https://fontello.com/
