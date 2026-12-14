#!/bin/bash
# Start a cheap subagent as its own cmux session, nested under the caller.
#
# usage: spawn.sh <openrouter-model-id> <title> <brief> [extra claude arguments...]
#
# Run it from a terminal inside cmux. It opens a workspace named "sub: <title>"
# directly below the calling session (in the caller's group when it has one),
# marks it with the `subagent.parent` status entry so the sidebar indents it,
# runs run.sh there, and sends the subagent's answer back to the caller as an
# agent message. The caller does not poll; the answer arrives in its inbox.
#
# The brief and model travel in environment variables, never in the command
# string. Extra arguments may not contain a single quote.
set -euo pipefail

MODEL="${1:?usage: spawn.sh <openrouter-model-id> <title> <brief> [claude arguments...]}"
TITLE="${2:?usage: spawn.sh <openrouter-model-id> <title> <brief> [claude arguments...]}"
BRIEF="${3:?usage: spawn.sh <openrouter-model-id> <title> <brief> [claude arguments...]}"
shift 3

CMUX="${CMUX_SUBAGENT_CLI:-cmux}"
PARENT="${CMUX_WORKSPACE_ID:?run this from a terminal inside cmux (CMUX_WORKSPACE_ID is not set)}"
HERE="$(cd "$(dirname "$0")" && pwd -P)"
export CMUX_QUIET=1

EXTRA=""
for argument in "$@"; do
  case "$argument" in *"'"*) echo "extra arguments may not contain a single quote" >&2; exit 2 ;; esac
  EXTRA="$EXTRA '$argument'"
done

# The caller's ref, title and group, from two listings.
LOOKUP="$(
  WORKSPACES="$("$CMUX" workspace list --json)" \
  GROUPS_JSON="$("$CMUX" workspace-group list --json 2>/dev/null || echo '{}')" \
  PARENT="$PARENT" python3 - <<'PY'
import json, os
parent = os.environ["PARENT"].lower()
ref = title = ""
for workspace in json.loads(os.environ["WORKSPACES"]).get("workspaces", []):
    if parent in (str(workspace.get("id", "")).lower(), str(workspace.get("ref", "")).lower()):
        ref, title = workspace.get("ref", ""), workspace.get("title") or ""
group = ""
for candidate in json.loads(os.environ["GROUPS_JSON"]).get("groups", []):
    if ref and ref in candidate.get("member_workspace_refs", []):
        group = candidate.get("ref", "")
print(ref); print(group); print(title.replace("\n", " "))
PY
)"
PARENT_REF="$(printf '%s\n' "$LOOKUP" | sed -n 1p)"
GROUP_REF="$(printf '%s\n' "$LOOKUP" | sed -n 2p)"
PARENT_TITLE="$(printf '%s\n' "$LOOKUP" | sed -n 3p)"
[ -n "$PARENT_REF" ] || { echo "could not find the calling workspace in this cmux window" >&2; exit 2; }

# What the new terminal runs: the subagent, then one message home with its answer.
COMMAND="OUT=\"\$(mktemp)\"; '$HERE/run.sh' \"\$SUBAGENT_MODEL\" \"\$SUBAGENT_BRIEF\"$EXTRA | tee \"\$OUT\"; '$CMUX' agent message \"\$SUBAGENT_PARENT\" \"[subagent \$SUBAGENT_TITLE] \$(if [ -s \"\$OUT\" ]; then tail -c 6000 \"\$OUT\"; else echo \"no output; open the session to see why\"; fi)\"; rm -f \"\$OUT\""

ARGS=(new-workspace --name "sub: $TITLE" --cwd "$PWD" --focus false
  --env "SUBAGENT_MODEL=$MODEL" --env "SUBAGENT_BRIEF=$BRIEF"
  --env "SUBAGENT_TITLE=$TITLE" --env "SUBAGENT_PARENT=$PARENT_REF"
  --command "$COMMAND")
if [ -n "$GROUP_REF" ]; then
  ARGS+=(--group "$GROUP_REF" --group-placement afterCurrent --group-reference "$PARENT_REF")
fi
CREATED="$("$CMUX" "${ARGS[@]}")"
CHILD="$(printf '%s\n' "$CREATED" | grep -o 'workspace:[0-9]*' | head -1)"
[ -n "$CHILD" ] || { echo "cmux did not report the new workspace: $CREATED" >&2; exit 1; }

"$CMUX" set-status subagent.parent "${PARENT_TITLE:-$PARENT_REF}" \
  --icon arrow.turn.down.right --workspace "$CHILD" >/dev/null
echo "started $CHILD (sub: $TITLE) under $PARENT_REF; its answer will arrive as an agent message"
