# Claude Code Desktop Notifications (macOS)

Get desktop notifications when Claude needs your attention (questions, plans, permission requests, task completion). Clicking a notification focuses the VS Code window running the project and jumps to the correct Claude session tab.

macOS only. Scoped to Claude sessions hosted inside VS Code; if you run Claude in Ghostty/iTerm/Terminal, the helper exits silently so those terminals' own notification systems aren't duplicated.

## Prerequisites

```sh
brew install vjeantet/tap/alerter jq
```

- [alerter](https://github.com/vjeantet/alerter) — persistent macOS notifications with click handling
- [jq](https://jqlang.org) — parsing the JSON payload Claude pipes to hooks

If you use the VS Code-specific tab focusing, also make sure the `code` CLI is on your PATH (Command Palette → "Shell Command: Install 'code' command in PATH").

## Install the helper

Create `~/.claude/bin/notify.sh`:

```sh
#!/bin/sh
# Desktop notifier for Claude Code hooks.
# Reads the hook JSON payload from stdin, derives a rich notification from
# hook_event_name + tool context, and focuses the correct VS Code tab on click.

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
```

Then make it executable:

```sh
chmod +x ~/.claude/bin/notify.sh
```

## Register the hooks

Add this `hooks` block to your user-level `~/.claude/settings.json` (merge with whatever's already there):

```json
{
  "hooks": {
    "PreToolUse": [
      { "matcher": "AskUserQuestion", "hooks": [{ "type": "command", "command": "~/.claude/bin/notify.sh" }] },
      { "matcher": "ExitPlanMode",    "hooks": [{ "type": "command", "command": "~/.claude/bin/notify.sh" }] }
    ],
    "PermissionRequest": [
      { "matcher": "", "hooks": [{ "type": "command", "command": "~/.claude/bin/notify.sh" }] }
    ],
    "Stop": [
      { "matcher": "", "hooks": [{ "type": "command", "command": "~/.claude/bin/notify.sh" }] }
    ]
  }
}
```

User settings apply to every project automatically.

## Activate

Hooks are loaded when a Claude Code session starts, so **close any active Claude sessions and start a new one** after editing `settings.json`.

## What you get

| Event | Title | Body preview |
|---|---|---|
| AskUserQuestion | "Claude has a question" | the question itself |
| ExitPlanMode | "Plan ready for review" | first body line of the plan |
| PermissionRequest | "Permission required" | the command / file path / action awaiting approval |
| Stop | "Task completed" | Claude's last message, truncated |

Clicking a notification focuses the VS Code window that has the project folder open, then opens the specific Claude session tab via URL scheme.

Notifications are suppressed when VS Code is already frontmost, so you won't be nagged while you're already looking at it. The helper also exits silently when Claude is running in a non-VS-Code host (Ghostty, iTerm, Terminal) so their own notification systems aren't duplicated.

## Optional tweaks

- **Too-noisy permission requests** (if your `permission_mode` is `bypassPermissions` or `acceptEdits`, many requests auto-accept but still fire the hook): add this early in `notify.sh`:

    ```sh
    MODE=$(printf '%s' "$PAYLOAD" | jq -r '.permission_mode // empty')
    if [ "$EVENT" = "PermissionRequest" ] && { [ "$MODE" = "bypassPermissions" ] || [ "$MODE" = "acceptEdits" ]; }; then
      exit 0
    fi
    ```

- **Custom sound**: add `--sound default` (or any sound name from System Settings > Sound > Sound Effects) to the `alerter` call.

## Troubleshooting

- **No notifications appear**: run `command -v alerter jq` to verify installs. Run the helper manually with a fake payload: `echo '{"hook_event_name":"Stop","cwd":"/tmp","last_assistant_message":"test"}' | ~/.claude/bin/notify.sh`. If that fires a notification when you're not frontmost on your terminal, the helper is fine and the issue is hook wiring; restart your Claude Code session.
- **Clicking opens a new Claude tab instead of focusing the existing one**: known limitation of the VS Code extension when a different window is frontmost. The helper mitigates this with `code "$CWD"` first, but it's best-effort.
- **No notifications outside VS Code**: intentional. The helper exits silently for non-VS-Code hosts since most terminals have their own notification systems. If you want it to fire in another host too, remove the early exit near the top of `notify.sh`.
