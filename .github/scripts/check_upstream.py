#!/usr/bin/env python3
"""Check upstream releases and pinned dependencies, updating repo pins when newer versions exist.

Upstream sources checked:
  1. bitxeno/atvloadly (latest GitHub release tag, verified on Docker Hub before bumping)
  2. bitxeno/PlumeImpactor (latest GitHub release tag, including prereleases)
  3. hyperion-cs/appleseum (latest commit SHA touching applekit/ on default branch)
  4. alpine 3.x base image in Dockerfile.anisette (Docker Hub library/alpine ^3\\.\\d+$)
  5. node Active LTS base image in Dockerfile (nodejs.org index.json + Docker Hub verification)

Note: ubuntu:22.04 in Dockerfile is intentionally NOT auto-bumped because
plumesign.real links against glibc matching bitxeno/atvloadly's Ubuntu 22.04 base.
"""
from __future__ import annotations

import argparse
from dataclasses import dataclass
import json
import os
import pathlib
import re
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request

ROOT = pathlib.Path(__file__).resolve().parents[2]
USER_AGENT = "atvloadly-patch-upstream-watch"
HTTP_TIMEOUT = 30

SEMVER_RE = re.compile(r"^v(\d+)\.(\d+)\.(\d+)$")
SHA40_RE = re.compile(r"^[0-9a-fA-F]{40}$")
ALPINE_MINOR_RE = re.compile(r"^3\.(\d+)$")
NODE_VERSION_RE = re.compile(r"^v(\d+)\.")


@dataclass
class CheckResult:
    name: str
    current: str
    latest: str
    updated: bool
    status: str


def http_get_json(url: str, *, github: bool = False):
    headers = {"User-Agent": USER_AGENT}
    if github:
        headers["Accept"] = "application/vnd.github+json"
        token = os.environ.get("GITHUB_TOKEN")
        if token:
            headers["Authorization"] = f"Bearer {token}"
    req = urllib.request.Request(url, headers=headers)
    with urllib.request.urlopen(req, timeout=HTTP_TIMEOUT) as resp:
        return json.load(resp)


def github_get(url: str):
    return http_get_json(url, github=True)


def docker_hub_tag_exists(repo: str, tag: str) -> bool | None:
    """Return True if repo:tag exists on Docker Hub, False on 404, None on transient error."""
    quoted_tag = urllib.parse.quote(tag, safe="")
    url = f"https://hub.docker.com/v2/repositories/{repo}/tags/{quoted_tag}"
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    try:
        with urllib.request.urlopen(req, timeout=HTTP_TIMEOUT) as resp:
            return resp.status == 200
    except urllib.error.HTTPError as err:
        if err.code == 404:
            return False
        print(f"warning: Docker Hub check for {repo}:{tag} failed (HTTP {err.code})", file=sys.stderr)
        return None
    except (urllib.error.URLError, TimeoutError, OSError) as err:
        print(f"warning: Docker Hub check for {repo}:{tag} failed: {err}", file=sys.stderr)
        return None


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


def latest_appleseum_sha(repo: str = "hyperion-cs/appleseum", path: str = "applekit") -> str | None:
    quoted_path = urllib.parse.quote(path, safe="/")
    commits = github_get(f"https://api.github.com/repos/{repo}/commits?path={quoted_path}&per_page=1")
    if not commits or not isinstance(commits, list):
        return None
    sha = str(commits[0].get("sha", "")).strip().lower()
    if SHA40_RE.fullmatch(sha):
        return sha
    return None


def latest_alpine_3x_tag() -> str | None:
    url: str | None = "https://hub.docker.com/v2/repositories/library/alpine/tags?name=3.&page_size=100"
    best_minor: int | None = None
    for _ in range(5):
        if not url:
            break
        data = http_get_json(url)
        for item in data.get("results", []):
            name = str(item.get("name", "")).strip()
            m = ALPINE_MINOR_RE.fullmatch(name)
            if m:
                minor = int(m.group(1))
                if best_minor is None or minor > best_minor:
                    best_minor = minor
        next_url = data.get("next")
        url = str(next_url) if next_url else None
    return f"3.{best_minor}" if best_minor is not None else None


def latest_node_active_lts_major() -> int | None:
    releases = http_get_json("https://nodejs.org/dist/index.json")
    best_major: int | None = None
    if not isinstance(releases, list):
        return None
    for entry in releases:
        if not isinstance(entry, dict):
            continue
        lts = entry.get("lts")
        if not lts:
            continue
        version = str(entry.get("version", "")).strip()
        m = NODE_VERSION_RE.match(version)
        if not m:
            continue
        major = int(m.group(1))
        if major % 2 != 0:
            continue
        if best_major is None or major > best_major:
            best_major = major
    return best_major


def replace_in_file(
    rel_path: str,
    pattern: str,
    replacement: str,
    current: str,
    new: str,
    *,
    root: pathlib.Path = ROOT,
    dry_run: bool = False,
) -> bool:
    path = root / rel_path
    if not path.is_file():
        return False
    text = path.read_text(encoding="utf-8")
    new_text, count = re.subn(pattern, replacement, text)
    if count == 0 or new_text == text:
        return False
    if not dry_run:
        path.write_text(new_text, encoding="utf-8")
    verb = "would update" if dry_run else "updated"
    print(f"{verb} {rel_path}: {current} -> {new}")
    return True


def parse_semver(tag: str) -> tuple[int, int, int] | None:
    m = SEMVER_RE.fullmatch(tag.strip())
    if not m:
        return None
    return (int(m.group(1)), int(m.group(2)), int(m.group(3)))


def list_git_tags(root: pathlib.Path = ROOT) -> list[str]:
    try:
        proc = subprocess.run(
            ["git", "-C", str(root), "tag", "--list", "v*"],
            capture_output=True,
            text=True,
            check=False,
            timeout=15,
        )
        if proc.returncode != 0:
            return []
        return [line.strip() for line in proc.stdout.splitlines() if line.strip()]
    except (OSError, subprocess.SubprocessError):
        return []


def read_dockerfile_patch_version(root: pathlib.Path = ROOT) -> str | None:
    dockerfile_path = root / "Dockerfile"
    if not dockerfile_path.is_file():
        return None
    text = dockerfile_path.read_text(encoding="utf-8")
    m = re.search(r"ARG PATCH_VERSION=(v\d+\.\d+\.\d+)\b", text)
    return m.group(1) if m else None


def compute_next_patch_version(
    root: pathlib.Path = ROOT,
    *,
    git_tags: list[str] | None = None,
) -> str | None:
    candidates: list[tuple[int, int, int]] = []
    tags = list_git_tags(root) if git_tags is None else git_tags
    for tag in tags:
        parsed = parse_semver(tag)
        if parsed is not None:
            candidates.append(parsed)

    dockerfile_ver = read_dockerfile_patch_version(root)
    if dockerfile_ver:
        parsed = parse_semver(dockerfile_ver)
        if parsed is not None:
            candidates.append(parsed)

    if not candidates:
        return None
    major, minor, patch = max(candidates)
    return f"v{major}.{minor}.{patch + 1}"


def _bounded_token_pattern(token: str) -> str:
    return rf"(?<![A-Za-z0-9._-]){re.escape(token)}(?![A-Za-z0-9._-])"


def _bounded_hex_pattern(sha: str) -> str:
    return rf"(?<![0-9a-fA-F]){re.escape(sha)}(?![0-9a-fA-F])"


def check_atvloadly(root: pathlib.Path, *, dry_run: bool) -> tuple[CheckResult, str | None]:
    dockerfile_path = root / "Dockerfile"
    dockerfile = dockerfile_path.read_text(encoding="utf-8") if dockerfile_path.is_file() else ""
    m = re.search(r"FROM bitxeno/atvloadly:([^\s]+)", dockerfile)
    current = m.group(1) if m else ""

    try:
        atvloadly_tag = latest_tag("bitxeno/atvloadly")
    except (urllib.error.URLError, TimeoutError, OSError, json.JSONDecodeError, ValueError, KeyError) as err:
        print(f"warning: failed to check bitxeno/atvloadly: {err}", file=sys.stderr)
        return CheckResult("bitxeno/atvloadly", current or "unknown", "error", False, f"check failed ({err})"), None

    if not atvloadly_tag:
        print("warning: could not find latest atvloadly release", file=sys.stderr)
        return CheckResult("bitxeno/atvloadly", current or "unknown", "unknown", False, "no release found"), None

    if not current or current == atvloadly_tag:
        print(f"atvloadly up to date: {current or 'unknown'}")
        return CheckResult("bitxeno/atvloadly", current or "unknown", atvloadly_tag, False, "up to date"), None

    exists = docker_hub_tag_exists("bitxeno/atvloadly", atvloadly_tag)
    if exists is not True:
        reason = (
            "waiting for Docker Hub image"
            if exists is False
            else "Docker Hub tag verification unavailable"
        )
        print(
            f"skipping atvloadly {current} -> {atvloadly_tag}: {reason}",
            file=sys.stderr,
        )
        return CheckResult("bitxeno/atvloadly", current, atvloadly_tag, False, reason), None

    updated = False
    updated |= replace_in_file(
        "Dockerfile",
        r"(FROM bitxeno/atvloadly:)[^\s]+",
        r"\g<1>" + atvloadly_tag,
        current,
        atvloadly_tag,
        root=root,
        dry_run=dry_run,
    )
    updated |= replace_in_file(
        "Dockerfile",
        r"(ARG ATVLOADLY_REF=)[^\s]+",
        r"\g<1>" + atvloadly_tag,
        current,
        atvloadly_tag,
        root=root,
        dry_run=dry_run,
    )
    updated |= replace_in_file(
        ".github/workflows/ci.yml",
        r"(ATVLOADLY_REF:\s*)[^\s]+",
        r"\g<1>" + atvloadly_tag,
        current,
        atvloadly_tag,
        root=root,
        dry_run=dry_run,
    )
    token_pat = _bounded_token_pattern(current)
    updated |= replace_in_file("README.md", token_pat, atvloadly_tag, current, atvloadly_tag, root=root, dry_run=dry_run)
    updated |= replace_in_file("patch-ui.py", token_pat, atvloadly_tag, current, atvloadly_tag, root=root, dry_run=dry_run)

    status = "would update" if (updated and dry_run) else ("updated" if updated else "no file changes")
    label = f"atvloadly {current}->{atvloadly_tag}" if updated else None
    return CheckResult("bitxeno/atvloadly", current, atvloadly_tag, updated, status), label


def check_plume_impactor(root: pathlib.Path, *, dry_run: bool) -> tuple[CheckResult, str | None]:
    dockerfile_path = root / "Dockerfile"
    dockerfile = dockerfile_path.read_text(encoding="utf-8") if dockerfile_path.is_file() else ""
    m = re.search(r"ARG PLUME_REF=([^\s]+)", dockerfile)
    current = m.group(1) if m else ""

    try:
        plume_tag = latest_tag("bitxeno/PlumeImpactor")
    except (urllib.error.URLError, TimeoutError, OSError, json.JSONDecodeError, ValueError, KeyError) as err:
        print(f"warning: failed to check bitxeno/PlumeImpactor: {err}", file=sys.stderr)
        return CheckResult("bitxeno/PlumeImpactor", current or "unknown", "error", False, f"check failed ({err})"), None

    if not plume_tag:
        print("warning: could not find latest PlumeImpactor release", file=sys.stderr)
        return CheckResult("bitxeno/PlumeImpactor", current or "unknown", "unknown", False, "no release found"), None

    if not current or current == plume_tag:
        print(f"PlumeImpactor up to date: {current or 'unknown'}")
        return CheckResult("bitxeno/PlumeImpactor", current or "unknown", plume_tag, False, "up to date"), None

    token_pat = _bounded_token_pattern(current)
    updated = False
    for rel in (
        "Dockerfile",
        "setup.sh",
        "setup.ps1",
        "README.md",
        ".github/workflows/native-release.yml",
        ".github/workflows/ci.yml",
    ):
        updated |= replace_in_file(rel, token_pat, plume_tag, current, plume_tag, root=root, dry_run=dry_run)

    status = "would update" if (updated and dry_run) else ("updated" if updated else "no file changes")
    label = f"PlumeImpactor {current}->{plume_tag}" if updated else None
    return CheckResult("bitxeno/PlumeImpactor", current, plume_tag, updated, status), label


def check_appleseum(root: pathlib.Path, *, dry_run: bool) -> tuple[CheckResult, str | None]:
    dockerfile_path = root / "Dockerfile"
    dockerfile = dockerfile_path.read_text(encoding="utf-8") if dockerfile_path.is_file() else ""
    m = re.search(r"ARG APPLESEUM_REF=([0-9a-fA-F]{7,40})", dockerfile)
    current = m.group(1) if m else ""

    try:
        latest_sha = latest_appleseum_sha()
    except (urllib.error.URLError, TimeoutError, OSError, json.JSONDecodeError, ValueError, KeyError) as err:
        print(f"warning: failed to check hyperion-cs/appleseum: {err}", file=sys.stderr)
        return CheckResult("hyperion-cs/appleseum", current[:7] or "unknown", "error", False, f"check failed ({err})"), None

    if not latest_sha:
        print("warning: could not find latest appleseum commit for applekit/", file=sys.stderr)
        return CheckResult("hyperion-cs/appleseum", current[:7] or "unknown", "unknown", False, "no commit found"), None

    if not current or current.lower() == latest_sha.lower():
        print(f"appleseum up to date: {current[:7] or 'unknown'}")
        return CheckResult("hyperion-cs/appleseum", current[:7] or "unknown", latest_sha[:7], False, "up to date"), None

    hex_pat = _bounded_hex_pattern(current)
    updated = False
    for rel in (
        "Dockerfile",
        "Dockerfile.anisette",
        "setup.sh",
        "setup.ps1",
        ".github/workflows/native-release.yml",
        ".github/workflows/ci.yml",
    ):
        updated |= replace_in_file(rel, hex_pat, latest_sha, current[:7], latest_sha[:7], root=root, dry_run=dry_run)

    status = "would update" if (updated and dry_run) else ("updated" if updated else "no file changes")
    label = f"appleseum {current[:7]}->{latest_sha[:7]}" if updated else None
    return CheckResult("hyperion-cs/appleseum", current[:7], latest_sha[:7], updated, status), label


def check_alpine_base(root: pathlib.Path, *, dry_run: bool) -> tuple[CheckResult, str | None]:
    anisette_path = root / "Dockerfile.anisette"
    anisette = anisette_path.read_text(encoding="utf-8") if anisette_path.is_file() else ""
    m = re.search(r"FROM alpine:(3\.\d+)\b", anisette)
    current = m.group(1) if m else ""

    try:
        latest = latest_alpine_3x_tag()
    except (urllib.error.URLError, TimeoutError, OSError, json.JSONDecodeError, ValueError, KeyError) as err:
        print(f"warning: failed to check Docker Hub library/alpine tags: {err}", file=sys.stderr)
        return CheckResult("docker:alpine", current or "unknown", "error", False, f"check failed ({err})"), None

    if not latest:
        print("warning: could not find latest alpine 3.x tag on Docker Hub", file=sys.stderr)
        return CheckResult("docker:alpine", current or "unknown", "unknown", False, "no 3.x tag found"), None

    if not current:
        return CheckResult("docker:alpine", "unknown", latest, False, "no alpine pin found"), None

    cur_minor = int(current.split(".")[1])
    lat_minor = int(latest.split(".")[1])
    if lat_minor <= cur_minor:
        print(f"alpine base up to date: {current} (latest: {latest})")
        return CheckResult("docker:alpine", current, latest, False, "up to date"), None

    updated = replace_in_file(
        "Dockerfile.anisette",
        r"(FROM alpine:)3\.\d+\b",
        r"\g<1>" + latest,
        current,
        latest,
        root=root,
        dry_run=dry_run,
    )
    status = "would update" if (updated and dry_run) else ("updated" if updated else "no file changes")
    label = f"alpine {current}->{latest}" if updated else None
    return CheckResult("docker:alpine", current, latest, updated, status), label


def check_node_base(root: pathlib.Path, *, dry_run: bool) -> tuple[CheckResult, str | None]:
    dockerfile_path = root / "Dockerfile"
    dockerfile = dockerfile_path.read_text(encoding="utf-8") if dockerfile_path.is_file() else ""
    m = re.search(r"FROM node:(\d+)-alpine\b", dockerfile)
    current_major = int(m.group(1)) if m else None
    current_label = f"{current_major}-alpine" if current_major is not None else "unknown"

    try:
        latest_major = latest_node_active_lts_major()
    except (urllib.error.URLError, TimeoutError, OSError, json.JSONDecodeError, ValueError, KeyError) as err:
        print(f"warning: failed to check nodejs.org Active LTS: {err}", file=sys.stderr)
        return CheckResult("docker:node", current_label, "error", False, f"check failed ({err})"), None

    if latest_major is None:
        print("warning: could not determine latest Node.js Active LTS major version", file=sys.stderr)
        return CheckResult("docker:node", current_label, "unknown", False, "no Active LTS found"), None

    latest_label = f"{latest_major}-alpine"
    if current_major is None:
        return CheckResult("docker:node", "unknown", latest_label, False, "no node pin found"), None

    if latest_major <= current_major:
        print(f"node base up to date: {current_label} (latest LTS: {latest_label})")
        return CheckResult("docker:node", current_label, latest_label, False, "up to date"), None

    exists = docker_hub_tag_exists("library/node", latest_label)
    if exists is not True:
        reason = (
            "waiting for Docker Hub image"
            if exists is False
            else "Docker Hub tag verification unavailable"
        )
        print(f"skipping node {current_label} -> {latest_label}: {reason}", file=sys.stderr)
        return CheckResult("docker:node", current_label, latest_label, False, reason), None

    updated = replace_in_file(
        "Dockerfile",
        r"(FROM node:)\d+(-alpine\b)",
        rf"\g<1>{latest_major}\g<2>",
        current_label,
        latest_label,
        root=root,
        dry_run=dry_run,
    )
    status = "would update" if (updated and dry_run) else ("updated" if updated else "no file changes")
    label = f"node {current_major}->{latest_major}" if updated else None
    return CheckResult("docker:node", current_label, latest_label, updated, status), label


def write_github_output(changed: bool, next_tag: str, changes_summary: str) -> None:
    output_path = os.environ.get("GITHUB_OUTPUT")
    if not output_path:
        return
    sanitized_summary = " ".join(changes_summary.splitlines()).strip()
    with open(output_path, "a", encoding="utf-8") as fh:
        fh.write(f"changed={'true' if changed else 'false'}\n")
        fh.write(f"next_tag={next_tag}\n")
        fh.write(f"changes_summary={sanitized_summary}\n")


def write_step_summary(
    results: list[CheckResult],
    *,
    changed: bool,
    next_tag: str,
    changes_summary: str,
    dry_run: bool,
) -> None:
    summary_path = os.environ.get("GITHUB_STEP_SUMMARY")
    if not summary_path:
        return
    with open(summary_path, "a", encoding="utf-8") as fh:
        fh.write("### Upstream Dependency Check\n\n")
        fh.write("| Dependency | Current | Latest | Status |\n")
        fh.write("|---|---|---|---|\n")
        for res in results:
            fh.write(f"| `{res.name}` | `{res.current}` | `{res.latest}` | {res.status} |\n")
        fh.write("\n")
        fh.write(f"- **Pins changed:** `{str(changed).lower()}`\n")
        if dry_run:
            fh.write("- **Mode:** `check-only (dry-run)`\n")
        if next_tag:
            fh.write(f"- **Next release tag:** `{next_tag}`\n")
        if changes_summary:
            fh.write(f"- **Changes summary:** `{changes_summary}`\n")
        fh.write("\n")


def run(
    *,
    root: pathlib.Path = ROOT,
    bump_version: bool = False,
    check_only: bool = False,
    git_tags: list[str] | None = None,
) -> dict[str, object]:
    results: list[CheckResult] = []
    change_labels: list[str] = []

    for checker in (
        check_atvloadly,
        check_plume_impactor,
        check_appleseum,
        check_alpine_base,
        check_node_base,
    ):
        res, label = checker(root, dry_run=check_only)
        results.append(res)
        if label:
            change_labels.append(label)

    changed = any(res.updated for res in results)
    changes_summary = ", ".join(change_labels)
    next_tag = ""

    if changed and bump_version:
        computed = compute_next_patch_version(root, git_tags=git_tags)
        if computed:
            next_tag = computed
            current_patch = read_dockerfile_patch_version(root) or "unknown"
            replace_in_file(
                "Dockerfile",
                r"(ARG PATCH_VERSION=)v\d+\.\d+\.\d+\b",
                r"\g<1>" + next_tag,
                current_patch,
                next_tag,
                root=root,
                dry_run=check_only,
            )

    write_github_output(changed, next_tag, changes_summary)
    write_step_summary(
        results,
        changed=changed,
        next_tag=next_tag,
        changes_summary=changes_summary,
        dry_run=check_only,
    )
    return {
        "changed": changed,
        "next_tag": next_tag,
        "changes_summary": changes_summary,
        "results": results,
    }


def parse_args(argv: list[str] | None = None) -> argparse.Namespace:
    parser = argparse.ArgumentParser(
        description="Check upstream releases/dependencies and update version pins."
    )
    parser.add_argument(
        "--bump-version",
        action="store_true",
        help="Bump ARG PATCH_VERSION in Dockerfile to the next patch semver tag when pins change.",
    )
    parser.add_argument(
        "--check-only",
        action="store_true",
        help="Dry-run: report what would change without modifying any files.",
    )
    return parser.parse_args(argv)


def main(argv: list[str] | None = None) -> int:
    args = parse_args(argv)
    run(root=ROOT, bump_version=args.bump_version, check_only=args.check_only)
    return 0


if __name__ == "__main__":
    sys.exit(main())
