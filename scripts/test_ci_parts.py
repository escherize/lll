"""CI runs the gate as parallel parts (LLL-805). Those parts must add up to
what `mise run gate` runs locally, or a suite passes locally and never in CI."""
import json
import os
import pathlib
import re
import shutil
import subprocess
import tempfile
import textwrap
import unittest

ROOT = pathlib.Path(__file__).resolve().parent.parent
STANDALONE = ROOT / "scripts" / "e2e_standalone.sh"


def listed(*args):
    out = subprocess.run(
        ["bash", str(STANDALONE), "--list", *args],
        check=True, capture_output=True, text=True,
    ).stdout
    return out.splitlines()


class CIParts(unittest.TestCase):
    def test_shards_partition_the_standalone_suites(self):
        everything = listed()
        self.assertEqual(len(everything), len(set(everything)), "a suite is listed twice")
        for n in (2, 3):
            shards = [listed("--shard", f"{i}/{n}") for i in range(1, n + 1)]
            self.assertEqual(sorted(sum(shards, [])), sorted(everything))

    def test_every_listed_suite_exists(self):
        for entry in listed():
            self.assertTrue((ROOT / "scripts" / entry.split()[0]).is_file(), entry)

    def test_e2e_runs_each_binary_only_suite_through_the_standalone_script(self):
        text = (ROOT / "scripts" / "e2e.sh").read_text()
        direct = re.findall(
            r'^python3 "\$REPO_ROOT"/scripts/(test_\w+\.py) "\$(?:LLL_ABS|LIN)"(?: [\w-]+)?$',
            text, re.M,
        )
        self.assertEqual(direct, [], "binary-only suites belong in e2e_standalone.sh")
        self.assertIn('scripts/e2e_standalone.sh --prebuilt "$LLL_ABS"', text)
        self.assertIn('"$REPO_ROOT"/scripts/e2e_web.sh', text)
        self.assertIn('"$REPO_ROOT"/scripts/e2e_up.sh', text)

    def test_workflow_runs_every_part(self):
        workflow = (ROOT / ".github" / "workflows" / "gate.yml").read_text()
        shards = sorted(re.findall(r"E2E_SHARD=(\d)/(\d) mise run e2e-standalone", workflow))
        self.assertTrue(shards, "no standalone shard in the workflow")
        total = shards[0][1]
        self.assertEqual(shards, [(str(i), total) for i in range(1, int(total) + 1)])
        for part in ("build ::: test", "e2e-core", "e2e-web", "e2e-up"):
            self.assertRegex(workflow, rf"mise run {part}\b")

    def test_full_gate_still_runs_everything(self):
        mise = (ROOT / "mise.toml").read_text()
        self.assertIn('depends = ["build", "test", "e2e"]', mise)
        self.assertIn('. scripts/task_env.sh; bash scripts/e2e.sh"', mise)

    def test_binary_artifacts_are_main_only_and_cover_release_platforms(self):
        workflow = (ROOT / ".github" / "workflows" / "main-binaries.yml").read_text()
        binary_job = workflow.split("\n  binaries:\n", 1)[1]
        self.assertEqual(workflow.split("\non:\n", 1)[1].split("\n\n", 1)[0], "  push:\n    branches: [main]")
        # A shared concurrency group would cancel pending main builds.
        self.assertNotRegex(workflow, r"(?m)^\s*concurrency:")
        self.assertIn("scripts/prepare-deploy-context.sh", workflow)
        gate = (ROOT / ".github" / "workflows" / "gate.yml").read_text()
        self.assertIn("group: gate-${{ github.ref }}", gate)
        self.assertIn("cancel-in-progress: ${{ github.event_name == 'pull_request' }}", gate)
        self.assertNotIn("scripts/build-ci-binary.sh", gate)
        self.assertIn("needs: context", binary_job)
        self.assertEqual(
            set(re.findall(r"os: (\w+), arch: (\w+)", binary_job)),
            {("darwin", "arm64"), ("linux", "amd64"), ("linux", "arm64")},
        )
        self.assertIn("lll-${{ matrix.os }}-${{ matrix.arch }}-${{ github.sha }}", binary_job)
        self.assertIn("scripts/build-ci-binary.sh", binary_job)


MACOS_JOB = "macOS build and unit tests"


@unittest.skipUnless(shutil.which("jq"), "the gh stub needs jq")
class GateStep(unittest.TestCase):
    """Run the gate job's own shell step against recorded job results (LLL-1070).

    When no hosted runner takes a job, GitHub sets needs.macos.result to the
    undocumented value `abandoned`; the REST API calls the same job `cancelled`.
    """

    def gate(self, macos, runner_id=0, steps=0, checks="success", context="success",
             name=MACOS_JOB, api_exit=0):
        workflow = (ROOT / ".github" / "workflows" / "gate.yml").read_text()
        job = workflow.split("\n  gate:\n", 1)[1].split("\n  linux:\n", 1)[0]
        self.assertIn("MACOS: ${{ needs.macos.result }}", job)
        step = textwrap.dedent(job.split("        run: |\n", 1)[1])
        step = step.replace("${{ needs.checks.result }}", checks)
        step = step.replace("${{ needs.context.result }}", context)
        self.assertNotIn("${{", step)
        jobs = {"jobs": [{"name": name, "runner_id": runner_id, "steps": [{}] * steps}]}
        with tempfile.TemporaryDirectory() as tmp:
            stub = pathlib.Path(tmp, "gh")
            # Called as: gh api PATH --jq FILTER
            stub.write_text(f'#!/bin/sh\n[ {api_exit} = 0 ] || exit {api_exit}\n'
                            'printf "%s" "$JOBS" | jq -r "$4"\n')
            stub.chmod(0o755)
            env = {
                "PATH": f"{tmp}{os.pathsep}{os.environ['PATH']}", "MACOS": macos,
                "JOBS": json.dumps(jobs), "GITHUB_REPOSITORY": "o/r",
                "GITHUB_RUN_ID": "1", "GITHUB_RUN_ATTEMPT": "1",
            }
            return subprocess.run(["bash", "-e", "-c", step], env=env,
                                  capture_output=True, text=True)

    def test_passes_when_macos_passed(self):
        self.assertEqual(self.gate("success", runner_id=7, steps=10).returncode, 0)

    def test_passes_with_a_warning_when_macos_never_got_a_runner(self):
        for result in ("abandoned", "cancelled"):
            for runner_id in (0, None):
                with self.subTest(result=result, runner_id=runner_id):
                    done = self.gate(result, runner_id=runner_id)
                    self.assertEqual(done.returncode, 0, done.stderr)
                    self.assertIn("::warning", done.stdout)

    def test_fails_otherwise(self):
        for case in (
            dict(macos="failure", runner_id=7, steps=10),
            dict(macos="failure"),
            dict(macos="skipped"),
            dict(macos="cancelled", runner_id=7, steps=3),
            dict(macos="abandoned", runner_id=7, steps=3),
            dict(macos="abandoned", name="renamed job"),
            dict(macos="abandoned", api_exit=1),
            dict(macos="abandoned", checks="failure"),
            dict(macos="abandoned", context="cancelled"),
        ):
            with self.subTest(**case):
                self.assertNotEqual(self.gate(**case).returncode, 0)


if __name__ == "__main__":
    unittest.main()
