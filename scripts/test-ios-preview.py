"""Build the native preview inputs without an Expo account or signing keys."""

import hashlib
import json
import plistlib
import runpy
import shutil
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def tracked(*options):
    result = subprocess.check_output(["git", "ls-files", "-z", *options], cwd=ROOT, text=True)
    return {Path(name) for name in result.split("\0") if name}


def preview_files():
    files = tracked()
    included = files - tracked("--cached", "--ignored", "--exclude-from=.easignore")
    for path in included:
        if "macOS" in path.parts:
            raise SystemExit(f"Mac source included in the iOS upload: {path}")
    mobile = tracked("--", "Apps/Shared", "Apps/iOS/Rocket", "Sources/RocketCore")
    for path in mobile - included:
        if (path.suffix == ".swift" or "Triage.xcassets" in path.parts) and "macOS" not in path.parts:
            raise SystemExit(f"Include {path} in .easignore so EAS builds the same sources as Xcode")
    return included


def check_google_setup(apps):
    ios = apps / "iOS"
    for name in ("Local.xcconfig", "Preview.xcconfig", "Preview-Info.plist"):
        if (ios / name).exists():
            raise SystemExit(f"{name} must stay out of the preview upload")
    prepare = runpy.run_path(str(apps / "prepare_ios.py"))["prepare"]
    config = ios / "Preview.xcconfig"
    prepare(ios, {})
    if config.read_text().strip():
        raise SystemExit("A sample build must work without Google configuration")
    shared = {"GOOGLE_CLIENT_ID_PREFIX": "123-example", "GEMINI_PROJECT_ID": "example-cloud"}
    prepare(ios, shared)
    if "GOOGLE_CLIENT_ID_PREFIX = 123-example" not in config.read_text():
        raise SystemExit("A shared build must keep its registered iOS client")

    def profile(name, prefix, email):
        return {"name": name, "prefix": prefix, "match": hashlib.sha256(email.encode()).hexdigest()}

    first = profile("Personal", "456-personal", "hello@example.org")
    second = profile("Work", "789-work", "willow@studio.example")
    invalid = [[], [dict(first, match="hello@example.org")], [dict(first, prefix="bad.example")]]
    invalid.extend([first, dict(second, **{key: first[key]})] for key in first)
    for entries in invalid:
        try:
            prepare(ios, dict(shared, GOOGLE_PERSONAL_CLIENTS=json.dumps(entries)))
        except ValueError:
            continue
        raise SystemExit("Invalid Personal clients must stop the build")

    clients = [first, second]
    prepare(ios, dict(shared, GOOGLE_PERSONAL_CLIENTS=json.dumps(clients)))
    if "123-example" in config.read_text():
        raise SystemExit("A private build must replace the shared client")
    return clients


def check(work):
    for path in preview_files():
        target = work / path
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(ROOT / path, target)

    apps = work / "Apps"
    profile = json.loads((apps / "eas.json").read_text())["build"]["preview"]["ios"]
    if not (apps / ".eas/build" / profile["config"]).is_file():
        raise SystemExit("Missing EAS workflow in the preview upload")
    clients = check_google_setup(apps)

    subprocess.run([
        "xcodebuild", "-quiet", "-project", str(apps / "iOS/Rocket.xcodeproj"),
        "-scheme", profile["scheme"], "-configuration", profile["buildConfiguration"],
        "-destination", "generic/platform=iOS", "-derivedDataPath", str(work / "DerivedData"),
        "CODE_SIGNING_ALLOWED=NO", "SWIFT_TREAT_WARNINGS_AS_ERRORS=YES", "build",
    ], check=True)
    app = work / "DerivedData/Build/Products/Release-iphoneos/Rocket.app"
    info = plistlib.loads((app / "Info.plist").read_bytes())
    expo = json.loads((apps / "app.json").read_text())["expo"]
    if info["CFBundleShortVersionString"] != expo["version"]:
        raise SystemExit("Keep the app target and Expo version in sync")
    if info["GeminiProjectID"] != "example-cloud":
        raise SystemExit("Missing Google Cloud project in the preview")
    refresh = info["CFBundleIdentifier"] + ".mail-refresh"
    if "fetch" not in info.get("UIBackgroundModes", []) or refresh not in info.get("BGTaskSchedulerPermittedIdentifiers", []):
        raise SystemExit("The preview must allow mail refresh for its own bundle identifier")
    profiles = [{"name": c["name"], "clientID": c["prefix"] + ".apps.googleusercontent.com",
                 "match": c["match"]} for c in clients]
    schemes = ["com.googleusercontent.apps." + c["prefix"] for c in clients]
    if (info.get("GooglePersonalClients") != profiles or info["GoogleClientID"] != profiles[0]["clientID"]
            or info["CFBundleURLTypes"][0]["CFBundleURLSchemes"] != schemes):
        raise SystemExit("Every private iOS client needs its own registered Google callback")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        check(Path(directory))
