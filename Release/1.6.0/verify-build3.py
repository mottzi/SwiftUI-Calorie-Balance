"""Inspect a 1.6.0 archive or distribution offline from the project root."""
import argparse
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import plistlib
import subprocess
import tempfile


APP = "com.count.kcal.app"
BUNDLES = {APP + suffix for suffix in ("", ".widget", ".watch", ".watch.complications")}
LANGUAGES = ("en", "de", "fr", "es", "zh-Hans")
HEALTH_UPDATE_KEY = "NSHealthUpdateUsageDescription"


def read(path):
    return plistlib.loads(path.read_bytes())


def inspect(bundle, distribution, build):
    info = read(bundle / "Info.plist")
    identifier = info["CFBundleIdentifier"]
    assert identifier in BUNDLES, identifier
    assert (info["CFBundleShortVersionString"], info["CFBundleVersion"]) == ("1.6.0", str(build)), identifier
    assert info["MinimumOSVersion"] == ("10.5" if ".watch" in identifier else "17.0")
    if identifier == APP or build >= 4:
        assert info.get("ITSAppUsesNonExemptEncryption") is False, (identifier, "ITSAppUsesNonExemptEncryption")
    if build >= 4:
        assert info.get("CFBundleDisplayName") == "Count.kcal", (identifier, "CFBundleDisplayName")
        if identifier == APP:
            assert "LSApplicationQueriesSchemes" not in info, (identifier, "LSApplicationQueriesSchemes")
    requires_update_purpose = identifier in (APP, APP + ".watch")
    if requires_update_purpose:
        purpose = info.get(HEALTH_UPDATE_KEY)
        assert isinstance(purpose, str) and purpose.strip(), (identifier, HEALTH_UPDATE_KEY)
    else:
        assert HEALTH_UPDATE_KEY not in info, (identifier, HEALTH_UPDATE_KEY)
    subprocess.run(["codesign", "--verify", "--deep", "--strict", bundle], check=True)
    ent = plistlib.loads(subprocess.check_output(
        ["codesign", "-d", "--entitlements", ":-", bundle], stderr=subprocess.DEVNULL))
    assert "group.4DXABR577J.com.count.kcal.app" in ent["com.apple.security.application-groups"]
    if identifier == APP:
        assert ent["com.apple.developer.healthkit"] and info["CKSharingSupported"]
        assert "CloudKit" in ent["com.apple.developer.icloud-services"]
        assert "iCloud.com.count.kcal.app" in ent["com.apple.developer.icloud-container-identifiers"]
        if build >= 10:
            assert info["CountSharingCloudEnvironment"] == "Production"
            assert "remote-notification" in info["UIBackgroundModes"]
        if distribution:
            assert ent["aps-environment"] == "production"
            assert ent["com.apple.developer.icloud-container-environment"] == "Production"
    manifest = read(bundle / "PrivacyInfo.xcprivacy")
    if build >= 4:
        assert manifest.get("NSPrivacyTracking") is False, (identifier, "NSPrivacyTracking")
        assert manifest.get("NSPrivacyTrackingDomains") == [], (identifier, "NSPrivacyTrackingDomains")
        assert manifest.get("NSPrivacyCollectedDataTypes") == [], (identifier, "NSPrivacyCollectedDataTypes")
    reasons = next(x["NSPrivacyAccessedAPITypeReasons"] for x in manifest["NSPrivacyAccessedAPITypes"]
                   if x["NSPrivacyAccessedAPIType"] == "NSPrivacyAccessedAPICategoryUserDefaults")
    assert sorted(reasons) == (["1C8F.1", "CA92.1"] if bundle.suffix == ".app" else ["1C8F.1"])
    for language in LANGUAGES:
        locale = bundle / (language + ".lproj")
        assert read(locale / "Localizable.strings").get("Privacy"), (identifier, language)
        if identifier != APP + ".watch.complications":
            assert info["NSHealthShareUsageDescription"]
            strings = read(locale / "InfoPlist.strings")
            assert strings["NSHealthShareUsageDescription"]
            if requires_update_purpose:
                purpose = strings.get(HEALTH_UPDATE_KEY)
                assert isinstance(purpose, str) and purpose.strip(), (identifier, language, HEALTH_UPDATE_KEY)
    result = dict(identifier=identifier, minimumOS=info["MinimumOSVersion"], signature="verified",
                  userDefaults=reasons, debugging=ent.get("get-task-allow", False),
                  push=ent.get("aps-environment"), cloud=ent.get("com.apple.developer.icloud-container-environment"))
    if distribution:
        identity = subprocess.run(["codesign", "-dvvv", bundle], capture_output=True, check=True)
        assert b"Authority=Apple Distribution" in identity.stderr
        profile = plistlib.loads(subprocess.check_output(
            ["security", "cms", "-D", "-i", bundle / "embedded.mobileprovision"]))
        assert not profile.get("ProvisionsAllDevices") and "ProvisionedDevices" not in profile
        assert not result["debugging"] and not profile["Entitlements"].get("get-task-allow")
        assert profile["Entitlements"]["application-identifier"] == "4DXABR577J." + identifier
        assert profile["ExpirationDate"].replace(tzinfo=timezone.utc) > datetime.now(timezone.utc)
        result["expiresUTC"] = profile["ExpirationDate"].isoformat()
    return result


def verify(stage, build):
    root = Path(f"build/160b{build}")
    report = dict(stage=stage, version="1.6.0", build=str(build), languages=LANGUAGES)
    with tempfile.TemporaryDirectory() as temp:
        if stage == "archive":
            base = root / "Count.kcal.xcarchive/Products/Applications"
            if not base.is_dir():
                raise SystemExit(f"Missing archive applications directory: {base}")
        else:
            ipa = root / "export/Count.kcal.ipa"
            if not ipa.is_file():
                raise SystemExit(f"Missing distribution IPA: {ipa}")
            subprocess.run(["ditto", "-x", "-k", ipa, temp], check=True)
            base = Path(temp) / "Payload"
            report.update(sha256=hashlib.sha256(ipa.read_bytes()).hexdigest(), size=ipa.stat().st_size)
        products = sorted(p for p in base.rglob("*") if p.is_dir() and p.suffix in (".app", ".appex"))
        rows = [inspect(p, stage == "distribution", build) for p in products]
        assert len(rows) == 4 and {item["identifier"] for item in rows} == BUNDLES
        report["bundles"] = rows
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run without Python optimization to keep verification assertions enabled.")
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("stage", choices=("archive", "distribution"))
    parser.add_argument("--build", type=int, default=10, help="Build number under build/160bN (default: 10)")
    args = parser.parse_args()
    verify(args.stage, args.build)
