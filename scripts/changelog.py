#!/usr/bin/env python3
"""Changelog entries as one file each, assembled at release (LLL-919).

Every PR that changed CHANGELOG.md's [Unreleased] section edited the same few
lines, so parallel PRs conflicted on almost every merge, and GitHub's merge
button ignores a `merge=union` driver. Instead each change adds its own file
under changelog.d/, which no other PR touches:

    changelog.d/LLL-123.md
    ---
    section: Fixed
    ---

    - What changed, for someone reading the release notes (LLL-123).

The release prep step runs `assemble VERSION`, which writes the entries into
CHANGELOG.md as `## [VERSION] - DATE`, grouped by section, and deletes the
entry files. [Unreleased] stays an empty heading.

    python3 scripts/changelog.py check               # part of `mise run test`
    python3 scripts/changelog.py assemble 1.12.0 --dry-run
    python3 scripts/changelog.py assemble 1.12.0 [--date 2026-12-08]
"""
import argparse
import datetime
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent
ENTRY_DIR = "changelog.d"
# Keep a Changelog's sections, in the order a release lists them.
SECTIONS = ["Added", "Changed", "Deprecated", "Removed", "Fixed", "Security"]
UNRELEASED = "## [Unreleased]"
FRONT = re.compile(r"\A---\n(?P<head>.*?)\n---\n(?P<body>.*)\Z", re.S)


class ChangelogError(Exception):
    pass


def entry_files(root):
    folder = root / ENTRY_DIR
    if not folder.is_dir():
        return []
    files = [p for p in folder.glob("*.md") if p.name != "README.md"]
    return sorted(files, key=natural_key)


def natural_key(path):
    # LLL-99 before LLL-100.
    return [int(part) if part.isdigit() else part for part in re.split(r"(\d+)", path.stem)]


def parse_entry(path):
    """(section, body) for one entry file, or ChangelogError naming the file."""
    text = path.read_text(encoding="utf-8").replace("\r\n", "\n")
    m = FRONT.match(text)
    if not m:
        raise ChangelogError(
            f"{path.name}: must start with front matter, a '---' line, "
            f"'section: <{'|'.join(SECTIONS)}>' and a closing '---' line")
    fields = {}
    for line in m.group("head").splitlines():
        if not line.strip():
            continue
        key, sep, value = line.partition(":")
        if not sep:
            raise ChangelogError(f"{path.name}: front matter line {line!r} is not 'key: value'")
        fields[key.strip()] = value.strip()
    section = fields.get("section", "")
    if section not in SECTIONS:
        raise ChangelogError(
            f"{path.name}: section {section!r} is not one of {', '.join(SECTIONS)}")
    unknown = sorted(set(fields) - {"section"})
    if unknown:
        raise ChangelogError(f"{path.name}: unknown front matter key(s): {', '.join(unknown)}")
    body = m.group("body").strip("\n")
    if not body.strip():
        raise ChangelogError(f"{path.name}: the entry has no text below the front matter")
    if not body.startswith("- "):
        raise ChangelogError(f"{path.name}: the entry must be one or more '- ' list items")
    return section, body


def split_changelog(text):
    """(before and including the [Unreleased] heading, its body, the rest)."""
    start = text.find(UNRELEASED + "\n")
    if start < 0:
        raise ChangelogError(f"CHANGELOG.md has no '{UNRELEASED}' heading")
    head_end = start + len(UNRELEASED) + 1
    nxt = re.compile(r"^## \[", re.M).search(text, head_end)
    end = nxt.start() if nxt else len(text)
    return text[:head_end], text[head_end:end], text[end:]


def unreleased_lines(text):
    _, body, _ = split_changelog(text)
    return [line for line in body.splitlines() if line.strip()]


def check(root):
    """Problems, one string each; empty when the tree is fine."""
    problems = []
    text = (root / "CHANGELOG.md").read_text(encoding="utf-8")
    try:
        lines = unreleased_lines(text)
    except ChangelogError as e:
        return [str(e)]
    if lines:
        problems.append(
            f"CHANGELOG.md has {len(lines)} line(s) under {UNRELEASED}; that section stays "
            f"empty. Put each entry in its own file, {ENTRY_DIR}/<KEY>.md (see "
            f"{ENTRY_DIR}/README.md); the release prep step assembles them. "
            f"First line: {lines[0]!r}")
    for path in entry_files(root):
        try:
            parse_entry(path)
        except ChangelogError as e:
            problems.append(f"{ENTRY_DIR}/{e}")
    return problems


def render(entries):
    """The body of a release section from [(section, body)], in SECTIONS order."""
    parts = []
    for section in SECTIONS:
        bodies = [body for s, body in entries if s == section]
        if bodies:
            parts.append(f"### {section}\n\n" + "\n".join(bodies) + "\n")
    return "\n".join(parts)


def assemble(root, version, date, dry_run=False):
    """Write the entries into CHANGELOG.md as [version] and delete them.

    Returns the new section's text. Refuses, changing nothing, when there are
    no entries, an entry is malformed, [Unreleased] is not empty or the
    version already has a section.
    """
    if not re.fullmatch(r"\d+\.\d+\.\d+", version):
        raise ChangelogError(f"version {version!r} is not MAJOR.MINOR.PATCH")
    path = root / "CHANGELOG.md"
    text = path.read_text(encoding="utf-8")
    if f"## [{version}]" in text:
        raise ChangelogError(f"CHANGELOG.md already has a [{version}] section")
    if unreleased_lines(text):
        raise ChangelogError(
            f"CHANGELOG.md has lines under {UNRELEASED}; move them into {ENTRY_DIR}/ first")
    files = entry_files(root)
    if not files:
        raise ChangelogError(f"no entries in {ENTRY_DIR}/ to assemble")
    entries = [parse_entry(p) for p in files]
    section = f"## [{version}] - {date}\n\n" + render(entries)
    if dry_run:
        return section
    head, _, rest = split_changelog(text)
    path.write_text(head + "\n" + section + "\n" + rest, encoding="utf-8")
    for p in files:
        p.unlink()
    return section


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    parser.add_argument("--root", type=pathlib.Path, default=ROOT, help=argparse.SUPPRESS)
    sub = parser.add_subparsers(dest="command", required=True)
    sub.add_parser("check", help="fail if [Unreleased] has lines or an entry file is malformed")
    asm = sub.add_parser("assemble", help="write the entries into CHANGELOG.md and delete them")
    asm.add_argument("version", help="the release version, such as 1.12.0")
    asm.add_argument("--date", default=datetime.date.today().isoformat(),
                     help="release date, YYYY-MM-DD (default: today)")
    asm.add_argument("--dry-run", action="store_true",
                     help="print the section; change no files")
    args = parser.parse_args(argv)

    if args.command == "check":
        problems = check(args.root)
        for p in problems:
            print(f"changelog: {p}", file=sys.stderr)
        return 1 if problems else 0

    try:
        section = assemble(args.root, args.version, args.date, args.dry_run)
    except ChangelogError as e:
        print(f"changelog: {e}", file=sys.stderr)
        return 1
    sys.stdout.write(section)
    if not args.dry_run:
        print(f"changelog: wrote [{args.version}] to CHANGELOG.md and removed the "
              f"entry files from {ENTRY_DIR}/", file=sys.stderr)
    return 0


if __name__ == "__main__":
    sys.exit(main())
