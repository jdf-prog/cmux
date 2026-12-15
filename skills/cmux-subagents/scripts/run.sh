#!/bin/bash
# Run one bounded task on a cheap model in a separate, headless Claude Code process.
#
# usage: run.sh <openrouter-model-id> <prompt> [extra claude arguments...]
#
# The key comes from OPENROUTER_API_KEY only. It is placed in the child's
# environment and is never printed. This script does not read CC Switch or any
# other app's saved credentials, and does not change CC Switch's active
# provider, so the calling session keeps its own model and account.
#
#   CMUX_SUBAGENT_HERE=1    run in the current directory instead of an empty one
set -euo pipefail

MODEL="${1:?usage: run.sh <openrouter-model-id> <prompt> [claude arguments...]}"
PROMPT="${2:?usage: run.sh <openrouter-model-id> <prompt> [claude arguments...]}"
shift 2

# Resolve once for both visible and headless launches. Never retry a free
# request on a paid model or use the provider's implicit default.
case "$MODEL" in
  default) MODEL=deepseek/deepseek-v4.1-flash-1214 ;;
  batch) MODEL=qwen/qwen4-35b-a3b ;;
  free) MODEL=meta/muse-ember-1.1:free ;;
esac

KEY="${OPENROUTER_API_KEY:-}"
if [ -z "$KEY" ]; then
  echo "no OpenRouter key: export OPENROUTER_API_KEY in the shell that starts the subagent" >&2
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
