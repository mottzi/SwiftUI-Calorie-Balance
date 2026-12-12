"""Run from the project root with 'archive' or 'distribution' to inspect 1.6.0 (3) offline."""
from datetime import datetime, timezone
import hashlib
import json
from pathlib import Path
import plistlib
import subprocess
import sys
import tempfile


ROOT = Path("build/160b3")
APP = "com.count.kcal.app"
BUNDLES = {APP + suffix for suffix in ("", ".widget", ".watch", ".watch.complications")}
LANGUAGES = ("en", "de", "fr", "es", "zh-Hans")
HEALTH_UPDATE_KEY = "NSHealthUpdateUsageDescription"


def read(path):
    return plistlib.loads(path.read_bytes())


def inspect(bundle, distribution):
    info = read(bundle / "Info.plist")
    identifier = info["CFBundleIdentifier"]
    assert identifier in BUNDLES, identifier
    assert (info["CFBundleShortVersionString"], info["CFBundleVersion"]) == ("1.6.0", "3")
    assert info["MinimumOSVersion"] == ("10.5" if ".watch" in identifier else "17.0")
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
        assert info["ITSAppUsesNonExemptEncryption"] is False
        if distribution:
            assert ent["aps-environment"] == "production"
            assert ent["com.apple.developer.icloud-container-environment"] == "Production"
    manifest = read(bundle / "PrivacyInfo.xcprivacy")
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


def verify(stage):
    assert stage in ("archive", "distribution")
    report = dict(stage=stage, version="1.6.0", build="3", languages=LANGUAGES)
    with tempfile.TemporaryDirectory() as temp:
        if stage == "archive":
            base = ROOT / "Count.kcal.xcarchive/Products/Applications"
        else:
            ipa = ROOT / "export/Count.kcal.ipa"
            subprocess.run(["ditto", "-x", "-k", ipa, temp], check=True)
            base = Path(temp) / "Payload"
            report.update(sha256=hashlib.sha256(ipa.read_bytes()).hexdigest(), size=ipa.stat().st_size)
        products = sorted(p for p in base.rglob("*") if p.is_dir() and p.suffix in (".app", ".appex"))
        rows = [inspect(p, stage == "distribution") for p in products]
        assert len(rows) == 4 and {item["identifier"] for item in rows} == BUNDLES
        report["bundles"] = rows
    print(json.dumps(report, indent=2))


if __name__ == "__main__":
    if not __debug__:
        raise SystemExit("Run without Python optimization to keep verification assertions enabled.")
    verify(sys.argv[1])
