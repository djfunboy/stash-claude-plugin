#!/bin/sh
# Stash UI check: hooks that make a coding agent look at the running app after it changes UI.
#
#   a new user turn       forget earlier notes (an interrupted turn never reaches its stop)
#   after a file edit     note the edited file when the user would see it (views, styles, templates)
#   after capture_now     forget the noted files: the agent has looked
#   when the agent stops  if files are still noted, ask it once to look before it finishes
#
# Claude Code and Codex: UserPromptSubmit + PostToolUse + Stop.
# Cursor: beforeSubmitPrompt + afterFileEdit + afterMCPExecution + stop.
# Never loops: a stop that follows a stop-hook continuation always goes through, and every stop
# clears the notes. No network. Reads only the hook input, the edited files' first lines and
# Stash's own settings; writes only a per-session note, and a copy of the input while it runs,
# under TMPDIR. Any error lets the agent stop.
#
# Usage: stash-ui-check.sh [settings]
#   settings  installed by the Stash app; steps aside while the Stash plugin for Claude Code is
#             enabled, so the plugin's copy of this script runs alone.

STASH_SOCKET="$HOME/Library/Application Support/Stash/mcp.sock"
STASH_PREFS="$HOME/Library/Preferences/ai.gostash.stash.plist"
umask 077

# The input can be megabytes (a Write carries the whole file), so it goes to a file, not a variable.
# It sits beside the notes, so the stale-note sweep also takes one left by a killed hook.
notes="${TMPDIR:-/tmp}/stash-ui-check"
mkdir -p "$notes" 2>/dev/null || exit 0
input=$(mktemp "$notes/.input.XXXXXX" 2>/dev/null) || exit 0
trap 'rm -f "$input"' EXIT
cat > "$input" 2>/dev/null || exit 0
# Agents send the top-level fields before the tool's input and output.
head=$(head -c 65536 "$input")

# First value of a top-level string field. Escaped quotes inside other values never match.
# grep -o scans in linear time; a greedy sed over a large input does not.
field() {
    printf '%s\n' "$head" | grep -oE "[{,][[:space:]]*\"$1\"[[:space:]]*:[[:space:]]*\"[^\"\\\\]*\"" |
        head -n 1 | sed 's/^[^:]*:[[:space:]]*"//; s/"$//'
}

if [ "$1" = settings ]; then
    for file in "${CLAUDE_CONFIG_DIR:-$HOME/.claude}/settings.json" \
                "${CLAUDE_PROJECT_DIR:-.}/.claude/settings.json" \
                "${CLAUDE_PROJECT_DIR:-.}/.claude/settings.local.json"; do
        [ -f "$file" ] && grep -Eq '"stash@stash"[[:space:]]*:[[:space:]]*true' "$file" 2>/dev/null && exit 0
    done
fi

event=$(field hook_event_name)
session=$(field session_id)
[ -n "$session" ] || session=$(field conversation_id)
session=$(printf '%s' "$session" | tr -cd 'A-Za-z0-9_.-')
[ -n "$session" ] || exit 0
note="$notes/$session"

# Files the user would see, as base names, one per line. Paths come in on stdin.
visible() {
    /usr/bin/awk '
    function visible(path,   p, base, line, found) {
        p = tolower(path)
        if (p ~ /(^|\/)([a-z0-9_-]*tests|tests?|__tests__|specs?|e2e|fixtures?|node_modules|dist|\.build|deriveddata)\//) return 0
        # Build output, lowercase only: a capitalised Build/ folder is usually where projects live.
        if (path ~ /(^|\/)build\//) return 0
        base = p
        sub(/.*\//, "", base)
        if (base ~ /(^test_|[._-](test|spec)\.[a-z0-9]+$|tests?\.swift$)/) return 0
        if (base ~ /\.(html?|css|scss|sass|less|styl|tsx|jsx|vue|svelte|astro|xib|storyboard|xcstrings|strings|erb|hbs|ejs|njk|liquid|twig|jinja2?|cshtml|razor)$/) return 1
        if (p ~ /\.xcassets\//) return 1
        if (base ~ /\.(js|mjs|cjs|ts|mts)$/)
            return p ~ /(^|\/)(components?|pages|views?|ui|renderer|frontend|client|public|static|layouts?|widgets?|screens?|js|app|routes|scripts)\//
        if (base ~ /\.swift$/) {
            if (base ~ /(view|window|screen|controller|sheet|panel|popover|menu|cell|button|style|theme|overlay|toolbar|scene)/) return 1
            if (p ~ /(^|\/)(views?|ui|screens?|windows?|components?)\//) return 1
            found = 0
            while ((getline line < path) > 0)
                if (line ~ /^[ \t]*(@[A-Za-z]+[ \t]+)*import[ \t]+(SwiftUI|UIKit|AppKit|Cocoa)/) { found = 1; break }
            close(path)
            return found
        }
        return 0
    }
    { sub(/[ \t\r]+$/, "") }
    $0 != "" && visible($0) { base = $0; sub(/.*\//, "", base); print base }'
}

case $event in
UserPromptSubmit|beforeSubmitPrompt)
    # A new turn. An interrupted turn skips the stop hook, so its notes end here.
    rm -f "$note"
    [ "$event" = beforeSubmitPrompt ] && printf '{"continue":true}\n'
    exit 0 ;;
PostToolUse|afterFileEdit|afterMCPExecution)
    tool=$(field tool_name)
    case $tool in
    *capture_now)
        # Stash's own tool: namespaced with stash (Claude Code, Codex), or bare with server "stash"
        # or no server name (Cursor). Only a capture that worked counts: Stash's reply carries
        # a captureId, and a failure (no window yet, several windows) sets isError.
        server=$(field mcp_server_name)
        case "$tool" in
        *__capture_now) case "$tool" in *stash*) ;; *) exit 0 ;; esac ;;
        *) case "$server" in ""|*stash*) ;; *) exit 0 ;; esac ;;
        esac
        grep -q 'captureId' "$input" 2>/dev/null || exit 0
        grep -Eq '\\?"is_?[Ee]rror\\?"[[:space:]]*:[[:space:]]*true' "$input" 2>/dev/null && exit 0
        rm -f "$note"
        exit 0 ;;
    Edit|Write|MultiEdit|apply_patch|"") ;;
    *) exit 0 ;;
    esac
    cwd=$(field cwd)
    [ -n "$cwd" ] && cd "$cwd" 2>/dev/null
    # Claude Code and Cursor name the file. A Codex patch names each file it adds, updates or
    # moves to; its text is read only when the input names no file, so edited text never counts.
    paths=$(grep -oE '[{,][[:space:]]*"file_path"[[:space:]]*:[[:space:]]*"[^"\\]*"' "$input" |
        sed 's/.*:[[:space:]]*"//; s/"$//')
    if [ -z "$paths" ]; then
        paths=$(grep -oE '\*\*\* (Add File|Update File|Move to): [^\\"]*' "$input" |
            sed 's/^\*\*\* [A-Za-z ]*: //')
    fi
    changed=$(printf '%s\n' "$paths" | visible)
    if [ -n "$changed" ]; then
        printf '%s\n' "$changed" >> "$note"
    fi
    exit 0 ;;
Stop|stop) ;;
*) exit 0 ;;
esac

# Stop: take the notes, so the next stop starts clean whatever happens below.
changed=""
if [ -f "$note" ]; then
    changed=$(/usr/bin/awk '!seen[$0]++' "$note" 2>/dev/null)
    rm -f "$note"
fi
find "$notes" -type f -mtime +1 -delete 2>/dev/null
[ -n "$changed" ] || exit 0

# Continuing because of a stop hook already, or Cursor's follow-up already sent, or an aborted run.
printf '%s' "$head" | grep -Eq '"stop_hook_active"[[:space:]]*:[[:space:]]*true' && exit 0
printf '%s' "$head" | grep -Eq '"loop_count"[[:space:]]*:[[:space:]]*[1-9]' && exit 0
if [ "$event" = stop ]; then
    status=$(field status)
    [ -z "$status" ] || [ "$status" = completed ] || exit 0
fi

# Stash is not running, or the user turned Agent Screenshots off: nothing to look with.
[ -e "$STASH_SOCKET" ] || exit 0
[ "$(/usr/bin/plutil -extract aiDevModeEnabled raw -o - "$STASH_PREFS" 2>/dev/null)" = false ] && exit 0

names=$(printf '%s\n' "$changed" | /usr/bin/awk '
    { gsub(/[^A-Za-z0-9._ +-]/, "") }
    $0 != "" { n++; if (n <= 3) list = list (n > 1 ? ", " : "") $0 }
    END { if (n > 3) list = list " and " (n - 3) " more"; print list }')
reason="Stash: you changed UI ($names) and have not looked at it since. Before you finish, rebuild and relaunch the app (or reload the page) as this project's rules allow, call the Stash capture_now tool on its window, and check the change is really there. Fix and look again if it is not. If the app cannot run here, say so in one line and finish."

if [ "$event" = stop ]; then
    printf '{"followup_message":"%s"}\n' "$reason"
else
    printf '{"decision":"block","reason":"%s"}\n' "$reason"
fi
exit 0
