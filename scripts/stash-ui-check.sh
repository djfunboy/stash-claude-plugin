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
# Antigravity: PreInvocation (the first model call of a turn) + PostToolUse + Stop.
# Never loops: a stop that follows a stop-hook continuation always goes through, and every stop
# clears the notes. No network. Reads only the hook input, the edited files' first lines and
# Stash's own settings; writes only a per-session note, and a copy of the input while it runs,
# in the user's private Stash cache, plus (for Codex) one small file telling Stash its hooks run. Any error lets the
# agent stop.
#
# Two copies: the Stash app ships this file, and the Stash AI plugin for Claude Code ships it
# without the lines between the "app-only" markers (the settings mode, which reads Claude Code's
# settings files). Everything else is the same, byte for byte: make the plugin copy by deleting
# each marked block, markers included.
#
# Usage: stash-ui-check.sh [codex KEY | antigravity]
#   codex     installed by the Stash app for Codex, which runs a new hook only after the user
#             trusts it in /hooks. KEY names the Codex home whose hooks.json holds this command.
#             The first real Codex event marks codex.hook-seen.v2.KEY, so Stash shows that Codex
#             home as connected only once its check really runs.
#   antigravity installed by the Stash app in ~/.gemini/config/hooks.json (Antigravity's App, CLI
#             and IDE). Antigravity reads every hook's output as one JSON object, so this mode
#             always prints one: {} or the stop decision.

# The installer and hook use the same descriptor-based private folder validation.
if [ "$1" = --private-setup-source ]; then
    printf '%s\n' 'ObjC.import("Foundation")
ObjC.bindFunction("open", ["int", ["char *", "int"]])
ObjC.bindFunction("mkdir", ["int", ["char *", "unsigned int"]])
ObjC.bindFunction("fchdir", ["int", ["int"]])
ObjC.bindFunction("fchmod", ["int", ["int", "unsigned short"]])
ObjC.bindFunction("close", ["int", ["int"]])
ObjC.bindFunction("getuid", ["unsigned int", []])
ObjC.bindFunction("renamex_np", ["int", ["char *", "char *", "unsigned int"]])
ObjC.bindFunction("unlink", ["int", ["char *"]])
ObjC.bindFunction("__error", ["int *", []])
ObjC.bindFunction("acl_get_fd_np", ["void *", ["int", "unsigned int"]])
ObjC.bindFunction("acl_valid", ["int", ["void *"]])
ObjC.bindFunction("acl_get_entry", ["int", ["void *", "int", "void **"]])
ObjC.bindFunction("acl_get_tag_type", ["int", ["void *", "unsigned int *"]])
ObjC.bindFunction("acl_free", ["int", ["void *"]])
const NOFOLLOW = 0x100, DIRECTORY = 0x100000
const manager = $.NSFileManager.defaultManager
const attrsAt = name => manager.attributesOfItemAtPathError(name, null)
const permissions = attrs => ObjC.unwrap(attrs.objectForKey($.NSFilePosixPermissions))
const owner = attrs => ObjC.unwrap(attrs.objectForKey($.NSFileOwnerAccountID))
function hasSafeSetupACL(fd) {
    const ACL_TYPE_EXTENDED = 0x100, ACL_EXTENDED_DENY = 2
    const ACL_FIRST_ENTRY = 0, ACL_NEXT_ENTRY = -1
    const ENOENT = 2, EINVAL = 22
    const errno = $.__error()
    errno[0] = 0
    const acl = $.acl_get_fd_np(fd, ACL_TYPE_EXTENDED)
    const readError = errno[0]
    try {
        if ($.acl_valid(acl) !== 0) return readError === ENOENT
        const entry = Ref(), tag = Ref()
        for (let selector = ACL_FIRST_ENTRY; ; selector = ACL_NEXT_ENTRY) {
            errno[0] = 0
            // Darwin returns EINVAL at the end of a valid ACL.
            if ($.acl_get_entry(acl, selector, entry) !== 0) return errno[0] === EINVAL
            if ($.acl_get_tag_type(entry[0], tag) !== 0 || tag[0] !== ACL_EXTENDED_DENY) return false
        }
    } finally {
        $.acl_free(acl)
    }
}
function enterDirectory(name, create, policy, repairLegacy = false) {
    let fd = $.open(name, DIRECTORY | NOFOLLOW)
    if (fd < 0 && create) {
        $.mkdir(name, 0o700)
        fd = $.open(name, DIRECTORY | NOFOLLOW)
    }
    if (fd < 0) throw Error("Cannot open setup directory")
    try {
        if ($.fchdir(fd) !== 0) throw Error("Cannot enter setup directory")
        if (policy) {
            const attrs = attrsAt(".")
            const mode = permissions(attrs)
            if (owner(attrs) !== $.getuid() || (mode & 0o022))
                throw Error("Unsafe setup directory")
            if (policy === "private" && name === "agent-setup" && !hasSafeSetupACL(fd))
                throw Error("Unsafe setup directory")
            if (policy === "private" && mode !== 0o700) {
                // Older Stash created agent-setup with standard user directory permissions.
                // Repair only when removing permissions from that same directory.
                if (!repairLegacy || (mode & ~0o755) || (mode & 0o700) !== 0o700 || $.fchmod(fd, 0o700) !== 0)
                    throw Error("Unsafe setup directory")
            }
        }
    } finally {
        $.close(fd)
    }
}
function privateSetup(home) {
    if (!home.startsWith("/") || home === "/") throw Error("Expected an absolute home")
    enterDirectory(home, false, "parent")
    for (const name of ["Library", "Application Support", "Stash"]) enterDirectory(name, true, "parent")
    enterDirectory("agent-setup", true, "private", true)
    const root = $.open(".", DIRECTORY | NOFOLLOW)
    if (root < 0) throw Error("Cannot open private setup directory")
    try {
        for (const name of ["state", "backups", "ui-check"]) {
            enterDirectory(name, true, "private")
            if ($.fchdir(root) !== 0) throw Error("Cannot return to private setup directory")
        }
    } finally {
        $.close(root)
    }
}
// c8e54413 put removal flags directly below agent-setup. Import a safe file once;
// other objects still mean opt-out, but are never read or modified.
function importRemoval(profile) {
    if (!profile) return ""
    if (!/^(?:claude|cursor|desktop|antigravity|codex\.[0-9a-f]{16})$/.test(profile))
        throw Error("Invalid profile marker")
    const flag = profile + ".check-removed"
    const legacy = attrsAt(flag)
    if (legacy.isNil()) return ""
    const regular = attrs => ObjC.unwrap(attrs.objectForKey($.NSFileType)) === "NSFileTypeRegular"
    if (!regular(legacy) || owner(legacy) !== $.getuid()) return "opted-out"
    const fd = $.open(flag, NOFOLLOW | 4) // O_NONBLOCK
    if (fd < 0) return "opted-out"
    try {
        const opened = attrsAt("/dev/fd/" + fd)
        if (!regular(opened) || owner(opened) !== $.getuid()) return "opted-out"
        enterDirectory("state", false, "private")
        const receipt = flag + ".imported"
        if (!attrsAt(receipt).isNil()) return ""
        if (attrsAt(flag).isNil()) {
            const temp = ".removal-" + ObjC.unwrap($.NSUUID.UUID.UUIDString)
            const data = $.NSFileHandle.alloc.initWithFileDescriptorCloseOnDealloc(fd, false).readDataToEndOfFile
            try {
                if (!data.writeToFileAtomically(temp, false) ||
                    ($.renamex_np(temp, flag, 4) !== 0 && attrsAt(flag).isNil()))
                    return "opted-out"
            } finally {
                $.unlink(temp)
            }
        }
        if ($.mkdir(receipt, 0o700) !== 0 && attrsAt(receipt).isNil()) return "opted-out"
        return ""
    } finally {
        $.close(fd)
    }
}
'
    exit 0
fi

agent_mode="$1"
input=""
answered=""
finish() {
    [ -z "$input" ] || rm -f "$input"
    if [ "$agent_mode" = antigravity ] && [ -z "$answered" ]; then printf '{}\n'; fi
}
trap finish EXIT

STASH_SOCKET="$HOME/Library/Application Support/Stash/mcp.sock"
STASH_PREFS="$HOME/Library/Preferences/ai.gostash.stash.plist"
umask 077
setup="$HOME/Library/Application Support/Stash/agent-setup"
notes="$setup/ui-check"

# Keep privateSetup's directory checks without starting JXA for an existing setup.
setup_is_private() {
    case "$HOME" in /|[!/]*) return 1 ;; esac
    for folder in "$HOME" "$HOME/Library" "$HOME/Library/Application Support" "${setup%/*}" \
        "$setup" "$setup/state" "$setup/backups" "$notes"; do
        [ -d "$folder" ] && [ ! -L "$folder" ] && [ -O "$folder" ] || return 1
    done

    # stat prints one octal mode per directory. The first four are parent directories.
    modes=$(/usr/bin/stat -f '%Lp' "$HOME" "$HOME/Library" "$HOME/Library/Application Support" \
        "${setup%/*}" "$setup" "$setup/state" "$setup/backups" "$notes" 2>/dev/null) || return 1
    set -- $modes
    [ "$#" -eq 8 ] && [ "$(( (0$1 | 0$2 | 0$3 | 0$4) & 022 ))" -eq 0 ] &&
        [ "$5 $6 $7 $8" = '700 700 700 700' ]
}

if ! setup_is_private; then
    {
        /bin/sh "$0" --private-setup-source
        printf '%s\n' 'function run([home]) { privateSetup(home) }'
    } | /usr/bin/osascript -l JavaScript - "$HOME" >/dev/null 2>&1 || exit 0
fi

# Stage event input beside session notes, inside the private home rather than TMPDIR.
input=$(mktemp "$notes/.input.XXXXXX" 2>/dev/null) || { input=""; exit 0; }
cat > "$input" 2>/dev/null || exit 0
# Agents send the top-level fields before the tool's input and output.
head=$(head -c 65536 "$input")

# Codex: record that this Codex home's hook runs, only from an event Codex sent. The whole input
# must parse as one of the events Stash registers, with the fields Codex always sends
# (codex-rs/hooks/schema/generated, rust-v0.173.0). Empty or other input records nothing.
key="$2"
case $key in *[!0-9a-f]*) key="" ;; esac
if [ "$1" = codex ] && [ ${#key} -eq 16 ]; then
    seen="$setup/state/codex.hook-seen.v2.$key"
    if { [ ! -f "$seen" ] || [ -L "$seen" ]; } && /usr/bin/osascript -l JavaScript -e '
ObjC.import("Foundation")
function run([path]) {
    const data = $.NSData.dataWithContentsOfFile(path)
    const text = data.isNil() ? undefined : ObjC.unwrap($.NSString.alloc.initWithDataEncoding(data, $.NSUTF8StringEncoding))
    const event = JSON.parse(text)
    if (event === null || typeof event !== "object" || Array.isArray(event)) throw Error("not an event")

    const string = value => typeof value === "string"
    const nonempty = value => string(value) && value.length > 0
    const nullableString = value => value === null || string(value)
    const anyJSON = value => value !== undefined
    const modes = ["default", "acceptEdits", "plan", "dontAsk", "bypassPermissions"]
    const common = {
        session_id: nonempty, turn_id: nonempty, cwd: nonempty, model: nonempty,
        permission_mode: value => modes.includes(value), transcript_path: nullableString
    }
    const events = {
        UserPromptSubmit: {prompt: string},
        PostToolUse: {tool_name: string, tool_use_id: string, tool_input: anyJSON, tool_response: anyJSON},
        Stop: {stop_hook_active: value => typeof value === "boolean", last_assistant_message: nullableString}
    }
    const name = event.hook_event_name
    if (!Object.keys(events).includes(name)) throw Error("unknown Codex event")
    const required = {...common, ...events[name]}
    if (!Object.entries(required).every(([key, accepts]) => accepts(event[key]))) throw Error("invalid Codex event")

    // Only prompt and tool events allow these optional subagent fields.
    for (const key of Object.keys(event)) {
        if (key === "hook_event_name" || Object.hasOwn(required, key)) continue
        if (name !== "Stop" && ["agent_id", "agent_type"].includes(key) && string(event[key])) continue
        throw Error("unexpected Codex event field")
    }
}
' "$input" >/dev/null 2>&1
    then
        mark=$(mktemp "${seen%/*}/.seen.XXXXXX" 2>/dev/null) &&
            printf 'codex %s\n' "$key" > "$mark" && mv -f "$mark" "$seen" 2>/dev/null
        rm -f "$mark" 2>/dev/null
    fi
fi

# First value of a top-level string field. Escaped quotes inside other values never match.
# grep -o scans in linear time; a greedy sed over a large input does not.
field() {
    printf '%s\n' "$head" | grep -oE "[{,][[:space:]]*\"$1\"[[:space:]]*:[[:space:]]*\"[^\"\\\\]*\"" |
        head -n 1 | sed 's/^[^:]*:[[:space:]]*"//; s/"$//'
}


# Antigravity sends camelCase protojson with the tool call nested; plutil reads JSON by key path.
ag() { /usr/bin/plutil -extract "$1" raw -o - "$input" 2>/dev/null; }

if [ "$agent_mode" = antigravity ]; then
    event=$(ag hookEventName)
    # Only the three events Stash registers; anything else answers {} once, from the exit trap.
    case $event in PreInvocation|PostToolUse|Stop) ;; *) exit 0 ;; esac
    session=$(ag conversationId)
else
    event=$(field hook_event_name)
    session=$(field session_id)
    [ -n "$session" ] || session=$(field conversation_id)
fi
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
PreInvocation)
    # Antigravity runs this before every model call. Only the first one (invocationNum 0, which
    # protojson leaves out) starts a turn.
    case $(ag invocationNum) in ""|0) rm -f "$note" ;; esac
    exit 0 ;;
UserPromptSubmit|beforeSubmitPrompt)
    # A new turn. An interrupted turn skips the stop hook, so its notes end here.
    rm -f "$note"
    [ "$event" = beforeSubmitPrompt ] && printf '{"continue":true}\n'
    exit 0 ;;
PostToolUse|afterFileEdit|afterMCPExecution)
    if [ "$agent_mode" = antigravity ]; then
        # A lazy MCP tool runs through call_mcp_tool; an eager one is mcp_<server>_<tool>.
        # The edited file is toolCall.args.Path. A failed call changed nothing.
        [ -z "$(ag error)" ] || exit 0
        case $(ag toolCall.name) in
        call_mcp_tool|mcp_stash_capture_now)
            if [ "$(ag toolCall.name)" = call_mcp_tool ]; then
                [ "$(ag toolCall.args.ServerName)" = stash ] && [ "$(ag toolCall.args.ToolName)" = capture_now ] || exit 0
            fi
            result=$(ag result)
            printf '%s' "$result" | grep -q 'captureId' || exit 0
            printf '%s' "$result" | grep -Eq '"is_?[Ee]rror"[[:space:]]*:[[:space:]]*true' && exit 0
            rm -f "$note"
            exit 0 ;;
        write_file|edit_file) ;;
        *) exit 0 ;;
        esac
        cwd=$(ag cwd)
        [ -n "$cwd" ] && cd "$cwd" 2>/dev/null
        changed=$(ag toolCall.args.Path | visible)
        [ -n "$changed" ] && printf '%s\n' "$changed" >> "$note"
        exit 0
    fi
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
grep -Eq '"stop_hook_active"[[:space:]]*:[[:space:]]*true' "$input" && exit 0
grep -Eq '"loop_count"[[:space:]]*:[[:space:]]*[1-9]' "$input" && exit 0
if [ "$agent_mode" = antigravity ]; then
    [ "$(ag continuationActive)" = true ] && exit 0
    [ "$(ag terminationReason)" = NO_TOOL_CALL ] || exit 0
fi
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

if [ "$agent_mode" = antigravity ]; then
    answered=1
    printf '{"decision":"continue","reason":"%s"}\n' "$reason"
elif [ "$event" = stop ]; then
    printf '{"followup_message":"%s"}\n' "$reason"
else
    printf '{"decision":"block","reason":"%s"}\n' "$reason"
fi
exit 0
