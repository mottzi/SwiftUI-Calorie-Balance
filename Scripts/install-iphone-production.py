#!/usr/bin/env python3
"""Validate the signed app before installing a local Count.kcal build in place."""
import argparse
import plistlib
import subprocess
from pathlib import Path

BUNDLE = "com.count.kcal.app"
TEAM = "4DXABR577J"
ENVIRONMENT = "com.apple.developer.icloud-container-environment"


def require(condition, reason):
    if not condition:
        raise SystemExit("Install blocked: " + reason)


def check(app, devices):
    subprocess.run(["codesign", "--verify", "--deep", "--strict", app], check=True)
    signed = plistlib.loads(subprocess.check_output(
        ["codesign", "-d", "--entitlements", ":-", app], stderr=subprocess.DEVNULL))
    info = plistlib.loads((app / "Info.plist").read_bytes())
    require(info.get("CFBundleIdentifier") == BUNDLE and
            signed.get("application-identifier") == f"{TEAM}.{BUNDLE}", "unexpected app or team")
    require(signed.get(ENVIRONMENT) == "Production", "CloudKit signature must explicitly specify Production")
    require(info.get("CountSharingCloudEnvironment") == "Production", "local sharing store must be Production")
    require("CloudKit" in signed.get("com.apple.developer.icloud-services", []) and
            signed.get("com.apple.developer.icloud-container-identifiers") == ["iCloud." + BUNDLE],
            "unexpected CloudKit container or service")
    profile = plistlib.loads(subprocess.check_output(
        ["security", "cms", "-D", "-i", app / "embedded.mobileprovision"]))
    require("Production" in profile["Entitlements"].get(ENVIRONMENT, []), "profile lacks Production")
    require(set(devices).issubset(profile.get("ProvisionedDevices", [])), "device not in profile")
    print("Verified Count.kcal, CloudKit Production and Production storage.", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("app", type=Path)
    parser.add_argument("devices", metavar="UDID", nargs="+")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--check-only", action="store_true")
    mode.add_argument("--install-only", action="store_true",
                      help="Install in place without launching the app.")
    mode.add_argument("--launch-only", action="store_true",
                      help="Launch the installed app without reinstalling it.")
    args = parser.parse_args()
    check(args.app, args.devices)
    if not args.check_only and not args.launch_only:
        for udid in args.devices:
            subprocess.run(["xcrun", "devicectl", "device", "install", "app", "--device", udid,
                            args.app, "--timeout", "90"], check=True)
    if not args.check_only and not args.install_only:
        for udid in args.devices:
            subprocess.run(["xcrun", "devicectl", "device", "process", "launch",
                            "--device", udid, BUNDLE, "--timeout", "30"], check=True)
