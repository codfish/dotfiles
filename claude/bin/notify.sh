#!/bin/sh
# Desktop notifier for Claude Code hooks.
# Reads the hook JSON payload from stdin, derives a rich notification from
# hook_event_name + tool context, and focuses the correct VS Code tab on click.
#
# Usage in settings.json hooks:
#   "command": "~/.claude/bin/notify.sh"

set -e

HOST_BUNDLE="${__CFBundleIdentifier:-com.apple.Terminal}"

# Scoped to VS Code only. Other terminals (Ghostty, iTerm) have their own
# notification systems that would double up with this.
if [ "$HOST_BUNDLE" != "com.microsoft.VSCode" ]; then
  exit 0
fi

# Skip if VS Code is already frontmost.
FRONT=$(osascript -e 'tell application "System Events" to get bundle identifier of first process whose frontmost is true' 2>/dev/null || true)
if [ "$FRONT" = "$HOST_BUNDLE" ]; then
  exit 0
fi

# Kill any lingering alerter from a previous hook invocation so we never
# accumulate zombie processes (alerter leaks memory when left running).
pkill -f "alerter.*--title.*Claude Code" 2>/dev/null || true

PAYLOAD=$(cat)
[ -n "$PAYLOAD" ] || exit 0

jqr() { printf '%s' "$PAYLOAD" | jq -r "$1 // empty"; }

truncate_to() {
  MAX=$1
  awk -v max="$MAX" '{
    gsub(/\r/,"");
    if (length($0) > max) print substr($0, 1, max - 1) "…";
    else print $0;
    exit
  }'
}

SESSION_ID=$(jqr '.session_id')
CWD=$(jqr '.cwd')
[ -n "$CWD" ] || CWD="$PWD"
PROJECT=$(basename "$CWD")
EVENT=$(jqr '.hook_event_name')
TOOL=$(jqr '.tool_name')
MODE=$(jqr '.permission_mode')

# Skip permission requests that auto-accept (session already moved on).
if [ "$EVENT" = "PermissionRequest" ] && { [ "$MODE" = "bypassPermissions" ] || [ "$MODE" = "acceptEdits" ]; }; then
  exit 0
fi

# Skip PermissionRequest for tools that already fired a richer PreToolUse notification.
if [ "$EVENT" = "PermissionRequest" ] && { [ "$TOOL" = "AskUserQuestion" ] || [ "$TOOL" = "ExitPlanMode" ]; }; then
  exit 0
fi

TITLE="Claude Code"
SUBTITLE="$PROJECT"
MESSAGE=""

case "$EVENT" in
  PreToolUse)
    case "$TOOL" in
      AskUserQuestion)
        TITLE="Claude has a question"
        MESSAGE=$(jqr '.tool_input.questions[0].question' | truncate_to 180)
        ;;
      ExitPlanMode)
        TITLE="Plan ready for review"
        MESSAGE=$(jqr '.tool_input.plan' | awk '
          /^[[:space:]]*$/ { next }
          /^#/ { next }
          { print; exit }
        ' | truncate_to 180)
        [ -n "$MESSAGE" ] || MESSAGE="Plan is ready to review"
        ;;
      *)
        TITLE="Claude: ${TOOL:-action}"
        MESSAGE="awaiting input"
        ;;
    esac
    ;;
  PermissionRequest)
    TITLE="Permission required"
    case "$TOOL" in
      Bash)
        MESSAGE="Bash: $(jqr '.tool_input.command' | truncate_to 160)"
        ;;
      Read|Write|Edit|NotebookEdit)
        MESSAGE="$TOOL: $(jqr '.tool_input.file_path' | truncate_to 160)"
        ;;
      AskUserQuestion)
        MESSAGE=$(jqr '.tool_input.questions[0].question' | truncate_to 160)
        ;;
      ExitPlanMode)
        MESSAGE="Plan ready for review"
        ;;
      *)
        MESSAGE="${TOOL:-tool} requires approval"
        ;;
    esac
    ;;
  Stop)
    TITLE="Task completed"
    MESSAGE=$(jqr '.last_assistant_message' | truncate_to 200)
    [ -n "$MESSAGE" ] || MESSAGE="Claude is done"
    ;;
  *)
    TITLE="Claude Code"
    MESSAGE="${EVENT:-event} in $PROJECT"
    ;;
esac

# Fire alerter in a backgrounded subshell so the hook returns immediately.
(
  RESULT=$(alerter \
    --title "$TITLE" \
    --subtitle "$SUBTITLE" \
    --message "$MESSAGE" \
    --sender "$HOST_BUNDLE" \
    --timeout 300 \
    2>/dev/null) || exit 0

  [ "$RESULT" = "@CONTENTCLICKED" ] || exit 0

  # Resolve the VS Code workspace root from $CWD. When Claude's cwd is inside
  # a .claude/worktrees/ path the chat tab typically lives in the parent repo's
  # window, not the worktree's. Strip the worktree suffix first, then walk up
  # to the nearest git root.
  TARGET="$CWD"
  case "$TARGET" in
    */.claude/worktrees/*)
      TARGET="${TARGET%%/.claude/worktrees/*}"
      ;;
  esac
  probe="$TARGET"
  while [ "$probe" != "/" ] && [ -n "$probe" ]; do
    if ls "$probe"/*.code-workspace >/dev/null 2>&1 || [ -d "$probe/.git" ] || [ -f "$probe/.git" ]; then
      TARGET="$probe"
      break
    fi
    probe=$(dirname "$probe")
  done

  # Activate the workspace window first, then let the extension swap to the
  # session's tab inside that now-active window via the URL scheme.
  if command -v code >/dev/null 2>&1; then
    code "$TARGET" >/dev/null 2>&1 || true
    sleep 0.15
  fi
  if [ -n "$SESSION_ID" ]; then
    open "vscode://anthropic.claude-code/open?session=$SESSION_ID"
  else
    open -b com.microsoft.VSCode
  fi
) >/dev/null 2>&1 &

exit 0
