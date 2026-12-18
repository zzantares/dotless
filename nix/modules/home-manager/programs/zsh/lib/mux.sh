# shellcheck shell=bash
#
# Multiplexer backends for git-wt, git-pr and other callers:
#
#   source "$HOME/.local/lib/sh/mux.sh"   # git half: ./worktree.sh
#
# A "session" is a tmux session, a herdr workspace or a wezterm workspace. Which
# one a call lands on is decided per invocation by mux_backend, so all three work
# side by side.
#
# Asymmetric on purpose: create and switch reach only the backend you are sitting
# in, because you cannot open or enter a multiplexer you are not running. Find and
# kill reach every backend, because a session may have been created from the other
# one.
#
# Helpers stay quiet and return status codes; each caller owns its messages.

[[ -n "${_DOTLESS_MUX_SH:-}" ]] && return 0
_DOTLESS_MUX_SH=1

# tmux|herdr|wezterm|none. DOTLESS_WT_BACKEND overrides the probe.
# Probed innermost first, because the multiplexer you are sitting in owns the
# session: tmux inside herdr inside wezterm sets all three variables. The one
# ambiguity is herdr launched from tmux, which also sets both - rare enough
# (herdr replaces tmux, it does not layer on it) to leave to the override.
mux_backend() {
	case "${DOTLESS_WT_BACKEND:-auto}" in
		tmux | herdr | wezterm | none)
			echo "$DOTLESS_WT_BACKEND"
			return 0
			;;
	esac
	if [[ -n "${TMUX:-}" ]] && command -v tmux >/dev/null 2>&1; then
		echo tmux
	elif [[ "${HERDR_ENV:-}" = 1 ]] && command -v herdr >/dev/null 2>&1; then
		echo herdr
	elif [[ -n "${WEZTERM_PANE:-}" ]] && command -v wezterm >/dev/null 2>&1; then
		echo wezterm
	else
		echo none
	fi
}

# Every wezterm cli call starts a mux server when none is running, so a plain
# call both probes and creates: the work lands in a headless server no GUI is
# attached to, the caller is told it succeeded, and the orphan stays up. Always
# go through this wrapper, never bare `wezterm cli`.
_wez_cli() { wezterm cli --no-auto-start "$@"; }

# herdr needs no such guard, but gets a wrapper too so the noise suppression is
# in one place.
_herdr_cli() { herdr "$@" 2>/dev/null; }

# Whether a mux server is up, without starting one.
_mux_wez_server_up() { _wez_cli list >/dev/null 2>&1; }

# Whether <backend> can be reached right now, regardless of where we are sitting.
# Used by the fan-out helpers, which must ask backends we are not running under.
_mux_reachable() {
	case "$1" in
		tmux) command -v tmux >/dev/null 2>&1 && tmux list-sessions >/dev/null 2>&1 ;;
		# No herdr command starts a server, so this probes without creating.
		herdr) command -v herdr >/dev/null 2>&1 && _herdr_cli workspace list >/dev/null ;;
		# Must not auto-start: probing with a plain `wezterm cli` CREATES the backend
		# it is asking about, orphaning a headless server on every fan-out from tmux.
		wezterm) command -v wezterm >/dev/null 2>&1 && _mux_wez_server_up ;;
		*) return 1 ;;
	esac
}

# ---------------------------------------------------------------- tmux backend

_mux_tmux_has() { tmux has-session -t "$1" 2>/dev/null; }

_mux_tmux_ensure() {
	local session=$1 dir=$2
	_mux_tmux_has "$session" && return 1
	tmux new-session -d -s "$session" -c "$dir" 2>/dev/null && return 0 || return 2
}

_mux_tmux_switch() {
	local session=$1
	if [[ -n "${TMUX:-}" ]]; then
		tmux switch-client -t "$session" 2>/dev/null
	else
		tmux attach-session -t "$session"
	fi
}

_mux_tmux_kill() {
	_mux_tmux_has "$1" || return 1
	tmux kill-session -t "$1" 2>/dev/null
}

_mux_tmux_new_window() {
	local session=$1 dir=$2 title=$3
	shift 3
	tmux new-window -t "$session" -c "$dir" -n "$title" "$@"
}

_mux_tmux_send() { tmux send-keys -t "$1" "$2" Enter; }

_mux_tmux_current() { tmux display-message -p '#S' 2>/dev/null; }

# --------------------------------------------------------------- herdr backend
#
# One socket API behind every call. Each prints a JSON envelope and exits
# non-zero when the server is down, so reachability needs no parsing - and
# nothing here starts a server, unlike `wezterm cli`.

# Workspace id labelled <name>, or empty. herdr addresses workspaces by id while
# git-wt names them, so every call below resolves one into the other.
_mux_herdr_id() {
	_herdr_cli workspace list |
		jq -r --arg l "$1" '.result.workspaces[]? | select(.label == $l) | .workspace_id' 2>/dev/null |
		head -1
}

_mux_herdr_has() { [[ -n "$(_mux_herdr_id "$1")" ]]; }

# --no-focus is the detached session: created, listed, not switched to.
_mux_herdr_ensure() {
	local ws=$1 dir=$2
	_mux_reachable herdr || return 2
	_mux_herdr_has "$ws" && return 1
	_herdr_cli workspace create --cwd "$dir" --label "$ws" --no-focus >/dev/null && return 0 || return 2
}

_mux_herdr_switch() {
	local id
	id="$(_mux_herdr_id "$1")"
	[[ -n "$id" ]] || return 1
	_herdr_cli workspace focus "$id" >/dev/null
}

_mux_herdr_kill() {
	local id
	id="$(_mux_herdr_id "$1")"
	[[ -n "$id" ]] || return 1
	_herdr_cli workspace close "$id" >/dev/null
}

# A tab in <ws>, then the command in the pane it opened: `tab create' takes a
# label and a cwd but no command, and `pane run' is send-text plus Enter.
_mux_herdr_new_window() {
	local ws=$1 dir=$2 title=$3 id pane
	shift 3
	id="$(_mux_herdr_id "$ws")"
	[[ -n "$id" ]] || return 1
	pane="$(_herdr_cli tab create --workspace "$id" --cwd "$dir" --label "$title" --no-focus |
		jq -r '.result.root_pane.pane_id // empty' 2>/dev/null)"
	[[ -n "$pane" ]] || return 1
	_herdr_cli pane run "$pane" "$*" >/dev/null
}

# First pane of <ws>, the analog of tmux addressing a session by name.
_mux_herdr_first_pane() {
	local id=$1
	_herdr_cli pane list |
		jq -r --arg w "$id" '.result.panes[]? | select(.workspace_id == $w) | .pane_id' 2>/dev/null |
		head -1
}

_mux_herdr_send() {
	local id pane
	id="$(_mux_herdr_id "$1")"
	[[ -n "$id" ]] || return 1
	pane="$(_mux_herdr_first_pane "$id")"
	[[ -n "$pane" ]] || return 1
	_herdr_cli pane run "$pane" "$2" >/dev/null
}

# Focus-relative, as tmux's '#S' is client-relative.
_mux_herdr_current() {
	local id
	id="$(_herdr_cli pane current | jq -r '.result.pane.workspace_id // empty' 2>/dev/null)"
	[[ -n "$id" ]] || return 1
	_herdr_cli workspace list |
		jq -r --arg w "$id" '.result.workspaces[]? | select(.workspace_id == $w) | .label' 2>/dev/null |
		head -1
}

# ------------------------------------------------------------- wezterm backend

# Pane ids in <workspace>, newest last. Empty when the workspace does not exist:
# wezterm has no workspace list of its own, a workspace exists iff a pane is in it.
_mux_wez_panes() {
	_wez_cli list --format json 2>/dev/null |
		jq -r --arg w "$1" '.[] | select(.workspace == $w) | .pane_id' 2>/dev/null
}

_mux_wez_has() { [[ -n "$(_mux_wez_panes "$1")" ]]; }

# Creates the workspace without activating it: wezterm only renders the active
# workspace, so the new window stays hidden. Same intent as a detached session.
_mux_wez_ensure() {
	local ws=$1 dir=$2
	_mux_wez_server_up || return 2
	_mux_wez_has "$ws" && return 1
	_wez_cli spawn --new-window --workspace "$ws" --cwd "$dir" >/dev/null 2>&1 && return 0 || return 2
}

# Nothing can activate a wezterm workspace from outside: no CLI subcommand does it
# (`activate-pane` exits 0 and does nothing; there is no activate-workspace), and
# driving it through an OSC 1337 user var raced the GUI's own repaint. So this
# backend does not switch. Callers say how to enter the workspace instead; in
# wezterm you pick it, wezterm is never pushed.
_mux_wez_switch() { return 1; }

_mux_wez_kill() {
	local ws=$1 pane killed=1
	_mux_wez_has "$ws" || return 1
	while read -r pane; do
		[[ -n "$pane" ]] || continue
		_wez_cli kill-pane --pane-id "$pane" >/dev/null 2>&1 && killed=0
	done < <(_mux_wez_panes "$ws")
	return $killed
}

# A tab in the workspace's first window, so it shares the workspace.
_mux_wez_new_window() {
	local ws=$1 dir=$2 title=$3 pane win
	shift 3
	pane="$(_mux_wez_panes "$ws" | head -1)"
	[[ -n "$pane" ]] || return 1
	win="$(_wez_cli list --format json 2>/dev/null |
		jq -r --argjson p "$pane" '.[] | select(.pane_id == $p) | .window_id' 2>/dev/null)"
	[[ -n "$win" ]] || return 1
	pane="$(_wez_cli spawn --window-id "$win" --cwd "$dir" -- "$@" 2>/dev/null)" || return 1
	_wez_cli set-tab-title --pane-id "$pane" "$title" >/dev/null 2>&1 || true
}

# --no-paste plus a trailing newline is the equivalent of send-keys ... Enter;
# a bracketed paste would leave the line sitting unsubmitted.
_mux_wez_send() {
	local pane
	pane="$(_mux_wez_panes "$1" | head -1)"
	[[ -n "$pane" ]] || return 1
	printf '%s\n' "$2" | _wez_cli send-text --pane-id "$pane" --no-paste
}

_mux_wez_current() {
	_wez_cli list-clients --format json 2>/dev/null |
		jq -r '.[0].workspace // empty' 2>/dev/null
}

# ------------------------------------------------- public API: current backend

# Idempotent session <name> rooted at <dir>, in the backend you are sitting in.
# Returns: 0 newly created, 1 already existed, 2 no backend / create failed.
mux_ensure_session() {
	case "$(mux_backend)" in
		tmux) _mux_tmux_ensure "$1" "$2" ;;
		herdr) _mux_herdr_ensure "$1" "$2" ;;
		wezterm) _mux_wez_ensure "$1" "$2" ;;
		*) return 2 ;;
	esac
}

# Switch/attach the caller into <name>. Non-zero when the backend cannot do it.
mux_switch() {
	case "$(mux_backend)" in
		tmux) _mux_tmux_switch "$1" ;;
		herdr) _mux_herdr_switch "$1" ;;
		wezterm) _mux_wez_switch "$1" ;;
		*) return 1 ;;
	esac
}

# A window/tab inside <name> rooted at <dir>, titled <title>, running the rest.
mux_new_window() {
	case "$(mux_backend)" in
		tmux) _mux_tmux_new_window "$@" ;;
		herdr) _mux_herdr_new_window "$@" ;;
		wezterm) _mux_wez_new_window "$@" ;;
		*) return 1 ;;
	esac
}

# Run <text> as a command line in <name>'s first pane.
mux_send() {
	case "$(mux_backend)" in
		tmux) _mux_tmux_send "$1" "$2" ;;
		herdr) _mux_herdr_send "$1" "$2" ;;
		wezterm) _mux_wez_send "$1" "$2" ;;
		*) return 1 ;;
	esac
}

# Name of the session/workspace the caller is sitting in, or empty.
mux_current_session() {
	case "$(mux_backend)" in
		tmux) _mux_tmux_current ;;
		herdr) _mux_herdr_current ;;
		wezterm) _mux_wez_current ;;
		*) return 1 ;;
	esac
}

# ---------------------------------------------------- public API: every backend

# Backends that hold a session named <name>, one per line. Empty when none do.
mux_find() {
	local name=$1
	_mux_reachable tmux && _mux_tmux_has "$name" && echo tmux
	_mux_reachable herdr && _mux_herdr_has "$name" && echo herdr
	_mux_reachable wezterm && _mux_wez_has "$name" && echo wezterm
	return 0
}

# Kill <name> wherever it lives. Returns 0 iff something was killed - a worktree
# started from tmux must still be cleaned up from wezterm, and the reverse.
mux_kill() {
	local name=$1 killed=1
	if _mux_reachable tmux && _mux_tmux_kill "$name"; then killed=0; fi
	if _mux_reachable herdr && _mux_herdr_kill "$name"; then killed=0; fi
	if _mux_reachable wezterm && _mux_wez_kill "$name"; then killed=0; fi
	return $killed
}
