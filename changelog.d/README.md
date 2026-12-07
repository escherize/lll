# Unreleased changelog entries

Each change that people using lll would notice adds one file here. Do not edit
the `[Unreleased]` section of `CHANGELOG.md`: it stays empty, and
`python3 scripts/changelog.py check` (part of `mise run test`, so of the gate)
fails when it has lines.

One file per entry means two pull requests never edit the same lines, so both
merge from green with GitHub's merge button. Before this, every PR added lines
under `[Unreleased]` and most merges conflicted there (LLL-919).

## Writing an entry

Name the file after the issue: `changelog.d/<KEY>.md`, for example
`changelog.d/LLL-123.md`. If one issue needs entries in two sections, use one
file per section: `LLL-123-fixed.md` and `LLL-123-added.md`. Any name ending
in `.md` works except this README.

```markdown
---
section: Fixed
---

- `lll issue close` releases the claim it closes, so the card no longer reads
  as busy (LLL-123).
```

- `section` is one of `Added`, `Changed`, `Deprecated`, `Removed`, `Fixed`,
  `Security`, as in Keep a Changelog.
- The body is one or more `- ` list items, written for someone reading the
  release notes, ending with the issue key in parentheses. Several items in
  one file stay together, in the order written.

To change an entry before release, edit its file. To drop it, delete the file.

## At release

The release prep step (docs/release-checklist.md, step 6) runs:

```sh
python3 scripts/changelog.py assemble <version> --dry-run   # preview
python3 scripts/changelog.py assemble <version>
```

It writes a `## [<version>] - <date>` section under `[Unreleased]` with the
entries grouped by section, in the order above and by file name within a
section, and deletes the entry files. Commit both in the release prep PR.
