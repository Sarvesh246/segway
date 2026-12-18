#!/usr/bin/env python3
"""Build a self-contained Markdown audit bundle directly from disk."""

from __future__ import annotations

import argparse
import fnmatch
import pathlib
import subprocess
import sys
from datetime import datetime, timezone

ROOT = pathlib.Path(__file__).resolve().parent.parent
MAX_LINES_WARNING = 350

EXCLUDED_DIRS = {
    ".git",
    ".venv",
    ".phase0-private",
    ".upstream",
    ".claude",
    ".claude-flow",
    ".ruff_cache",
    ".skipper",
    "DerivedData",
    "build",
    "__pycache__",
    "audits",
}

EXCLUDED_EXTS = {
    ".geojson",
    ".env",
    ".png",
    ".jpg",
    ".jpeg",
    ".gif",
    ".ico",
    ".pdf",
    ".ipa",
    ".p12",
    ".mobileprovision",
    ".sqlite",
    ".db",
    ".pyc",
    ".plist",
    ".zip",
}

EXCLUDED_NAME_PATTERNS = (
    ".env",
    ".env.*",
    "*creds*",
    "snapshot_*.json",
    "*session*.json",
)


def is_excluded(path: pathlib.Path) -> bool:
    """Return True if path matches any strict safety or binary exclusion."""
    rel_parts = path.relative_to(ROOT).parts
    if any(part in EXCLUDED_DIRS for part in rel_parts):
        return True
    if path.suffix.lower() in EXCLUDED_EXTS:
        return True
    name_lower = path.name.lower()
    return any(fnmatch.fnmatch(name_lower, pat) for pat in EXCLUDED_NAME_PATTERNS)


def fence_for(text: str, lang: str) -> str:
    """Return a backtick fence longer than any backtick run in text."""
    longest = 3
    run = 0
    for ch in text:
        if ch == "`":
            run += 1
            if run >= longest:
                longest = run + 1
        else:
            run = 0
    fence = "`" * longest
    return f"{fence}{lang}\n{text.rstrip()}\n{fence}"


def read_utf8(path: pathlib.Path) -> str:
    return path.read_text(encoding="utf-8")


def number_lines(text: str) -> str:
    lines = text.splitlines()
    return "\n".join(f"{idx:03d} | {line}" for idx, line in enumerate(lines, start=1))


def collect_config_files(include_all: bool) -> list[pathlib.Path]:
    candidates = [
        ROOT / "AGENTS.md",
        ROOT / "PROJECT_STATE.md",
        ROOT / "project.yml",
        ROOT / "docs" / "DECISIONS.md",
        ROOT / "docs" / "contracts" / "PHASE1_CONTRACT.md",
    ]
    if include_all:
        candidates.append(ROOT / "docs" / "IMPLEMENTATION_PLAN.md")
    return [p for p in candidates if p.is_file() and not is_excluded(p)]


def collect_swift_files(include_all: bool) -> list[pathlib.Path]:
    seen: set[pathlib.Path] = set()
    ordered: list[pathlib.Path] = []

    def add(path: pathlib.Path) -> None:
        if path.is_file() and not is_excluded(path) and path not in seen:
            seen.add(path)
            ordered.append(path)

    if include_all:
        for base in (ROOT / "E3Cockpit", ROOT / "E3CockpitTests"):
            if base.is_dir():
                for path in sorted(base.rglob("*.swift")):
                    add(path)
        return ordered

    for folder in ("App", "BLE", "Services"):
        d = ROOT / "E3Cockpit" / folder
        if d.is_dir():
            for path in sorted(d.glob("*.swift")):
                add(path)

    for model_name in (
        "DataProvenance.swift",
        "ScooterTelemetry.swift",
        "UIContracts.swift",
    ):
        add(ROOT / "E3Cockpit" / "Models" / model_name)

    views_dir = ROOT / "E3Cockpit" / "Views"
    for view_name in (
        "RegisterLabView.swift",
        "CredentialImportSheet.swift",
        "ParkedDashboardView.swift",
    ):
        add(views_dir / view_name)
    if views_dir.is_dir():
        for path in sorted(views_dir.glob("Parked*.swift")):
            add(path)

    return ordered


def run_preflight() -> str | None:
    script = ROOT / "scripts" / "preflight_check.py"
    if not script.is_file():
        return None
    proc = subprocess.run(
        [sys.executable, str(script)],
        cwd=ROOT,
        capture_output=True,
        text=True,
        check=False,
    )
    out = (proc.stdout + proc.stderr).strip()
    return f"$ python scripts/preflight_check.py (exit {proc.returncode})\n{out}"


def lang_for(path: pathlib.Path) -> str:
    ext = path.suffix.lower()
    if ext == ".swift":
        return "swift"
    if ext in {".yml", ".yaml"}:
        return "yaml"
    if ext == ".md":
        return "markdown"
    return ""


def build_bundle(include_all: bool, out_path: pathlib.Path) -> tuple[int, int, int]:
    config_files = collect_config_files(include_all)
    swift_files = collect_swift_files(include_all)
    all_entries: list[tuple[str, pathlib.Path, str, int]] = []

    for section, paths in (("Rules & Config", config_files), ("Swift Codebase", swift_files)):
        for path in paths:
            text = read_utf8(path)
            line_count = len(text.splitlines())
            all_entries.append((section, path, text, line_count))

    total_files = len(all_entries)
    total_lines = sum(entry[3] for entry in all_entries)
    timestamp = datetime.now(timezone.utc).strftime("%Y-%m-%d %H:%M:%S UTC")
    title = "E3Cockpit Full Audit Bundle" if include_all else "E3Cockpit Milestone 1 Audit Bundle"

    parts: list[str] = [
        f"# {title}\n",
        f"- **Generated:** {timestamp}",
        f"- **Scope:** {'All Swift targets (`--all`)' if include_all else 'Milestone 1 (App, BLE, Services, Core Models, M1 Views)'}",
        f"- **Total Files:** {total_files}",
        f"- **Total Lines:** {total_lines}\n",
        "## 1. Header & Line-Count Index Table\n",
        "| # | Relative Path | Section | Lines | Flag |",
        "|---:|---|---|---:|---|",
    ]

    for idx, (section, path, _, line_count) in enumerate(all_entries, start=1):
        rel = path.relative_to(ROOT).as_posix()
        flag = f">{MAX_LINES_WARNING}" if line_count > MAX_LINES_WARNING else "OK"
        parts.append(f"| {idx} | `{rel}` | {section} | {line_count} | {flag} |")

    preflight_output = run_preflight()
    parts.append("\n### Preflight Check\n")
    if preflight_output is not None:
        parts.append(fence_for(preflight_output, "text"))
    else:
        parts.append("_`scripts/preflight_check.py` not found._")

    parts.append("\n## 2. Project Rules & Target Config\n")
    for section, path, text, line_count in all_entries:
        if section != "Rules & Config":
            continue
        rel = path.relative_to(ROOT).as_posix()
        parts.append(f"### `{rel}` ({line_count} lines)\n")
        parts.append(fence_for(text, lang_for(path)) + "\n")

    parts.append(
        "## 3. "
        + ("Full Swift Codebase\n" if include_all else "Milestone 1 Swift Codebase\n")
    )
    for section, path, text, line_count in all_entries:
        if section != "Swift Codebase":
            continue
        rel = path.relative_to(ROOT).as_posix()
        flag = f" **[>{MAX_LINES_WARNING}]**" if line_count > MAX_LINES_WARNING else ""
        parts.append(f"### `{rel}` ({line_count} lines){flag}\n")
        parts.append(fence_for(number_lines(text), "swift") + "\n")

    out_path.parent.mkdir(parents=True, exist_ok=True)
    rendered = "\n".join(parts).rstrip() + "\n"
    out_path.write_text(rendered, encoding="utf-8")
    size_bytes = out_path.stat().st_size
    return total_files, total_lines, size_bytes


def main() -> int:
    parser = argparse.ArgumentParser(description="Build E3Cockpit Markdown audit bundle.")
    parser.add_argument(
        "--all",
        action="store_true",
        help="Include all Swift files across E3Cockpit/ (and E3CockpitTests/ if present).",
    )
    parser.add_argument(
        "--out",
        type=pathlib.Path,
        default=None,
        help="Output Markdown path (default: audits/milestone1_audit_bundle.md, or audits/final_audit_bundle.md with --all).",
    )
    args = parser.parse_args()
    out_path = args.out
    if out_path is None:
        out_path = pathlib.Path(
            "audits/final_audit_bundle.md" if args.all else "audits/milestone1_audit_bundle.md"
        )
    if not out_path.is_absolute():
        out_path = ROOT / out_path

    total_files, total_lines, size_bytes = build_bundle(args.all, out_path)
    rel_out = out_path.relative_to(ROOT).as_posix()
    print(
        f"Wrote {rel_out}: {total_files} files, {total_lines} lines, {size_bytes / 1024:.2f} KB ({size_bytes} bytes)"
    )
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
