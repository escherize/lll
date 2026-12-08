#!/usr/bin/env bash
# LLL-943: `mise run gate` records its own result. The steps run as the hidden
# task gate-steps; this wrapper copies their output to $GATE_LOG
# (target/gate.log by default) and always prints GATE_EXIT=<n> as the last
# line, on stdout and in the log, then exits n. A caller who pipes the gate
# through `tail` sees the real result on the last line, and the log keeps it
# after the terminal scrolls away. GATE_LOG exists so a test that runs a gate
# inside the gate does not overwrite the outer log.
log="${GATE_LOG:-target/gate.log}"
mkdir -p "$(dirname "$log")"
mise run gate-steps 2>&1 | tee "$log"
n=${PIPESTATUS[0]}
echo "GATE_EXIT=$n" | tee -a "$log"
exit "$n"
