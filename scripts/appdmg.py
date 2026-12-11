#!/usr/bin/env python3
"""Create a signed macOS application DMG on Linux without mounting an image."""

import datetime
from pathlib import Path
import secrets
import shutil
import stat
import struct
import subprocess
import sys
import tempfile

from ds_store import DSStore
from mac_alias import ALIAS_EJECTABLE_DISK, Alias, TargetInfo, VolumeInfo


def extract_hfs(image, output):
    """Keep the HFS+ partition, rather than distributing a hybrid ISO image."""
    with image.open("rb") as disk, output.open("wb") as target:
        block = struct.unpack_from(">H", disk.read(512), 2)[0]
        disk.seek(block)
        entries = struct.unpack_from(">I", disk.read(512), 4)[0]
        for index in range(1, entries + 1):
            disk.seek(index * block)
            entry = disk.read(512)
            if entry[48:80].rstrip(b"\0") == b"Apple_HFS":
                start, remaining = struct.unpack_from(">II", entry, 8)
                disk.seek(start * block)
                remaining *= block
                while remaining:
                    data = disk.read(min(remaining, 1024 * 1024))
                    if not data:
                        raise RuntimeError("Truncated HFS+ partition")
                    target.write(data)
                    remaining -= len(data)
                return
        raise RuntimeError("No HFS+ partition in generated image")


def set_background(image, layout):
    """Resolve the Finder alias against the image's actual HFS+ catalog.

    Patch the reserved layout file in place so the catalog IDs and dates
    remain those used by the alias. HFS+ structures follow Apple's TN1150.
    """
    with image.open("r+b") as disk:
        disk.seek(1024)
        header = disk.read(512)
        if header[:2] != b"H+":
            raise RuntimeError("Invalid HFS+ volume header")
        block = struct.unpack_from(">I", header, 40)[0]

        def extents(fork):
            for offset in range(16, 80, 8):
                start, count = struct.unpack_from(">II", fork, offset)
                if count:
                    yield start * block, count * block

        def write_fork(fork, payload):
            for offset, size in extents(fork):
                disk.seek(offset)
                disk.write(payload[:size])
                payload = payload[size:]
            if payload:
                raise RuntimeError("Finder metadata exceeds its HFS+ extents")

        catalog_fork = header[272:352]
        catalog = bytearray()
        for offset, size in extents(catalog_fork):
            disk.seek(offset)
            catalog.extend(disk.read(size))
        node_size = struct.unpack_from(">H", catalog, 32)[0]
        leaf = struct.unpack_from(">I", catalog, 24)[0]
        records = {}
        while leaf:
            node = catalog[leaf * node_size:(leaf + 1) * node_size]
            for index in range(struct.unpack_from(">H", node, 10)[0]):
                offset = struct.unpack_from(">H", node, node_size - 2 * (index + 1))[0]
                key_size, parent, length = struct.unpack_from(">HIH", node, offset)
                name = node[offset + 8:offset + 8 + length * 2].decode("utf-16-be")
                record = node[offset + 2 + key_size:]
                record_type = struct.unpack_from(">H", record)[0]
                if record_type in (1, 2):
                    records[parent, name] = record
                if record_type == 2 and stat.S_ISREG(struct.unpack_from(">H", record, 42)[0]):
                    # xorriso synthesizes Finder type/creator metadata. Native
                    # code signing rejects this extra metadata in app bundles.
                    start = leaf * node_size + offset + 2 + key_size + 48
                    catalog[start:start + 32] = bytes(32)
            leaf = struct.unpack_from(">I", node)[0]
        write_fork(catalog_fork, catalog)

        folder_id = struct.unpack_from(">I", records[2, ".background"], 8)[0]
        file_id, created = struct.unpack_from(">II", records[folder_id, "appdmg.png"], 8)
        epoch = datetime.datetime(1904, 1, 1, tzinfo=datetime.timezone.utc)
        alias = Alias(
            volume=VolumeInfo(
                "Pragtical", epoch + datetime.timedelta(
                    seconds=struct.unpack_from(">I", header, 16)[0]),
                b"H+", ALIAS_EJECTABLE_DISK, 0xD02, b"\0\0",
                posix_path="/Volumes/Pragtical",
            ),
            target=TargetInfo(
                0, "appdmg.png", folder_id, file_id,
                epoch + datetime.timedelta(seconds=created), b"\0" * 4, b"\0" * 4,
                folder_name=".background", cnid_path=(folder_id,),
                posix_path="/.background/appdmg.png",
            ),
        )
        with DSStore.open(str(layout), "r+") as store:
            options = store["."]["icvp"]
            options["backgroundImageAlias"] = alias.to_bytes()
            store["."]["icvp"] = options
        payload = layout.read_bytes()
        layout_fork = records[2, ".DS_Store"][88:168]
        if len(payload) != struct.unpack_from(">Q", layout_fork)[0]:
            raise RuntimeError("Background layout changed its reserved size")
        write_fork(layout_fork, payload)


def main():
    app = Path(sys.argv[1]).resolve()
    output = Path(sys.argv[2]).resolve()
    resources = Path(__file__).resolve().parent.parent / "resources"

    with tempfile.TemporaryDirectory(prefix="pragtical-dmg-") as temporary:
        work = Path(temporary)
        stage = work / "Pragtical"
        stage.mkdir()
        shutil.copytree(app, stage / "Pragtical.app", symlinks=True)
        (stage / "Applications").symlink_to("/Applications")
        (stage / ".background").mkdir()
        shutil.copy2(resources / "macos/appdmg.png", stage / ".background/appdmg.png")

        # Reserve the alias's space; replace its IDs and dates after imaging.
        created = datetime.datetime(2020, 1, 1, tzinfo=datetime.timezone.utc)
        background = Alias(
            volume=VolumeInfo(
                "Pragtical", created, b"H+", ALIAS_EJECTABLE_DISK, 0xD02, b"\0\0",
                posix_path="/Volumes/Pragtical",
            ),
            target=TargetInfo(
                0, "appdmg.png", 0, 0, created, b"\0" * 4, b"\0" * 4,
                folder_name=".background", cnid_path=(0,),
                posix_path="/.background/appdmg.png",
            ),
        )
        with DSStore.open(str(stage / ".DS_Store"), "w+") as store:
            store["."]["bwsp"] = {
                "WindowBounds": "{{360, 360}, {480, 382}}",
                "ShowToolbar": False, "ShowStatusBar": False,
                "ShowSidebar": False, "ShowPathbar": False,
                "ShowTabView": False, "SidebarWidth": 0,
            }
            store["."]["icvp"] = {
                "viewOptionsVersion": 1, "iconSize": 80.0, "textSize": 12.0,
                "arrangeBy": "none", "backgroundType": 2,
                "labelOnBottom": True, "showIconPreview": True,
                "backgroundColorRed": 1.0, "backgroundColorGreen": 1.0,
                "backgroundColorBlue": 1.0, "showItemInfo": False,
                "gridSpacing": 100.0, "gridOffsetX": 0.0, "gridOffsetY": 0.0,
                "backgroundImageAlias": background.to_bytes(),
            }
            store["."]["vSrn"] = ("long", 1)
            store["."]["icvl"] = ("type", b"icnv")
            store["Pragtical.app"]["Iloc"] = (144, 238)
            store["Applications"]["Iloc"] = (336, 238)

        # Strip and finish copying the bundle before signing its nested code.
        subprocess.run([
            "rcodesign", "sign", "--config-file", "/dev/null",
            str(stage / "Pragtical.app"),
        ], check=True)
        subprocess.run([
            "xorriso", "-as", "mkisofs", "-quiet", "-R", "-V", "Pragtical",
            "-hfsplus", "-hfsplus-serial-no", secrets.token_hex(8),
            "-hfs-bless-by", "show_folder", "/",
            "-o", str(work / "Pragtical.hybrid"), str(stage),
        ], check=True)
        extract_hfs(work / "Pragtical.hybrid", work / "Pragtical.hfs")
        set_background(work / "Pragtical.hfs", stage / ".DS_Store")
        subprocess.run([
            "dmg", str(work / "Pragtical.hfs"), str(output),
        ], check=True)
        if not output.is_file() or output.stat().st_size == 0:
            raise RuntimeError("DMG creation produced no image")


if __name__ == "__main__":
    main()
