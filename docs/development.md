# Developing lll

mise provisions the pinned Lisette compiler (`lis`), Go and jq. Then start the
board:

```sh
mise install && mise run dev
```

A `lis` installed elsewhere on PATH, for example by the upstream installer, is
shadowed inside mise tasks by the pinned version.

```sh
mise run build     # binary at target/.lisette/bin/lll
mise run lll -- issue list --team DEMO   # run that dev build, in the current directory
mise run test      # unit tests
mise run e2e       # full e2e: CLI + watch + web board + lll up
mise run gate      # build, test and e2e: what a change must pass to land
mise run verify -- target/verify/KEY/verify.py   # a check against a scratch board, cleaned up after
mise run go-cache-trim   # delete Go build cache entries unused for 2 hours or more
```

`build` and `test`, and so the gate, first run `disk-check`
(`scripts/disk_preflight.py`). When the volume holding the Go build cache or
the checkout has less than 10 GB free, it stops before anything compiles and
says what to do. Set `GATE_MIN_FREE_GB` to change the threshold (`0` turns
the check off). `GATE_FREE_GB` pretends a free-space figure, for testing the
check without filling a disk. Worktrees share one Go build cache, so parallel
gates grow it quickly; `mise run go-cache-trim` deletes only entries unused for
2 hours or more and is safe while other gates run, unlike `go clean -cache`.
On macOS a Time Machine local snapshot keeps deleted files' space in use until
it is removed: `tmutil listlocalsnapshots /` lists them.

Run these from any shell: each task clears inherited `LLL_*` settings and
selects bundled Chromium when Google Chrome is not installed
(`scripts/task_env.sh`).

The dev build is not on PATH. In a checkout, `lll` is the installed release,
and `.lll.toml` points it at the hosted board, so that is the client for
tracking work. Run the dev build on purpose with `mise run lll -- ARGS` or by
its path, and point it at a scratch board (LLL-940). `mise run lll` does not
rebuild; run `mise run build` first.

Markup and CSS are embedded, so edits need a rebuild.
`mise run scratch -- --no-open` starts an isolated test board.

Layout: `src/` is the Lisette source (`commands/` has one file per noun),
`pb/` the PocketBase schema and migrations, `gopb/` the Go module embedding
PocketBase, and `web/` the templates and CSS.

Related references: [api.md](api.md) (the board API),
[claim-transactions.md](claim-transactions.md) (claim operations),
[ci-deployment.md](ci-deployment.md) (CI and deployment),
[hosted-recovery.md](hosted-recovery.md) (database recovery) and
[export-mirror.md](export-mirror.md) (`lll export`).

## Architecture

```
lll CLI ── REST ──> PocketBase (embedded; sqlite + migrations)
                        │ realtime SSE (JSON records)
browser <── HTML/SSE ── lll up web board (Datastar fragment morphing)
```

The CLI calls PocketBase's REST API with no SDK. The board holds one
PocketBase realtime subscription and pushes re-rendered fragments to each
page over SSE; [Datastar](https://data-star.dev) morphs them into the DOM.

lll is written in [Lisette](https://github.com/ivov/lisette), which compiles
to Go. The binary embeds PocketBase, the schema migrations and the web assets.
