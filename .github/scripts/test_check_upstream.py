#!/usr/bin/env python3
"""Unit tests for .github/scripts/check_upstream.py."""
from __future__ import annotations

import contextlib
import os
import pathlib
import sys
import tempfile
import unittest
from unittest import mock
import urllib.error

SCRIPTS_DIR = pathlib.Path(__file__).resolve().parent
if str(SCRIPTS_DIR) not in sys.path:
    sys.path.insert(0, str(SCRIPTS_DIR))

import check_upstream  # noqa: E402

SAMPLE_DOCKERFILE = """\
FROM golang:alpine AS go-builder
ARG APPLESEUM_REF=c5d2c8456046107ef96c3994c0e83f667aa6f47c

FROM node:24-alpine AS web-builder
ARG ATVLOADLY_REF=v0.9.6

FROM golang:bookworm AS atv-builder
ARG ATVLOADLY_REF=v0.9.6
ARG PATCH_VERSION=v1.2.0

# Keep ubuntu:22.04 pinned
FROM ubuntu:22.04 AS rust-builder
ARG PLUME_REF=v2.7.1-patch.24

FROM bitxeno/atvloadly:v0.9.6
"""

SAMPLE_DOCKERFILE_ANISETTE = """\
FROM golang:alpine AS builder
ARG APPLESEUM_REF=c5d2c8456046107ef96c3994c0e83f667aa6f47c

FROM alpine:3.21
RUN apk add --no-cache ca-certificates tzdata
"""

SAMPLE_SETUP_SH = """\
git -C "${WORK}/appleseum" fetch --depth 1 origin c5d2c8456046107ef96c3994c0e83f667aa6f47c
git clone --depth 1 --branch v2.7.1-patch.24 https://github.com/bitxeno/PlumeImpactor "${WORK}/plume"
"""

SAMPLE_SETUP_PS1 = """\
git -C $appleDir fetch --depth 1 origin c5d2c8456046107ef96c3994c0e83f667aa6f47c
git clone --depth 1 --branch v2.7.1-patch.24 https://github.com/bitxeno/PlumeImpactor $plumeDir
"""

SAMPLE_README = """\
A patched build of bitxeno/atvloadly **v0.9.6** (with bitxeno/PlumeImpactor **v2.7.1-patch.24**).
git clone --depth 1 --branch v2.7.1-patch.24 https://github.com/bitxeno/PlumeImpactor
"""

SAMPLE_PATCH_UI = """\
\"\"\"UI branding & attribution patch for bitxeno/atvloadly (tested on v0.9.6).\"\"\"
MSG = "Use the tested atvloadly tag (v0.9.6)."
"""

SAMPLE_CI_YML = """\
env:
  APPLESEUM_REF: c5d2c8456046107ef96c3994c0e83f667aa6f47c
  ATVLOADLY_REF: v0.9.6
  PLUME_REF: v2.7.1-patch.24
"""

SAMPLE_NATIVE_RELEASE_YML = """\
env:
  APPLESEUM_REF: c5d2c8456046107ef96c3994c0e83f667aa6f47c
  PLUME_REF: v2.7.1-patch.24
"""

OLD_SHA = "c5d2c8456046107ef96c3994c0e83f667aa6f47c"
NEW_SHA = "111122223333444455556666777788889999aaaa"


class CheckUpstreamTestCase(unittest.TestCase):
    def setUp(self) -> None:
        self._tmpdir = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self._tmpdir.name)
        self._write("Dockerfile", SAMPLE_DOCKERFILE)
        self._write("Dockerfile.anisette", SAMPLE_DOCKERFILE_ANISETTE)
        self._write("setup.sh", SAMPLE_SETUP_SH)
        self._write("setup.ps1", SAMPLE_SETUP_PS1)
        self._write("README.md", SAMPLE_README)
        self._write("patch-ui.py", SAMPLE_PATCH_UI)
        self._write(".github/workflows/ci.yml", SAMPLE_CI_YML)
        self._write(".github/workflows/native-release.yml", SAMPLE_NATIVE_RELEASE_YML)

    def tearDown(self) -> None:
        self._tmpdir.cleanup()

    def _write(self, rel: str, content: str) -> None:
        p = self.root / rel
        p.parent.mkdir(parents=True, exist_ok=True)
        p.write_text(content, encoding="utf-8")

    def _read(self, rel: str) -> str:
        return (self.root / rel).read_text(encoding="utf-8")

    def test_semver_bump_from_git_tags(self) -> None:
        next_tag = check_upstream.compute_next_patch_version(
            self.root,
            git_tags=["v1.0.0", "v1.2.4", "v1.2.0", "v1.2.5-rc1", "not-a-tag"],
        )
        self.assertEqual(next_tag, "v1.2.5")

    def test_semver_bump_fallback_to_dockerfile(self) -> None:
        next_tag = check_upstream.compute_next_patch_version(self.root, git_tags=[])
        self.assertEqual(next_tag, "v1.2.1")

    def test_atvloadly_docker_hub_guard_blocks_bump_when_tag_missing(self) -> None:
        with contextlib.ExitStack() as stack:
            stack.enter_context(
                mock.patch.object(
                    check_upstream,
                    "latest_tag",
                    side_effect=lambda r: "v0.9.7" if r == "bitxeno/atvloadly" else "v2.7.1-patch.24",
                )
            )
            stack.enter_context(mock.patch.object(check_upstream, "docker_hub_tag_exists", return_value=False))
            stack.enter_context(mock.patch.object(check_upstream, "latest_appleseum_sha", return_value=OLD_SHA))
            stack.enter_context(mock.patch.object(check_upstream, "latest_alpine_3x_tag", return_value="3.21"))
            stack.enter_context(mock.patch.object(check_upstream, "latest_node_active_lts_major", return_value=24))
            res = check_upstream.run(root=self.root, bump_version=True, git_tags=["v1.2.0"])

        self.assertFalse(res["changed"])
        self.assertEqual(res["next_tag"], "")
        self.assertIn("FROM bitxeno/atvloadly:v0.9.6", self._read("Dockerfile"))
        self.assertIn("ARG PATCH_VERSION=v1.2.0", self._read("Dockerfile"))

    def test_atvloadly_updates_all_files_when_docker_hub_tag_exists(self) -> None:
        with contextlib.ExitStack() as stack:
            stack.enter_context(
                mock.patch.object(
                    check_upstream,
                    "latest_tag",
                    side_effect=lambda r: "v0.9.7" if r == "bitxeno/atvloadly" else "v2.7.1-patch.24",
                )
            )
            stack.enter_context(mock.patch.object(check_upstream, "docker_hub_tag_exists", return_value=True))
            stack.enter_context(mock.patch.object(check_upstream, "latest_appleseum_sha", return_value=OLD_SHA))
            stack.enter_context(mock.patch.object(check_upstream, "latest_alpine_3x_tag", return_value="3.21"))
            stack.enter_context(mock.patch.object(check_upstream, "latest_node_active_lts_major", return_value=24))
            res = check_upstream.run(root=self.root, bump_version=True, git_tags=["v1.2.0"])

        self.assertTrue(res["changed"])
        self.assertEqual(res["next_tag"], "v1.2.1")
        self.assertEqual(res["changes_summary"], "atvloadly v0.9.6->v0.9.7")

        dockerfile = self._read("Dockerfile")
        self.assertIn("FROM bitxeno/atvloadly:v0.9.7", dockerfile)
        self.assertEqual(dockerfile.count("ARG ATVLOADLY_REF=v0.9.7"), 2)
        self.assertIn("ARG PATCH_VERSION=v1.2.1", dockerfile)
        self.assertIn("FROM ubuntu:22.04 AS rust-builder", dockerfile)
        self.assertIn("ATVLOADLY_REF: v0.9.7", self._read(".github/workflows/ci.yml"))
        self.assertIn("**v0.9.7**", self._read("README.md"))
        self.assertIn("tested on v0.9.7", self._read("patch-ui.py"))
        self.assertIn("tag (v0.9.7)", self._read("patch-ui.py"))

    def test_plume_impactor_and_appleseum_update_all_files(self) -> None:
        def fake_latest_tag(repo: str) -> str:
            if repo == "bitxeno/atvloadly":
                return "v0.9.6"
            if repo == "bitxeno/PlumeImpactor":
                return "v2.7.1-patch.25"
            raise AssertionError(repo)

        with contextlib.ExitStack() as stack:
            stack.enter_context(mock.patch.object(check_upstream, "latest_tag", side_effect=fake_latest_tag))
            stack.enter_context(mock.patch.object(check_upstream, "latest_appleseum_sha", return_value=NEW_SHA))
            stack.enter_context(mock.patch.object(check_upstream, "latest_alpine_3x_tag", return_value="3.21"))
            stack.enter_context(mock.patch.object(check_upstream, "latest_node_active_lts_major", return_value=24))
            res = check_upstream.run(root=self.root, bump_version=True, git_tags=["v1.2.0"])

        self.assertTrue(res["changed"])
        self.assertEqual(res["next_tag"], "v1.2.1")
        self.assertIn("PlumeImpactor v2.7.1-patch.24->v2.7.1-patch.25", str(res["changes_summary"]))
        self.assertIn(f"appleseum {OLD_SHA[:7]}->{NEW_SHA[:7]}", str(res["changes_summary"]))

        for rel in (
            "Dockerfile",
            "setup.sh",
            "setup.ps1",
            "README.md",
            ".github/workflows/native-release.yml",
            ".github/workflows/ci.yml",
        ):
            content = self._read(rel)
            self.assertIn("v2.7.1-patch.25", content, rel)
            self.assertNotIn("v2.7.1-patch.24", content, rel)

        for rel in (
            "Dockerfile",
            "Dockerfile.anisette",
            "setup.sh",
            "setup.ps1",
            ".github/workflows/native-release.yml",
            ".github/workflows/ci.yml",
        ):
            content = self._read(rel)
            self.assertIn(NEW_SHA, content, rel)
            self.assertNotIn(OLD_SHA, content, rel)

    def test_alpine_and_node_lts_updates_and_parsing(self) -> None:
        fake_alpine_payload = {
            "results": [
                {"name": "latest"},
                {"name": "edge"},
                {"name": "3.20"},
                {"name": "3.21.3"},
                {"name": "3.22"},
                {"name": "3.22.0"},
                {"name": "4.0"},
            ],
            "next": None,
        }
        fake_node_payload = [
            {"version": "v27.0.0", "lts": False},
            {"version": "v26.1.0", "lts": "NextLTS"},
            {"version": "v25.4.0", "lts": "InvalidOdd"},
            {"version": "v24.3.0", "lts": "Krypton"},
        ]

        def fake_http_get_json(url: str, *, github: bool = False):
            if "library/alpine/tags" in url:
                return fake_alpine_payload
            if "nodejs.org/dist/index.json" in url:
                return fake_node_payload
            raise AssertionError(f"unexpected url: {url}")

        with contextlib.ExitStack() as stack:
            stack.enter_context(mock.patch.object(check_upstream, "http_get_json", side_effect=fake_http_get_json))
            stack.enter_context(
                mock.patch.object(
                    check_upstream,
                    "latest_tag",
                    side_effect=lambda r: "v0.9.6" if r == "bitxeno/atvloadly" else "v2.7.1-patch.24",
                )
            )
            stack.enter_context(mock.patch.object(check_upstream, "latest_appleseum_sha", return_value=OLD_SHA))
            mock_exists = stack.enter_context(
                mock.patch.object(check_upstream, "docker_hub_tag_exists", return_value=True)
            )
            res = check_upstream.run(root=self.root, bump_version=True, git_tags=["v1.2.0"])

        self.assertTrue(res["changed"])
        self.assertIn("alpine 3.21->3.22", str(res["changes_summary"]))
        self.assertIn("node 24->26", str(res["changes_summary"]))
        mock_exists.assert_called_once_with("library/node", "26-alpine")
        self.assertIn("FROM alpine:3.22", self._read("Dockerfile.anisette"))
        self.assertIn("FROM node:26-alpine AS web-builder", self._read("Dockerfile"))
        self.assertIn("FROM ubuntu:22.04 AS rust-builder", self._read("Dockerfile"))

    def test_alpine_and_node_never_downgrade(self) -> None:
        with contextlib.ExitStack() as stack:
            stack.enter_context(
                mock.patch.object(
                    check_upstream,
                    "latest_tag",
                    side_effect=lambda r: "v0.9.6" if r == "bitxeno/atvloadly" else "v2.7.1-patch.24",
                )
            )
            stack.enter_context(mock.patch.object(check_upstream, "latest_appleseum_sha", return_value=OLD_SHA))
            stack.enter_context(mock.patch.object(check_upstream, "latest_alpine_3x_tag", return_value="3.20"))
            stack.enter_context(mock.patch.object(check_upstream, "latest_node_active_lts_major", return_value=22))
            res = check_upstream.run(root=self.root, bump_version=True, git_tags=["v1.2.0"])

        self.assertFalse(res["changed"])
        self.assertIn("FROM alpine:3.21", self._read("Dockerfile.anisette"))
        self.assertIn("FROM node:24-alpine AS web-builder", self._read("Dockerfile"))

    def test_check_only_does_not_modify_files_and_writes_outputs(self) -> None:
        gh_out = self.root / "github_output.txt"
        gh_sum = self.root / "github_summary.md"

        with contextlib.ExitStack() as stack:
            stack.enter_context(
                mock.patch.dict(os.environ, {"GITHUB_OUTPUT": str(gh_out), "GITHUB_STEP_SUMMARY": str(gh_sum)})
            )
            stack.enter_context(
                mock.patch.object(
                    check_upstream,
                    "latest_tag",
                    side_effect=lambda r: "v0.9.7" if r == "bitxeno/atvloadly" else "v2.7.1-patch.24",
                )
            )
            stack.enter_context(mock.patch.object(check_upstream, "docker_hub_tag_exists", return_value=True))
            stack.enter_context(mock.patch.object(check_upstream, "latest_appleseum_sha", return_value=OLD_SHA))
            stack.enter_context(mock.patch.object(check_upstream, "latest_alpine_3x_tag", return_value="3.21"))
            stack.enter_context(mock.patch.object(check_upstream, "latest_node_active_lts_major", return_value=24))
            res = check_upstream.run(root=self.root, bump_version=True, check_only=True, git_tags=["v1.2.0"])

        self.assertTrue(res["changed"])
        self.assertEqual(res["next_tag"], "v1.2.1")
        self.assertEqual(self._read("Dockerfile"), SAMPLE_DOCKERFILE)
        self.assertEqual(self._read("README.md"), SAMPLE_README)

        out_text = gh_out.read_text(encoding="utf-8")
        self.assertIn("changed=true\n", out_text)
        self.assertIn("next_tag=v1.2.1\n", out_text)
        self.assertIn("changes_summary=atvloadly v0.9.6->v0.9.7\n", out_text)

        sum_text = gh_sum.read_text(encoding="utf-8")
        self.assertIn("### Upstream Dependency Check", sum_text)
        self.assertIn("bitxeno/atvloadly", sum_text)
        self.assertIn("check-only", sum_text)

    def test_idempotency_second_run_makes_no_changes(self) -> None:
        with contextlib.ExitStack() as stack:
            stack.enter_context(
                mock.patch.object(
                    check_upstream,
                    "latest_tag",
                    side_effect=lambda r: "v0.9.7" if r == "bitxeno/atvloadly" else "v2.7.1-patch.25",
                )
            )
            stack.enter_context(mock.patch.object(check_upstream, "docker_hub_tag_exists", return_value=True))
            stack.enter_context(mock.patch.object(check_upstream, "latest_appleseum_sha", return_value=NEW_SHA))
            stack.enter_context(mock.patch.object(check_upstream, "latest_alpine_3x_tag", return_value="3.22"))
            stack.enter_context(mock.patch.object(check_upstream, "latest_node_active_lts_major", return_value=26))

            first = check_upstream.run(root=self.root, bump_version=True, git_tags=["v1.2.0"])
            self.assertTrue(first["changed"])
            self.assertEqual(first["next_tag"], "v1.2.1")
            snapshot_dockerfile = self._read("Dockerfile")

            second = check_upstream.run(root=self.root, bump_version=True, git_tags=["v1.2.0", "v1.2.1"])
            self.assertFalse(second["changed"])
            self.assertEqual(second["next_tag"], "")
            self.assertEqual(second["changes_summary"], "")
            self.assertEqual(self._read("Dockerfile"), snapshot_dockerfile)

    def test_resilience_when_optional_network_checks_fail(self) -> None:
        with contextlib.ExitStack() as stack:
            stack.enter_context(
                mock.patch.object(
                    check_upstream,
                    "latest_tag",
                    side_effect=lambda r: "v0.9.6" if r == "bitxeno/atvloadly" else "v2.7.1-patch.25",
                )
            )
            stack.enter_context(
                mock.patch.object(check_upstream, "latest_appleseum_sha", side_effect=urllib.error.URLError("timeout"))
            )
            stack.enter_context(
                mock.patch.object(check_upstream, "latest_alpine_3x_tag", side_effect=TimeoutError("docker hub timeout"))
            )
            stack.enter_context(
                mock.patch.object(
                    check_upstream, "latest_node_active_lts_major", side_effect=urllib.error.URLError("nodejs down")
                )
            )
            res = check_upstream.run(root=self.root, bump_version=True, git_tags=["v1.2.0"])

        self.assertTrue(res["changed"])
        self.assertEqual(res["next_tag"], "v1.2.1")
        self.assertEqual(res["changes_summary"], "PlumeImpactor v2.7.1-patch.24->v2.7.1-patch.25")
        self.assertIn("ARG PLUME_REF=v2.7.1-patch.25", self._read("Dockerfile"))


if __name__ == "__main__":
    unittest.main()
