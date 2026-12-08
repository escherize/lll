#!/usr/bin/env bash
# LLL-943: `mise run gate` records its own result. The steps run as the hidden
# task gate-steps; this wrapper copies their output to $GATE_LOG
# (target/gate.log by default) and always prints GATE_EXIT=<n> as the last
# line, on stdout and in the log, then exits n. A caller who pipes the gate
# through `tail` sees the real result on the last line, and the log keeps it
# after the terminal scrolls away. GATE_LOG exists so a test that runs a gate
# inside the gate does not overwrite the outer log. A relative GATE_LOG is
# resolved against the repository root (the task's dir), not the caller's cwd.
# When the gate fails, mise prints "[gate] ERROR task failed" on stderr after
# this script exits; no setting suppresses it, so GATE_EXIT is the last line of
# stdout and of the log, and the second to last of `2>&1` output.
log="${GATE_LOG:-target/gate.log}"
mkdir -p "$(dirname "$log")"
mise run gate-steps 2>&1 | tee "$log"
n=${PIPESTATUS[0]}
echo "GATE_EXIT=$n" | tee -a "$log"
exit "$n"
