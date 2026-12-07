#!/usr/bin/env bash
# claude-terminal-title, fed hook input as Claude Code sends it, writing to a
# plain file (CLAUDE_TERMINAL_TITLE_TTY) instead of a terminal.
set -uo pipefail
cd "$(dirname "$0")"
source lib/assert.sh

REPO_ROOT=$(cd .. && pwd -P)
SCRIPT=$REPO_ROOT/roles/claude-code/files/claude-terminal-title

setup() {
  SANDBOX=$(mktemp -d)
  export CLAUDE_TERMINAL_TITLE_TTY=$SANDBOX/tty
  export CLAUDE_PROJECT_DIR=/home/dev/repos/workstation
  TRANSCRIPT=$SANDBOX/session.jsonl
  printf '{"type":"user","cwd":"%s"}\n' "$CLAUDE_PROJECT_DIR" > "$TRANSCRIPT"
}

teardown() { rm -rf "$SANDBOX"; }

# hook EVENT: run the hook for EVENT and print the title it set.
hook() {
  : > "$CLAUDE_TERMINAL_TITLE_TTY"
  printf '{"hook_event_name":"%s","cwd":"/elsewhere","transcript_path":"%s"}' "$1" "$TRANSCRIPT" \
    | "$SCRIPT"
  local status=$?
  sed -e 's/^\x1b\]0;//' -e 's/\x07$//' "$CLAUDE_TERMINAL_TITLE_TTY"
  return "$status"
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
