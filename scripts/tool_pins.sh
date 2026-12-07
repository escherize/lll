# Sourced (`. scripts/tool_pins.sh`) by scripts/task_env.sh and by the build
# task. POSIX sh: mise runs tasks with `sh -c`. LLL-918.
#
# Puts the tools mise.toml pins ahead of every other copy on PATH, checks that
# each one resolves to the pinned version, and prints the versions in one line.
# On a mismatch it stops the task with an error naming the pin, the version
# found and its path.
#
# mise's own PATH does not guarantee the pin wins. Entries from a `_.path`
# (a global ~/bin, say) come before every tool, and node's bin directory holds
# whatever `npm install -g` put there: on one machine node 24's global
# playwright-cli 0.1.22 shadowed the pinned 0.1.13 under `mise exec`, while
# `mise ls` reported 0.1.13. A stale lis in ~/.cargo/bin did the same once.
#
# Each entry is "<mise tool> <binary>". The prefix is built in this order, so
# playwright-cli's own directory precedes node's.

if ! command -v mise >/dev/null 2>&1; then
  echo "tool pins: mise not found on PATH; run this through \`mise run\`" >&2
  exit 1
fi

_pins_list="npm:@playwright/cli=playwright-cli github:ivov/lisette=lis go=go node=node"

_pins_prefix=
for _pin in $_pins_list; do
  _pin_tool=${_pin%%=*}
  _pin_bin=${_pin#*=}
  _pin_dir=$(mise bin-paths "$_pin_tool" 2>/dev/null | head -n 1)
  if [ -z "$_pin_dir" ] || [ ! -x "$_pin_dir/$_pin_bin" ]; then
    echo "tool pins: mise.toml pins $_pin_tool, but mise has no $_pin_bin installed for it. Run: mise install" >&2
    exit 1
  fi
  _pins_prefix="$_pins_prefix$_pin_dir:"
done
PATH="$_pins_prefix$PATH"
export PATH

_pins_report=
for _pin in $_pins_list; do
  _pin_tool=${_pin%%=*}
  _pin_bin=${_pin#*=}
  _pin_want=$(mise current "$_pin_tool" 2>/dev/null)
  _pin_path=$(command -v "$_pin_bin")
  case "$_pin_bin" in
    go) _pin_out=$("$_pin_path" version 2>&1) ;;
    *) _pin_out=$("$_pin_path" --version 2>&1) ;;
  esac
  _pin_got=$(printf '%s\n' "$_pin_out" | head -n 1 \
    | sed -n 's/^[^0-9]*\([0-9][0-9]*\.[0-9][0-9]*\(\.[0-9][0-9]*\)\{0,1\}\).*/\1/p')
  if [ -z "$_pin_want" ] || [ "$_pin_got" != "$_pin_want" ]; then
    echo "tool pins: mise.toml pins $_pin_tool at ${_pin_want:-?}, but $_pin_bin on PATH is $_pin_path, version ${_pin_got:-unknown}." >&2
    echo "tool pins: run \`mise install\`, or remove the copy that shadows the pin." >&2
    exit 1
  fi
  _pins_report="$_pins_report${_pins_report:+, }$_pin_bin $_pin_got"
done
echo "tools: $_pins_report (mise.toml pins)" >&2

unset _pins_list _pins_prefix _pins_report _pin _pin_tool _pin_bin _pin_dir \
  _pin_want _pin_path _pin_out _pin_got
