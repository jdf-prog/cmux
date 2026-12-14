#!/bin/bash
# Run one bounded task on a cheap model in a separate, headless Claude Code process.
#
# usage: run.sh <openrouter-model-id> <prompt> [extra claude arguments...]
#
# The key comes from OPENROUTER_API_KEY, or else from the OpenRouter provider
# saved in CC Switch. It is placed only in the child's environment and is never
# printed. CC Switch's active provider is not changed, so the calling session
# keeps its own model and account.
#
#   CMUX_SUBAGENT_PROVIDER  name of the CC Switch provider to use (default: the
#                           first Claude provider whose base URL is OpenRouter)
#   CMUX_SUBAGENT_HERE=1    run in the current directory instead of an empty one
set -euo pipefail

MODEL="${1:?usage: run.sh <openrouter-model-id> <prompt> [claude arguments...]}"
PROMPT="${2:?usage: run.sh <openrouter-model-id> <prompt> [claude arguments...]}"
shift 2

KEY="${OPENROUTER_API_KEY:-}"
if [ -z "$KEY" ]; then
  KEY="$(CMUX_SUBAGENT_PROVIDER="${CMUX_SUBAGENT_PROVIDER:-}" python3 - <<'PY'
import json, os, sqlite3
path = os.path.expanduser("~/.cc-switch/cc-switch.db")
wanted = os.environ.get("CMUX_SUBAGENT_PROVIDER", "")
try:
    db = sqlite3.connect("file:" + path + "?mode=ro", uri=True)
    rows = db.execute(
        "select name, settings_config from providers where app_type='claude'"
    ).fetchall()
except sqlite3.Error:
    rows = []
for name, config in rows:
    try:
        env = json.loads(config).get("env", {})
    except (TypeError, ValueError):
        continue
    if wanted and name != wanted:
        continue
    if not wanted and "openrouter.ai" not in env.get("ANTHROPIC_BASE_URL", ""):
        continue
    print(env.get("ANTHROPIC_AUTH_TOKEN", ""))
    break
PY
)"
fi
if [ -z "$KEY" ]; then
  echo "no OpenRouter key: set OPENROUTER_API_KEY, or add an OpenRouter provider for Claude in CC Switch" >&2
  exit 2
fi

if [ "${CMUX_SUBAGENT_HERE:-0}" != 1 ]; then
  # An empty directory keeps the subagent from loading this project's
  # instructions and skills, which it would pay tokens to read.
  WORK="$(mktemp -d "${TMPDIR:-/tmp}/cmux-subagent.XXXXXX")"
  trap 'rm -rf "$WORK"' EXIT
  cd "$WORK"
fi

env -u ANTHROPIC_API_KEY -u CLAUDECODE -u CLAUDE_CODE_ENTRYPOINT \
  ANTHROPIC_BASE_URL="https://openrouter.ai/api" \
  ANTHROPIC_AUTH_TOKEN="$KEY" \
  ANTHROPIC_MODEL="$MODEL" \
  ANTHROPIC_DEFAULT_HAIKU_MODEL="$MODEL" \
  ANTHROPIC_DEFAULT_SONNET_MODEL="$MODEL" \
  ANTHROPIC_DEFAULT_OPUS_MODEL="$MODEL" \
  CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC=1 \
  claude -p "$PROMPT" --model "$MODEL" "$@" < /dev/null
