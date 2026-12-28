#!/usr/bin/env python3
"""
UI branding & attribution patch for bitxeno/atvloadly (tested on v0.9.6).

Usage:
    python3 patch-ui.py /path/to/atvloadly

Changes applied:
1. Rebrands visible app titles/headers/sidebar/badges from "atvloadly" to
   "avtloadly-patch" while preserving localStorage keys so existing user
   preferences (theme, language) stay intact.
2. Points the top-bar GitHub link to wiizzz786/avtloadly-patch.
3. Adds clear upstream attribution in the About modal and Donate modal
   crediting bitxeno (original creator of atvloadly & PlumeImpactor),
   hyperion-cs/appleseum, and wiizzz786/avtloadly-patch.
4. Updates user-facing "atvloadly" mentions in locales/*.json to "avtloadly-patch"
   without altering URLs or JSON keys.

The script is idempotent: running it again on an already patched tree skips
every change that is already present.
"""
from __future__ import annotations

import json
import pathlib
import re
import sys

ROOT = pathlib.Path(sys.argv[1]) if len(sys.argv) > 1 else pathlib.Path("/src")

applied = 0
skipped = 0


def patch(rel_path: str, replacements: list[tuple[str, str]]) -> None:
    global applied, skipped
    p = ROOT / rel_path
    if not p.is_file():
        raise SystemExit(f"Missing file: {p} (wrong atvloadly version?)")
    s = p.read_text(encoding="utf-8")
    for index, (old, new) in enumerate(replacements, 1):
        if new in s:
            skipped += 1
        elif old in s:
            s = s.replace(old, new, 1)
            applied += 1
        else:
            raise SystemExit(
                f"UI patch target {index} not found in {p}. "
                "Use the tested atvloadly tag (v0.9.6)."
            )
    p.write_text(s, encoding="utf-8")


# 1. HTML page title
patch("web/static/index.html", [
    (
        "<title>atvloadly</title>",
        "<title>avtloadly-patch</title>",
    ),
])

# 2. Top navbar, GitHub link, Donate attribution, and About modal credits
patch("web/static/src/page/layout.vue", [
    (
        '<span class="normal-case text-xl">atvloadly</span>',
        '<span class="normal-case text-xl">avtloadly-patch</span>',
    ),
    (
        '<a href="https://github.com/bitxeno/atvloadly" target="_blank">',
        '<a href="https://github.com/wiizzz786/avtloadly-patch" target="_blank" title="avtloadly-patch on GitHub">',
    ),
    (
'''        <p class="py-4 text-base-content/70">
          {{ $t("donate.desc") }}
        </p>''',
'''        <p class="py-4 text-base-content/70">
          {{ $t("donate.desc") }}
        </p>
        <p class="pb-2 text-xs text-base-content/60">
          Support <strong>bitxeno</strong>, the original creator of atvloadly:
        </p>''',
    ),
    (
'''          <div class="space-y-2">
            <h3 class="font-bold text-3xl tracking-tight">atvloadly</h3>
          </div>
          <div class="grid w-full max-w-md grid-cols-2 gap-3 pt-2">
            <div class="rounded-2xl border border-base-300 bg-base-100/80 px-4 py-3 shadow-sm backdrop-blur">
              <div class="text-xs uppercase tracking-wide text-base-content/50">{{ $t("about.version") }}</div>
              <div class="mt-1 text-lg font-semibold">{{ appVersion }}</div>
            </div>
            <div class="rounded-2xl border border-base-300 bg-base-100/80 px-4 py-3 shadow-sm backdrop-blur">
              <div class="text-xs uppercase tracking-wide text-base-content/50">{{ $t("about.build_date") }}</div>
              <div class="mt-1 text-lg font-semibold">{{ buildDate }}</div>
            </div>
          </div>''',
'''          <div class="space-y-1">
            <h3 class="font-bold text-3xl tracking-tight">avtloadly-patch</h3>
            <p class="text-sm text-base-content/70">
              Originally created by
              <a href="https://github.com/bitxeno/atvloadly" target="_blank" class="link link-primary font-medium">bitxeno</a>
            </p>
          </div>
          <div class="grid w-full max-w-md grid-cols-2 gap-3 pt-2">
            <div class="rounded-2xl border border-base-300 bg-base-100/80 px-4 py-3 shadow-sm backdrop-blur">
              <div class="text-xs uppercase tracking-wide text-base-content/50">{{ $t("about.version") }}</div>
              <div class="mt-1 text-lg font-semibold">{{ appVersion }}</div>
            </div>
            <div class="rounded-2xl border border-base-300 bg-base-100/80 px-4 py-3 shadow-sm backdrop-blur">
              <div class="text-xs uppercase tracking-wide text-base-content/50">{{ $t("about.build_date") }}</div>
              <div class="mt-1 text-lg font-semibold">{{ buildDate }}</div>
            </div>
          </div>
          <div class="w-full max-w-md rounded-2xl border border-base-300 bg-base-100/80 px-4 py-3 text-left text-xs text-base-content/75 space-y-1.5">
            <div>
              <span class="font-semibold">Original app:</span>
              <a href="https://github.com/bitxeno/atvloadly" target="_blank" class="link link-hover">bitxeno/atvloadly</a>
              &amp;
              <a href="https://github.com/bitxeno/PlumeImpactor" target="_blank" class="link link-hover">PlumeImpactor</a>
            </div>
            <div>
              <span class="font-semibold">Patch &amp; Anisette:</span>
              <a href="https://github.com/wiizzz786/avtloadly-patch" target="_blank" class="link link-hover">wiizzz786/avtloadly-patch</a>
            </div>
            <div>
              <span class="font-semibold">ADI &amp; TLS engine:</span>
              <a href="https://github.com/hyperion-cs/appleseum" target="_blank" class="link link-hover">hyperion-cs/appleseum</a>
            </div>
          </div>''',
    ),
])

# 3. Mobile/tablet drawer brand
patch("web/static/src/components/AppSidebar.vue", [
    (
        '<span class="app-sidebar__brand-name">atvloadly</span>',
        '<span class="app-sidebar__brand-name">avtloadly-patch</span>',
    ),
])

# 4. Account certificate badge
patch("web/static/src/page/account/index.vue", [
    (
        ">(atvloadly)</span",
        ">(avtloadly-patch)</span",
    ),
])

# 5. Point built-in release update checker to wiizzz786/avtloadly-patch
patch("internal/release/release.go", [
    (
        'const Repo = "bitxeno/atvloadly"',
        'const Repo = "wiizzz786/avtloadly-patch"',
    ),
    (
        'log.Infof("A new atvloadly release is available: %s (running %s)", info.Latest, info.Current)',
        'log.Infof("A new avtloadly-patch release is available: %s (running %s)", info.Latest, info.Current)',
    ),
])

# 6. Update user-facing "atvloadly" text in locales/*.json (preserve URLs & keys)
URL_RE = re.compile(r"https?://\S+")


def replace_brand_in_text(text: str) -> str:
    parts: list[str] = []
    last = 0
    for m in URL_RE.finditer(text):
        chunk = text[last : m.start()]
        parts.append(re.sub(r"\batvloadly\b(?!-patch)", "avtloadly-patch", chunk))
        parts.append(m.group(0))
        last = m.end()
    parts.append(re.sub(r"\batvloadly\b(?!-patch)", "avtloadly-patch", text[last:]))
    return "".join(parts)


def walk_json(obj):
    if isinstance(obj, dict):
        return {k: walk_json(v) for k, v in obj.items()}
    if isinstance(obj, list):
        return [walk_json(v) for v in obj]
    if isinstance(obj, str):
        return replace_brand_in_text(obj)
    return obj


locales_dir = ROOT / "locales"
if locales_dir.is_dir():
    for loc_file in sorted(locales_dir.glob("*.json")):
        raw = loc_file.read_text(encoding="utf-8")
        data = json.loads(raw)
        updated = walk_json(data)
        new_raw = json.dumps(updated, ensure_ascii=False, indent=4) + "\n"
        if updated != data:
            loc_file.write_text(new_raw, encoding="utf-8")
            applied += 1
        else:
            skipped += 1

print(f"UI patch ready: {applied} change(s) applied, {skipped} already applied.")
