"""scripts/tool_pins.sh keeps mise.toml's pins ahead of global copies (LLL-918).

A global playwright-cli in node's npm bin shadowed the 0.1.13 pin under
`mise exec`, and a stale lis in ~/.cargo/bin once shadowed the lis pin. These
tests put such copies first on PATH and require that sourcing the task
environment either resolves the pinned version or stops with an error naming
the pin and the version found.

The fake-mise cases run anywhere. The last case uses the real mise and the
installed pins, and is skipped when they are not installed.
"""

import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
PINS = REPO / "scripts" / "tool_pins.sh"
TASK_ENV = REPO / "scripts" / "task_env.sh"

# mise tool -> (binary, pinned version)
TOOLS = {
    "npm:@playwright/cli": ("playwright-cli", "0.1.13"),
    "github:ivov/lisette": ("lis", "0.13.2"),
    "go": ("go", "1.27.1"),
    "node": ("node", "24.19.0"),
}

VERSION_LINES = {
    "playwright-cli": "{v}",
    "lis": "lis {v} (go 1.26.7)",
    "go": "go version go{v} linux/amd64",
    "node": "v{v}",
}


def write_exe(path: Path, body: str) -> None:
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text("#!/bin/sh\n" + body)
    path.chmod(0o755)


def fake_tool(directory: Path, binary: str, version: str) -> None:
    write_exe(directory / binary, f"echo '{VERSION_LINES[binary].format(v=version)}'\n")


class FakeMise:
    """A mise that answers `current` and `bin-paths` from a table."""

    def __init__(self, root: Path, installed=None):
        self.root = root
        self.bin = root / "mise-bin"
        installed = TOOLS if installed is None else installed
        lines = ['case "$1:$2" in']
        for tool, (binary, version) in TOOLS.items():
            pin_dir = root / "pins" / binary
            lines.append(f'  current:{tool}) echo {version} ;;')
            if tool in installed:
                fake_tool(pin_dir, binary, installed[tool][1])
                lines.append(f'  bin-paths:{tool}) echo {pin_dir} ;;')
            else:
                lines.append(f'  bin-paths:{tool}) ;;')
        lines.append("  *) exit 2 ;;")
        lines.append("esac")
        write_exe(self.bin / "mise", "\n".join(lines) + "\n")

    def pin_dir(self, binary: str) -> Path:
        return self.root / "pins" / binary


def global_shadows(root: Path) -> Path:
    """A directory holding the stale copies seen on a real machine."""
    directory = root / "global-bin"
    # Versions no pin will ever name, so a shadow that wins is always visible.
    fake_tool(directory, "playwright-cli", "0.0.1")
    fake_tool(directory, "lis", "0.0.2")
    return directory


def source_and_resolve(script: Path, path: str, cwd: Path = REPO):
    command = f'. "{script}"; for b in playwright-cli lis go node; do command -v "$b"; done'
    env = {"PATH": path, "HOME": os.environ.get("HOME", "/tmp")}
    return subprocess.run(
        ["sh", "-c", command], cwd=cwd, env=env, capture_output=True, text=True
    )


class FakeMiseTests(unittest.TestCase):
    def setUp(self):
        self.tmp = Path(tempfile.mkdtemp(prefix="lll-tool-pins-"))
        self.addCleanup(shutil.rmtree, self.tmp, True)

    def test_pins_win_over_global_copies_earlier_on_path(self):
        mise = FakeMise(self.tmp)
        shadows = global_shadows(self.tmp)
        path = f"{shadows}:{mise.bin}:/usr/bin:/bin"
        result = source_and_resolve(PINS, path)
        self.assertEqual(result.returncode, 0, result.stderr)
        resolved = result.stdout.split()
        expected = [str(mise.pin_dir(b) / b) for b in ("playwright-cli", "lis", "go", "node")]
        self.assertEqual(resolved, expected)
        self.assertIn(
            "tools: playwright-cli 0.1.13, lis 0.13.2, go 1.27.1, node 24.19.0",
            result.stderr,
        )

    def test_a_pinned_install_with_the_wrong_version_stops_the_task(self):
        installed = dict(TOOLS)
        installed["npm:@playwright/cli"] = ("playwright-cli", "0.1.22")
        mise = FakeMise(self.tmp, installed)
        result = source_and_resolve(PINS, f"{mise.bin}:/usr/bin:/bin")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(result.stdout, "", "the task must stop before running anything")
        self.assertIn("pins npm:@playwright/cli at 0.1.13", result.stderr)
        self.assertIn("version 0.1.22", result.stderr)

    def test_a_missing_pin_install_stops_instead_of_using_a_global_copy(self):
        installed = {k: v for k, v in TOOLS.items() if k != "github:ivov/lisette"}
        mise = FakeMise(self.tmp, installed)
        shadows = global_shadows(self.tmp)
        result = source_and_resolve(PINS, f"{shadows}:{mise.bin}:/usr/bin:/bin")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("pins github:ivov/lisette", result.stderr)
        self.assertIn("mise install", result.stderr)

    def test_without_mise_the_task_stops(self):
        result = source_and_resolve(PINS, "/usr/bin:/bin")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("mise not found", result.stderr)

    def test_task_env_applies_the_pins(self):
        mise = FakeMise(self.tmp)
        shadows = global_shadows(self.tmp)
        result = source_and_resolve(TASK_ENV, f"{shadows}:{mise.bin}:/usr/bin:/bin")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(
            result.stdout.split()[0], str(mise.pin_dir("playwright-cli") / "playwright-cli")
        )


def real_pins_installed() -> bool:
    mise = shutil.which("mise")
    if not mise:
        return False
    for tool in TOOLS:
        out = subprocess.run(
            [mise, "bin-paths", tool], cwd=REPO, capture_output=True, text=True
        )
        if out.returncode != 0 or not out.stdout.strip():
            return False
    return True


@unittest.skipUnless(real_pins_installed(), "mise or the mise.toml pins are not installed")
class RealMiseTests(unittest.TestCase):
    """The real mise.toml, with stale globals ahead of mise's PATH."""

    def test_task_env_resolves_the_pinned_playwright_cli_and_lis(self):
        tmp = Path(tempfile.mkdtemp(prefix="lll-tool-pins-"))
        self.addCleanup(shutil.rmtree, tmp, True)
        shadows = global_shadows(tmp)
        mise_dir = Path(shutil.which("mise")).parent
        want = {}
        for tool in ("npm:@playwright/cli", "github:ivov/lisette"):
            want[TOOLS[tool][0]] = subprocess.run(
                ["mise", "current", tool], cwd=REPO, capture_output=True, text=True
            ).stdout.strip()
        command = (
            f'. "{TASK_ENV}"; playwright-cli --version; lis --version'
        )
        env = dict(os.environ)
        env["PATH"] = f"{shadows}:{mise_dir}:{env.get('PATH', '')}"
        result = subprocess.run(
            ["sh", "-c", command], cwd=REPO, env=env, capture_output=True, text=True
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        lines = result.stdout.splitlines()
        self.assertEqual(lines[0].strip(), want["playwright-cli"])
        self.assertIn(f"lis {want['lis']}", lines[1])


if __name__ == "__main__":
    unittest.main()
