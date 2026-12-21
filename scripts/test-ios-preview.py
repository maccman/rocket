"""Build the native preview inputs without an Expo account or signing keys."""

import json
import plistlib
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
        if path.suffix == ".swift" and "macOS" not in path.parts:
            raise SystemExit(f"Include {path} in .easignore so EAS builds the same sources as Xcode")
    return included


def check(work):
    for path in preview_files():
        target = work / path
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(ROOT / path, target)

    apps = work / "Apps"
    profile = json.loads((apps / "eas.json").read_text())["build"]["preview"]["ios"]
    if not (apps / ".eas/build" / profile["config"]).is_file():
        raise SystemExit("Missing EAS workflow in the preview upload")
    config = apps / "iOS/Local.xcconfig"
    if config.exists():
        raise SystemExit("Local.xcconfig must stay out of the preview upload")
    config.write_text("GOOGLE_CLIENT_ID_PREFIX = 123-example\nGEMINI_PROJECT_ID = example-cloud\n")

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
    if (info["GoogleClientID"] != "123-example.apps.googleusercontent.com"
            or info["CFBundleURLTypes"][0]["CFBundleURLSchemes"] != ["com.googleusercontent.apps.123-example"]):
        raise SystemExit("The iOS client ID and Google callback must match")


if __name__ == "__main__":
    with tempfile.TemporaryDirectory() as directory:
        check(Path(directory))
