#!/usr/bin/env python3
"""Reject stale iOS archives before they are packaged for installation."""
import plistlib
import subprocess
import sys
from pathlib import Path



def verify(app):
    with (app / "Info.plist").open("rb") as stream:
        info = plistlib.load(stream)
    primary = info.get("CFBundleIcons", {}).get("CFBundlePrimaryIcon", {})
    ipad = info.get("CFBundleIcons~ipad", {}).get("CFBundlePrimaryIcon", {})
    if any(icon.get("CFBundleIconName") != "iTamasCharcoalIcon" for icon in (primary, ipad)):
        raise ValueError("Archive does not point to the iTamas primary icon in both device families.")
    if not (app / "Assets.car").is_file():
        raise ValueError("Archive is missing the compiled icon asset catalog.")
    files = set(primary.get("CFBundleIconFiles", [])) | set(ipad.get("CFBundleIconFiles", []))
    if not files or not all(name.startswith("iTamasCharcoalIcon") for name in files):
        raise ValueError("Archive is missing Xcode-generated primary icon references.")
    images = []
    for name in files:
        matches = [path for path in app.glob(name + "*.png") if path.is_file()]
        if not matches:
            raise ValueError("Archive primary icon PNG is missing: " + name)
        images.extend(matches)
    scripts = Path(__file__).resolve().parent
    reference = scripts.parent / "iTamas/BridgeAssets.xcassets/iTamasCharcoalIcon.appiconset/iTamas-120.png"
    subprocess.run(["xcrun", "swift", str(scripts / "verify-icon-artwork.swift"),
                    str(reference), *map(str, images)], check=True)
    print("Verified iTamas primary app icon.")


if __name__ == "__main__":
    try:
        verify(Path(sys.argv[1]))
    except (IndexError, OSError, ValueError, plistlib.InvalidFileException) as error:
        sys.exit("Icon verification failed: " + str(error))
