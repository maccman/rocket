"""Prepare the iOS build in an EAS checkout. Only public OAuth metadata goes into the app."""

import json
import os
import plistlib
import re
import sys
from pathlib import Path


def validate_prefix(value):
    if not isinstance(value, str) or not re.fullmatch(r"[a-z0-9]+(?:-[a-z0-9]+)*", value) or value == "unconfigured":
        raise ValueError("Invalid iOS OAuth client prefix")
    return value


def apply_personal_clients(info, raw):
    """Use one registered callback per Personal project. The first also handles Cloud consent."""
    clients = json.loads(raw)
    if not isinstance(clients, list) or not clients:
        raise ValueError("Provide a nonempty list of Personal clients")
    profiles = []
    schemes = []
    labels = set()
    matches = set()
    for client in clients:
        if not isinstance(client, dict) or set(client) != {"name", "prefix", "match"}:
            raise ValueError("Expected a profile name, client prefix and mailbox fingerprint")
        name, match = client["name"], client["match"]
        prefix = validate_prefix(client["prefix"])
        scheme = "com.googleusercontent.apps." + prefix
        if not isinstance(name, str) or name != name.strip() or not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9 -]{0,23}", name):
            raise ValueError("Provide a short profile label without personal information")
        if not isinstance(match, str) or not re.fullmatch(r"[0-9a-f]{64}", match):
            raise ValueError("Invalid mailbox fingerprint")
        if scheme in schemes or match in matches or name.lower() in labels:
            raise ValueError("Duplicate Personal profile, client or account")
        labels.add(name.lower())
        matches.add(match)
        schemes.append(scheme)
        profiles.append({"name": name, "clientID": prefix + ".apps.googleusercontent.com", "match": match})
    info["GooglePersonalClients"] = profiles
    info["GoogleClientID"] = profiles[0]["clientID"]
    info["CFBundleURLTypes"][0]["CFBundleURLSchemes"] = schemes


def prepare(ios, env):
    project = env.get("GEMINI_PROJECT_ID", "")
    if project and not re.fullmatch(r"[a-z][a-z0-9-]{4,28}[a-z0-9]", project):
        raise ValueError("Invalid Google Cloud project ID")
    settings = []
    if project:
        settings.append("GEMINI_PROJECT_ID = " + project)
    # Explicit Personal configuration completely replaces a shared client, including its callback.
    if "GOOGLE_PERSONAL_CLIENTS" in env:
        info = plistlib.loads((ios / "Info.plist").read_bytes())
        apply_personal_clients(info, env["GOOGLE_PERSONAL_CLIENTS"])
        (ios / "Preview-Info.plist").write_bytes(plistlib.dumps(info))
        settings.append("ROCKET_INFO_PLIST = Preview-Info.plist")
    elif env.get("GOOGLE_CLIENT_ID_PREFIX"):
        settings.append("GOOGLE_CLIENT_ID_PREFIX = " + validate_prefix(env["GOOGLE_CLIENT_ID_PREFIX"]))
    (ios / "Preview.xcconfig").write_text("\n".join(settings) + "\n")


if __name__ == "__main__":
    prepare(Path(sys.argv[1]), os.environ)
