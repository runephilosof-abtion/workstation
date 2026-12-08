#!/usr/bin/env bash
# claude-terminal-title, fed hook input as Claude Code sends it, writing to a
# plain file (CLAUDE_TERMINAL_TITLE_TTY) instead of a terminal. The title
# request runs in the foreground against a stub claude that logs what it got.
set -uo pipefail
cd "$(dirname "$0")"
source lib/assert.sh

REPO_ROOT=$(cd .. && pwd -P)
SCRIPT=$REPO_ROOT/roles/claude-code/files/claude-terminal-title

setup() {
  SANDBOX=$(mktemp -d)
  export CLAUDE_TERMINAL_TITLE_TTY=$SANDBOX/tty
  export CLAUDE_PROJECT_DIR=/home/dev/repos/workstation
  export XDG_STATE_HOME=$SANDBOX/state
  export CLAUDE_TERMINAL_TITLE_FOREGROUND=1
  export CLAUDE_TERMINAL_TITLE_CLAUDE=$SANDBOX/claude
  export STUB_TITLE="Speed up invoice export"
  unset CLAUDE_TERMINAL_TITLE_CHILD
  cat > "$CLAUDE_TERMINAL_TITLE_CLAUDE" <<'STUB'
#!/usr/bin/env bash
{ printf '%s\n' "$*"; cat; } > "${CLAUDE_TERMINAL_TITLE_TTY%/*}/claude.log"
printf '%s\n' "$STUB_TITLE"
STUB
  chmod +x "$CLAUDE_TERMINAL_TITLE_CLAUDE"
  TRANSCRIPT=$SANDBOX/session.jsonl
  printf '{"type":"user","cwd":"%s"}\n' "$CLAUDE_PROJECT_DIR" > "$TRANSCRIPT"
}

teardown() { rm -rf "$SANDBOX"; }

# hook EVENT: run the hook for EVENT and print the title it set last; what
# the hook printed for Claude Code goes to $SANDBOX/out.
hook() {
  : > "$CLAUDE_TERMINAL_TITLE_TTY"
  printf '{"hook_event_name":"%s","session_id":"s1","cwd":"/elsewhere","transcript_path":"%s"}' \
    "$1" "$TRANSCRIPT" | "$SCRIPT" > "$SANDBOX/out"
  local status=$?
  sed -e 's/\x07/\n/g' "$CLAUDE_TERMINAL_TITLE_TTY" | sed -n 's/^\x1b\]0;//p' | tail -1
  return "$status"
}

# A first turn in which the user only pastes a link and Claude reads the task.
link_turn() {
  cat >> "$TRANSCRIPT" <<'JSONL'
{"type":"user","message":{"role":"user","content":"https://app.asana.com/0/1/2"}}
{"type":"assistant","message":{"content":[{"type":"tool_use","name":"get_task","input":{"task":"2"}}]}}
{"type":"user","message":{"content":[{"type":"tool_result","content":[{"type":"text","text":"Task: Invoice export takes 40 seconds"}]}]}}
{"type":"assistant","message":{"content":[{"type":"text","text":"The export is slow because it loads every line."}]}}
JSONL
}

echo "a new session shows the project folder alone"
setup
OUT=$(hook SessionStart); STATUS=$?
assert_eq "exits zero" 0 "$STATUS"
assert_eq "idle glyph and folder" "✳ workstation" "$OUT"
assert_eq "as an OSC 0 title sequence" "$(printf '\033]0;✳ workstation\a')" "$(cat "$CLAUDE_TERMINAL_TITLE_TTY")"
teardown

echo "the generated topic follows the folder"
setup
printf '{"type":"ai-title","aiTitle":"Fix the build","sessionId":"x"}\n' >> "$TRANSCRIPT"
assert_eq "busy while Claude works on a prompt" "◐ workstation · Fix the build" "$(hook UserPromptSubmit)"
assert_eq "idle once it stops" "✳ workstation · Fix the build" "$(hook Stop)"
assert_eq "idle while it waits for you" "✳ workstation · Fix the build" "$(hook Notification)"
teardown

echo "/rename wins over a topic generated later"
setup
printf '{"type":"custom-title","customTitle":"Release prep"}\n{"type":"ai-title","aiTitle":"Fix the build"}\n' >> "$TRANSCRIPT"
assert_eq "shows the custom title" "✳ workstation · Release prep" "$(hook Stop)"
teardown

echo "without a generated topic, the hook makes a title at the end of the first turn"
setup
link_turn
assert_eq "shows it once Claude stops" "✳ workstation · $STUB_TITLE" "$(hook Stop)"
LOG=$(cat "$SANDBOX/claude.log")
assert_contains "asks Haiku" "$LOG" "-p --model haiku"
assert_contains "loads no settings, so no hooks" "$LOG" "--setting-sources  --strict-mcp-config --tools"
assert_contains "sends the tool output Claude read" "$LOG" "Tool output: Task: Invoice export takes 40 seconds"
assert_contains "and Claude's reply" "$LOG" "Claude: The export is slow"
assert_eq "keeps it while Claude works" "◐ workstation · $STUB_TITLE" "$(hook UserPromptSubmit)"
assert_eq "hands it to Claude Code at the next prompt" \
  "{\"hookSpecificOutput\": {\"hookEventName\": \"UserPromptSubmit\", \"sessionTitle\": \"$STUB_TITLE\"}}" \
  "$(cat "$SANDBOX/out")"
printf '{"type":"custom-title","customTitle":"%s"}\n' "$STUB_TITLE" >> "$TRANSCRIPT"
hook UserPromptSubmit > /dev/null
assert_eq "only once" "" "$(cat "$SANDBOX/out")"
rm "$SANDBOX/claude.log"
hook Stop > /dev/null
assert_file_absent "asks nothing after the second turn" "$SANDBOX/claude.log"
export STUB_TITLE="Stream the invoice export"
assert_eq "asks again after the third turn" "✳ workstation · Stream the invoice export" "$(hook Stop)"
assert_eq "the new title replaces its own earlier one" "◐ workstation · Stream the invoice export" \
  "$(hook UserPromptSubmit)"
assert_contains "and goes to Claude Code" "$(cat "$SANDBOX/out")" '"sessionTitle": "Stream the invoice export"'
teardown

echo "a /rename of your own is never replaced"
setup
link_turn
printf '{"type":"custom-title","customTitle":"Release prep"}\n' >> "$TRANSCRIPT"
assert_eq "shows the rename" "✳ workstation · Release prep" "$(hook Stop)"
assert_file_absent "asks for no title" "$SANDBOX/claude.log"
teardown

echo "a /rename after the hook made a title wins"
setup
link_turn
hook Stop > /dev/null
hook UserPromptSubmit > /dev/null
printf '{"type":"custom-title","customTitle":"%s"}\n{"type":"custom-title","customTitle":"Release prep"}\n' \
  "$STUB_TITLE" >> "$TRANSCRIPT"
hook Stop > /dev/null
assert_eq "shows the rename" "◐ workstation · Release prep" "$(hook UserPromptSubmit)"
assert_eq "hands Claude Code nothing" "" "$(cat "$SANDBOX/out")"
rm -f "$SANDBOX/claude.log"
hook Stop > /dev/null
assert_file_absent "and asks for no new title after the third turn" "$SANDBOX/claude.log"
teardown

echo "a session Claude Code titled before keeps its topic"
setup
link_turn
printf '{"type":"ai-title","aiTitle":"Fix the build"}\n' >> "$TRANSCRIPT"
assert_eq "shows the topic" "✳ workstation · Fix the build" "$(hook Stop)"
assert_file_absent "asks for no title" "$SANDBOX/claude.log"
teardown

echo "a failed title request leaves the folder alone"
setup
link_turn
printf '#!/bin/sh\nexit 1\n' > "$CLAUDE_TERMINAL_TITLE_CLAUDE"
assert_eq "folder only" "✳ workstation" "$(hook Stop)"
teardown

echo "the title request's own claude run does nothing"
setup
: > "$CLAUDE_TERMINAL_TITLE_TTY"
echo '{"hook_event_name":"SessionStart"}' | CLAUDE_TERMINAL_TITLE_CHILD=1 "$SCRIPT"
assert_eq "writes no title" "" "$(cat "$CLAUDE_TERMINAL_TITLE_TTY")"
teardown

echo "control characters in a title cannot end the escape sequence early"
setup
printf '{"type":"ai-title","aiTitle":"Fix\\u0007 the\\u001b build"}\n' >> "$TRANSCRIPT"
assert_eq "they are dropped" "✳ workstation · Fix the build" "$(hook Stop)"
teardown

echo "without CLAUDE_PROJECT_DIR the hook's cwd names the folder"
setup
unset CLAUDE_PROJECT_DIR
assert_eq "folder of cwd" "✳ elsewhere" "$(hook SessionStart)"
teardown

echo "bad input changes nothing and does not fail the hook"
setup
: > "$CLAUDE_TERMINAL_TITLE_TTY"
echo 'not json' | "$SCRIPT"; STATUS=$?
assert_eq "exits zero" 0 "$STATUS"
assert_eq "writes no title" "" "$(cat "$CLAUDE_TERMINAL_TITLE_TTY")"
teardown

finish
