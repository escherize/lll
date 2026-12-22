# CI and deployment

Pull requests run the gate on Linux, with one macOS job. Successful main builds deploy the
verified source context to Fly; CLI releases use a separate tagged workflow.

## Gates

Every pull request and main push compiles lll on `ubuntu-24.04` and runs the
unit and full end-to-end gate there, with pinned Playwright CLI and its
matching bundled Chromium installed. The gate runs as parallel jobs on
separate runners: unit tests, the core end-to-end script, the binary-only
suites with the `lll up` suite, and the web board suite. Together they run what
`mise run gate` runs locally; `scripts/test_ci_parts.py` fails when a part is
missing from the workflow.

One macOS job compiles lll and runs the unit tests, because the released CLI
is a darwin/arm64 binary. The end-to-end suites do not run on macOS in CI.
GitHub runs at most five hosted macOS jobs at once across the repository; the
gate ran five per push until LLL-814 and concurrent runs were cancelled
unstarted.

A job named `gate` passes only when every part, the macOS job and the
deployment context pass, with one exception: when GitHub assigns no hosted
macOS runner, it cancels the macOS job before any step runs. On 2026-12-22 that
took 15 to 41 minutes. The `needs` context reports such a job as `abandoned`
and the Actions API reports it as `cancelled`. The `gate` job reads it through
the API. If the job had no runner and no steps, the gate passes and shows a
warning.
A macOS job that started and then failed or was cancelled still fails the
gate (LLL-932). Between 2026-12-06 and 2026-12-08, 11 of 100 macOS attempts
ended this way, 5 of them on main.

A release still needs a passing macOS job. `mise run release-check` requires
every job of the CUT commit's main run to succeed, so rerun the macOS job
(`gh run rerun RUN --failed`) before you tag a commit where it was cancelled.

The browser cache has an explicit job-local path so fixture HOME isolation
does not hide it. `scripts/browser-ci.json` selects that browser. Missing browser tooling
fails the job. A local gate needs the same two variables; the gate section of
`.claude/skills/lll-repo/SKILL.md` gives the values for macOS.

A separate job runs `scripts/prepare-deploy-context.sh`, which archives
the exact checked-out HEAD, emits Go and makes module replacements relative.
It starts with the gate rather than after it, so the container job does not
wait for the tests.
The uploaded archive contains everything needed for a Linux build; it does
not contain a developer database, home configuration or `.private` history.

The container job builds the production Dockerfile, extracts its static binary,
and runs the existing board suite with `--prebuilt BINARY --require-browser`.
This includes opening the board, observing a CLI-created card without reload,
and the other browser, draft, claim and attachment regressions. It needs
no Lisette installation. A failure blocks deployment.

Successful main pushes deploy that same source context to Fly, after the
`gate` job and the container job both pass. The deploy does not wait for a
macOS rerun after a cancel for lack of a runner, because the Fly image is
built on Linux. PRs never
deploy. Main runs are serialized so a newer push cannot cancel a rollout.
Fly rebuilds the verified context on its remote builder.

## Try a binary from main

Each push to main builds binaries from its emitted source context for
macOS arm64, Linux amd64 and Linux arm64. CI retains these binaries and their
SHA256 checksums for 30 days. The `main binaries` workflow runs independently
for each main push, even if a newer push replaces a pending deployment gate.

From a checkout with `gh` authenticated, set `commit` to the full commit SHA
and `platform` to `darwin-arm64`, `linux-amd64` or `linux-arm64`. Fetch the
artifact after its binary job succeeds:

```sh
gh run download "$(gh run list --workflow main-binaries.yml --branch main --event push --commit "$commit" --json databaseId --jq '.[0].databaseId')" --name "lll-$platform-$commit" --dir "lll-$commit"
```

If the run is still pending, wait for the platform's binary job. Check the
run status if the artifact is missing. A failed or cancelled job can be rerun
from Actions. Artifacts expire after 30 days. The artifact name identifies
the commit, while `lll --version` prints the release version.

Verify the checksum and make the downloaded binary executable before running it:

```sh
cd "lll-$commit"
shasum -a 256 -c SHA256SUMS
chmod +x "lll-$platform"
"./lll-$platform" --version
```

## Deployment setup

One-time repository setup: configure `FLY_API_TOKEN` in GitHub Actions secrets
with an app-scoped deploy token for the app in `fly.toml`. Generate it with
`fly tokens create deploy --app escherize-lll --expiry 8760h`, then enter it through GitHub's
secret UI or pipe it into `gh secret set FLY_API_TOKEN`. Do not commit tokens.
Without the secret, the deployment job fails with a setup instruction; the
build and browser evidence remains available.

## Manual deployment

For a manual deployment, run `mise exec -- bash scripts/fly-deploy.sh` from a
committed checkout. It uses the same context preparation and cleans up its
temporary context when Fly exits. Both paths deploy committed HEAD; local
uncommitted edits are excluded. Keep the volume and restore procedure in
[hosted-recovery.md](hosted-recovery.md) in place before deploying migrations.

Tagged release binaries remain a separate workflow. The server must ship
before clients that require its capabilities. LLL-276 established this order
for the claim/assignment endpoints.
