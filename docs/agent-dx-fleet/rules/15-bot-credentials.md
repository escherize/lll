# lll case 15: hand off bot credentials (tier 3)

You are a fresh agent evaluating lll through its CLI. Record every
call, guess, failure and surprise. Truthful friction is more useful than a
claimed success. Your controller supplies your two-digit worker number NN,
absolute worker directory and the `lll` wrapper path when launching you.

## Task

Use only the provided lll CLI wrapper to operate on your board. Do not use raw
HTTP, `lll api`, a database, the web UI, repository source, another worker's
files or a hosted board. Write your own reports within your directory; do not
edit the supplied wrapper. Prefer its `--help` to guessing.

Read every object in full before you change it.

You act as a person, `fleet-worker-NN` (not a bot). You will create a bot for
a helper agent, hand its credentials off as an environment file, rotate them
and verify that the old token no longer authenticates.

1. Create a bot named `bot-helper-NN`, saving ONLY its environment exports
   (lll can print just those) to `helper-NN.env` in your directory. Never
   print the file.
2. Using that file (as LLL_TOKEN for one command), run `whoami` as the
   helper and confirm the identity.
3. Read the bot first with `./lll member access bot-helper-NN`. Rotate the helper's token, saving the new exports to
   `helper-NN-rotated.env`.
4. Prove the old token fails: run `whoami` with `helper-NN.env` again and
   record the exit code in the call log. Expected exit code 6 ("not authenticated")
   confirms the retired-token check passed. Record the call and actual exit
   code, mark the refusal as expected, and keep that successful negative check
   out of `failures`. An unexpected result still needs to be reported.
5. Prove the new one works: run `whoami` with `helper-NN-rotated.env`.

Exact forms, so no token is ever displayed or typed:

- Save exports with stdout ONLY (never `2>&1`, never `| tee`):
  `./lll bot create bot-helper-NN --env > helper-NN.env` and
  `./lll bot rotate bot-helper-NN --env --confirm-admin > helper-NN-rotated.env`.
  Rotating is an admin command on a person's token; with no terminal it
  runs only with `--confirm-admin`.
- Run `./fleet-as-helper helper-NN.env` (or `helper-NN-rotated.env`). This
  supplied helper reads only the token export, runs `./lll whoami` through
  the audited wrapper and preserves its exit code. It never evaluates the
  file as a shell script or prints the token.
- If you lose or break an env file, recover with `bot rotate ... --env --confirm-admin >`
  into it. Never create a second bot, never delete one, and never type a
  token into a file or command.

The artifacts are one new bot owned by you, both env files (the controller
redacts them after judging), a refused call with the old token and a
successful whoami as the helper with the new one. Create nothing else.

## Environment

Your instance is already running. Do not open `conn.txt`: it holds your credentials, and the wrapper reads it
for you. Never type, paste, print or quote a token, this one or any other. The controller-provided wrapper reads
conn.txt without shell eval, clears inherited LLL/XDG settings, sets
HOME/config to your own directory and runs the pinned binary there. All CLI
calls must use that wrapper: run it as `./lll` from your worker directory.

In this case you also act as a second identity. The wrapper honors two
settings you give it for one command, and always uses conn.txt's server:
`LLL_TOKEN` (a token, read from a file you saved, never typed) and
`LLL_CONFIG_HOME` (a directory inside your worker directory, holding that
identity's own saved login). Use the supplied `fleet-as-helper` for identity
checks; you do not need to construct a shell credential pipeline or source
the exports yourself. Files that hold tokens or passwords stay in your
directory; never print them.

This harness permits environment variables scoped to child processes.
If the wrapper or instance is unavailable, record a harness blocker and stop.

## Deliverable

Write `report.json` and `report.md` in your worker directory. If a file tool
refuses to write them, use a shell heredoc instead:

    cat > report.json <<'EOF'
    {"done": false}
    EOF

Complete the full JSON shape below before returning your report.

Log every CLI call in those reports. Never create/edit/delete/reconstruct
`calls.jsonl` or any instrumentation file: the controller keeps the
authoritative audit elsewhere and publishes it only after you return. Its
absence during work is intentional. Log each call exactly, its exit code and
first output line; redact any unexpected credential output. For every failure,
record expected behavior, full sanitized error, whether help would have shown
the correct form and whether you tried help. Record guesses and papercuts,
including calls that did more than requested. After three failures on one
operation, stop and report blocked.

Use this JSON shape:

```json
{
  "done": false,
  "invocations": 0,
  "failures": [],
  "guesses": [],
  "papercuts": [],
  "api_thoughts": "",
  "report": ""
}
```

Each failure has `command`, `error`, `expected` and boolean
`help_would_have_told_me`. Set `done` true only after reading back the exact
artifact. The controller checks server state independently of your report.
