"""scripts/changelog.py: entry files, the gate check and the release assemble
step (LLL-919)."""
import contextlib
import io
import pathlib
import sys
import tempfile
import unittest

sys.path.insert(0, str(pathlib.Path(__file__).resolve().parent))
import changelog  # noqa: E402

HISTORY = """## [1.0.0] - 2026-01-01

### Added

- The first release (LLL-1).
"""
HEAD = """# Changelog

Intro.

## [Unreleased]

"""


def entry(section, *items):
    return f"---\nsection: {section}\n---\n\n" + "\n".join(items) + "\n"


class Tree:
    def __init__(self, changelog_text=HEAD + HISTORY, entries=None):
        self._tmp = tempfile.TemporaryDirectory()
        self.root = pathlib.Path(self._tmp.name)
        (self.root / "CHANGELOG.md").write_text(changelog_text)
        folder = self.root / changelog.ENTRY_DIR
        folder.mkdir()
        (folder / "README.md").write_text("# not an entry\n")
        for name, text in (entries or {}).items():
            (folder / name).write_text(text)

    def text(self):
        return (self.root / "CHANGELOG.md").read_text()

    def entries(self):
        return sorted(p.name for p in (self.root / changelog.ENTRY_DIR).iterdir())

    def close(self):
        self._tmp.cleanup()


class ChangelogTest(unittest.TestCase):
    def tree(self, *args, **kwargs):
        t = Tree(*args, **kwargs)
        self.addCleanup(t.close)
        return t

    def test_the_repository_passes_the_check(self):
        self.assertEqual(changelog.check(changelog.ROOT), [])

    def test_check_fails_on_a_line_added_under_unreleased_and_names_the_folder(self):
        t = self.tree(HEAD + "### Fixed\n\n- Something (LLL-5).\n\n" + HISTORY)
        problems = changelog.check(t.root)
        self.assertEqual(len(problems), 1)
        self.assertIn("under ## [Unreleased]", problems[0])
        self.assertIn("changelog.d/<KEY>.md", problems[0])
        err = io.StringIO()
        with contextlib.redirect_stderr(err):
            self.assertEqual(changelog.main(["--root", str(t.root), "check"]), 1)
        self.assertIn("changelog.d/", err.getvalue())

    def test_check_passes_an_empty_unreleased_and_good_entries(self):
        t = self.tree(entries={"LLL-5.md": entry("Fixed", "- A fix (LLL-5).")})
        self.assertEqual(changelog.check(t.root), [])
        self.assertEqual(changelog.main(["--root", str(t.root), "check"]), 0)

    def test_check_rejects_malformed_entries(self):
        cases = {
            "no front matter": "- A fix (LLL-5).\n",
            "is not one of": entry("Fixes", "- A fix (LLL-5)."),
            "unknown front matter": "---\nsection: Fixed\nkind: bug\n---\n\n- x\n",
            "no text": entry("Fixed"),
            "list items": entry("Fixed", "A fix with no bullet."),
        }
        for want, text in cases.items():
            with self.subTest(want):
                t = self.tree(entries={"LLL-5.md": text})
                problems = changelog.check(t.root)
                self.assertEqual(len(problems), 1, problems)
                self.assertIn("LLL-5.md", problems[0])
                self.assertIn(want.split()[-1], problems[0])

    def test_assemble_groups_by_section_in_order_and_deletes_the_entries(self):
        t = self.tree(entries={
            "LLL-100.md": entry("Fixed", "- Fix one hundred (LLL-100)."),
            "LLL-99.md": entry("Fixed", "- Fix ninety-nine (LLL-99)."),
            "LLL-7.md": entry("Added", "- Add seven,\n  two lines (LLL-7).", "- And more (LLL-7)."),
            "LLL-8.md": entry("Security", "- Secure eight (LLL-8)."),
        })
        changelog.assemble(t.root, "1.1.0", "2026-02-02")
        self.assertEqual(t.text(), HEAD + """## [1.1.0] - 2026-02-02

### Added

- Add seven,
  two lines (LLL-7).
- And more (LLL-7).

### Fixed

- Fix ninety-nine (LLL-99).
- Fix one hundred (LLL-100).

### Security

- Secure eight (LLL-8).

""" + HISTORY)
        self.assertEqual(t.entries(), ["README.md"])
        # The result is itself a clean tree: [Unreleased] is empty again.
        self.assertEqual(changelog.check(t.root), [])

    def test_assemble_leaves_existing_history_byte_for_byte(self):
        t = self.tree(entries={"LLL-5.md": entry("Changed", "- Change (LLL-5).")})
        changelog.assemble(t.root, "1.1.0", "2026-02-02")
        self.assertTrue(t.text().endswith(HISTORY))
        self.assertTrue(t.text().startswith(HEAD))

    def test_dry_run_changes_nothing(self):
        t = self.tree(entries={"LLL-5.md": entry("Changed", "- Change (LLL-5).")})
        before = t.text()
        section = changelog.assemble(t.root, "1.1.0", "2026-02-02", dry_run=True)
        self.assertIn("## [1.1.0] - 2026-02-02\n\n### Changed\n\n- Change (LLL-5).\n", section)
        self.assertEqual(t.text(), before)
        self.assertEqual(t.entries(), ["LLL-5.md", "README.md"])

    def test_assemble_refuses_and_changes_nothing(self):
        good = {"LLL-5.md": entry("Changed", "- Change (LLL-5).")}
        cases = [
            ("no entries", Tree(), "1.1.0"),
            ("already has", Tree(entries=good), "1.0.0"),
            ("MAJOR.MINOR.PATCH", Tree(entries=good), "v1.1"),
            ("lines under", Tree(HEAD + "- stray\n\n" + HISTORY, entries=good), "1.1.0"),
            ("is not one of", Tree(entries={**good, "LLL-6.md": entry("Nope", "- x")}), "1.1.0"),
        ]
        for want, t, version in cases:
            self.addCleanup(t.close)
            with self.subTest(want):
                before, files = t.text(), t.entries()
                with self.assertRaises(changelog.ChangelogError) as ctx:
                    changelog.assemble(t.root, version, "2026-02-02")
                self.assertIn(want, str(ctx.exception))
                self.assertEqual(t.text(), before)
                self.assertEqual(t.entries(), files)


if __name__ == "__main__":
    unittest.main()
