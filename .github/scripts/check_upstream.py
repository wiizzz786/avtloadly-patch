#!/usr/bin/env python3
"""Check the latest upstream atvloadly and PlumeImpactor releases.

If a newer tag exists, update the version pins in the repo:
  - Dockerfile: FROM bitxeno/atvloadly:<tag> and ARG PLUME_REF=<tag>
  - setup.sh / setup.ps1: PlumeImpactor --branch <tag>
  - README.md: version mentions

The script only edits files. The workflow opens a pull request when the tree changes.
"""
from __future__ import annotations

import json
import os
import pathlib
import re
import sys
import urllib.error
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parents[2]


def github_get(url: str):
    headers = {
        "Accept": "application/vnd.github+json",
        "User-Agent": "atvloadly-patch-upstream-watch",
    }
    token = os.environ.get("GITHUB_TOKEN")
    if token:
        headers["Authorization"] = f"Bearer {token}"
    req = urllib.request.Request(url, headers=headers)
    with urllib.request.urlopen(req, timeout=30) as resp:
        return json.load(resp)


def latest_tag(repo: str) -> str | None:
    # Use the full release list (newest first) and include prereleases:
    # PlumeImpactor marks its v*-patch.NN releases as prerelease.
    try:
        releases = github_get(f"https://api.github.com/repos/{repo}/releases?per_page=10")
        for rel in releases:
            if not rel.get("draft") and rel.get("tag_name"):
                return str(rel["tag_name"]).strip()
    except urllib.error.HTTPError as err:
        if err.code != 404:
            raise
    tags = github_get(f"https://api.github.com/repos/{repo}/tags?per_page=1")
    if tags:
        return str(tags[0]["name"]).strip()
    return None


def replace_in_file(rel_path: str, pattern: str, replacement: str, current: str, new: str) -> bool:
    path = ROOT / rel_path
    if not path.is_file():
        return False
    text = path.read_text()
    new_text, count = re.subn(pattern, replacement, text)
    if count == 0 or new_text == text:
        return False
    path.write_text(new_text)
    print(f"updated {rel_path}: {current} -> {new}")
    return True


def main() -> int:
    changed = False

    atvloadly_tag = latest_tag("bitxeno/atvloadly")
    if atvloadly_tag:
        dockerfile = (ROOT / "Dockerfile").read_text()
        m = re.search(r"FROM bitxeno/atvloadly:(v[^\s]+)", dockerfile)
        current = m.group(1) if m else ""
        if current and current != atvloadly_tag:
            changed |= replace_in_file(
                "Dockerfile", r"(FROM bitxeno/atvloadly:)v[^\s]+", r"\g<1>" + atvloadly_tag, current, atvloadly_tag
            )
            changed |= replace_in_file(
                "Dockerfile", r"(ARG ATVLOADLY_REF=)v[^\s]+", r"\g<1>" + atvloadly_tag, current, atvloadly_tag
            )
            changed |= replace_in_file(
                ".github/workflows/ci.yml", r"(ATVLOADLY_REF:\s*)v[^\s]+", r"\g<1>" + atvloadly_tag, current, atvloadly_tag
            )
            if current in (ROOT / "README.md").read_text():
                changed |= replace_in_file("README.md", re.escape(current), atvloadly_tag, current, atvloadly_tag)
        else:
            print(f"atvloadly up to date: {current or 'unknown'}")
    else:
        print("warning: could not find latest atvloadly release", file=sys.stderr)

    plume_tag = latest_tag("bitxeno/PlumeImpactor")
    if plume_tag:
        dockerfile = (ROOT / "Dockerfile").read_text()
        m = re.search(r"ARG PLUME_REF=([^\s]+)", dockerfile)
        current = m.group(1) if m else ""
        if current and current != plume_tag:
            for rel in (
                "Dockerfile",
                "setup.sh",
                "setup.ps1",
                "README.md",
                ".github/workflows/native-release.yml",
                ".github/workflows/ci.yml",
            ):
                changed |= replace_in_file(rel, re.escape(current), plume_tag, current, plume_tag)
        else:
            print(f"PlumeImpactor up to date: {current or 'unknown'}")
    else:
        print("warning: could not find latest PlumeImpactor release", file=sys.stderr)

    # Write summary for the workflow log.
    summary = os.environ.get("GITHUB_STEP_SUMMARY")
    if summary:
        with open(summary, "a", encoding="utf-8") as fh:
            fh.write(f"- atvloadly latest: `{atvloadly_tag}`\n")
            fh.write(f"- PlumeImpactor latest: `{plume_tag}`\n")
            fh.write(f"- pins changed: `{changed}`\n")
    return 0


if __name__ == "__main__":
    sys.exit(main())
