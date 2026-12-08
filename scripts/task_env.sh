# Sourced (`. scripts/task_env.sh`) at the top of every mise task that boots
# lll or a browser. POSIX sh: mise runs tasks with `sh -c`. LLL-909, LLL-918.
#
# 1. The run must not inherit an identity or a board. An agent's shell exports
#    LLL_TOKEN, LLL_AGENT and LLL_CONFIG_HOME; env outranks every config file,
#    so one leaked value steers an assertion (LLL-885: LLL_AGENT changed the
#    comment byline the e2e suite checks). Clear every LLL_* rather than a
#    list, which is how LLL_AGENT got past the old one. Kept: the harness
#    knobs that are not lll settings (two name a directory; LLL_SKIP_BROWSER
#    is the deliberate browser skip, LLL-945).
#    XDG_CONFIG_HOME goes too: config.lis reads it before HOME (LLL-619).
for _lll_var in $(env | sed -n 's/^\(LLL_[A-Za-z0-9_]*\)=.*/\1/p'); do
  case "$_lll_var" in
    LLL_DEMO_DIR | LLL_INVITE_EVIDENCE | LLL_SKIP_BROWSER) ;;
    *) unset "$_lll_var" ;;
  esac
done
unset _lll_var XDG_CONFIG_HOME

# 2. The toolchain. Put mise.toml's pinned lis, go, node and playwright-cli
#    ahead of any global copy, stop on a version mismatch, and print the
#    versions so every task log shows what it ran (LLL-918).
. scripts/tool_pins.sh

# 3. The browser. playwright-cli defaults to the Google Chrome channel. When
#    that is not installed and the caller chose no config, use
#    scripts/browser-ci.json, which selects the bundled Chromium that CI uses.
#    The e2e fixtures replace HOME, so the browser cache is named here, under
#    the real HOME, before they do.
if [ -z "${PLAYWRIGHT_MCP_CONFIG:-}" ] \
  && [ ! -d "/Applications/Google Chrome.app" ] \
  && [ ! -d "$HOME/Applications/Google Chrome.app" ] \
  && [ ! -x /opt/google/chrome/chrome ]; then
  PLAYWRIGHT_MCP_CONFIG="$(pwd)/scripts/browser-ci.json"
  export PLAYWRIGHT_MCP_CONFIG
  echo "browser: Google Chrome not found; using bundled Chromium (scripts/browser-ci.json)" >&2
fi
if [ -z "${PLAYWRIGHT_BROWSERS_PATH:-}" ]; then
  case "$(uname -s)" in
    Darwin) PLAYWRIGHT_BROWSERS_PATH="$HOME/Library/Caches/ms-playwright" ;;
    *) PLAYWRIGHT_BROWSERS_PATH="${XDG_CACHE_HOME:-$HOME/.cache}/ms-playwright" ;;
  esac
  export PLAYWRIGHT_BROWSERS_PATH
fi
