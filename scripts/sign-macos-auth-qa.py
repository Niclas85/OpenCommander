#!/usr/bin/env python3
"""Sign the isolated UI app for real Keychain/OAuth tests, never production.

Requires an explicitly selected existing identity/profile. Does not request
profiles, change key ACLs, access credentials or register an FSKit module.
"""
import datetime
import hashlib
import pathlib
import plistlib
import shutil
import subprocess
import sys
import tempfile


def require(condition, message):
    if not condition:
        raise ValueError(message)


def sign(app, identity, profile):
    app = pathlib.Path(app).resolve(strict=True)
    profile = pathlib.Path(profile).resolve(strict=True)
    identifier = "com.github.niklaus85.OpenCommander.MacUITests"
    team = "WB497999XX"
    contents = app / "Contents"
    info = plistlib.loads((contents / "Info.plist").read_bytes())
    require(info.get("CFBundleIdentifier") == identifier, "Only the isolated MacUITests app is allowed")
    require(not (contents / "Extensions").exists() or
            not list((contents / "Extensions").iterdir()), "Detach QA FSKit extensions before signing")
    require(not str(app).startswith("/Applications/"), "Installed applications are not QA signing targets")
    decoded = subprocess.check_output(["security", "cms", "-D", "-i", str(profile)], stderr=subprocess.DEVNULL)
    metadata = plistlib.loads(decoded)
    allowed = metadata.get("Entitlements", {})
    require(metadata.get("TeamIdentifier") == [team], "Profile team mismatch")
    expiry = metadata.get("ExpirationDate")
    require(isinstance(expiry, datetime.datetime) and
            expiry.replace(tzinfo=datetime.timezone.utc) > datetime.datetime.now(datetime.timezone.utc),
            "Profile expired")
    require(identity.upper() in [hashlib.sha1(c).hexdigest().upper()
                                for c in metadata.get("DeveloperCertificates", [])],
            "Selected certificate is not authorized by the profile")
    exact = team + "." + identifier
    entitlements = {}
    for key in ("application-identifier", "com.apple.application-identifier"):
        require(allowed.get(key) in (exact, team + ".*"), "Profile does not authorize QA app identity")
        entitlements[key] = exact
    require(allowed.get("com.apple.developer.team-identifier") == team, "Profile entitlement team mismatch")
    require(any(group in (exact, team + ".*") for group in allowed.get("keychain-access-groups", [])),
            "Profile does not authorize isolated QA keychain group")
    entitlements.update({"com.apple.developer.team-identifier": team, "keychain-access-groups": [exact]})
    # Every validation precedes mutation. No task-debugging or production
    # keychain group entitlement is granted to the host or its helpers.
    shutil.copyfile(profile, contents / "embedded.provisionprofile")
    for item in sorted((contents / "MacOS").iterdir()):
        if item.is_file() and item.name != info["CFBundleExecutable"]:
            subprocess.run(["codesign", "--force", "--sign", identity, str(item)], check=True)
    for item in sorted((contents / "PlugIns").glob("*.bundle")):
        subprocess.run(["codesign", "--force", "--sign", identity, str(item)], check=True)
    with tempfile.TemporaryDirectory(prefix="OpenCommander-QASigning-") as temporary:
        path = pathlib.Path(temporary) / "Host.plist"
        path.write_bytes(plistlib.dumps(entitlements))
        subprocess.run(["codesign", "--force", "--sign", identity, "--entitlements", str(path), str(app)], check=True)
    subprocess.run(["codesign", "--verify", "--deep", "--strict", str(app)], check=True)
    print("PASS isolated QA profile, signature and keychain group; production unchanged")


if __name__ == "__main__":
    require(len(sys.argv) == 4, "Usage: sign-macos-auth-qa.py QA.app certificate-SHA1 profile")
    sign(*sys.argv[1:])
