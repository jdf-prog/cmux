#!/bin/bash
set -eu
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
cat > "$tmp/claude" <<'STUB'
#!/bin/bash
set -eu
[[ "$3" == --model && "$4" == "$EXPECTED" && "$ANTHROPIC_MODEL" == "$EXPECTED" ]]
echo "$4"
STUB
chmod +x "$tmp/claude"
check() {
  result=$(PATH="$tmp:$PATH" OPENROUTER_API_KEY=fake EXPECTED="$2" bash scripts/run.sh "$1" test)
  [[ "$result" == "$2" ]]
}
check default deepseek/deepseek-v4.1-flash-1214
check batch qwen/qwen4-35b-a3b
check free meta/muse-ember-1.1:free
check vendor/explicit vendor/explicit
