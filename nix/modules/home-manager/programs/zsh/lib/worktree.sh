# shellcheck shell=bash
#
# Git worktree primitives for git-wt and git-pr (nix/pkgs/pr-tools):
#
#   source "$HOME/.local/lib/sh/worktree.sh"   # Emacs half: ./emacs.sh
#
# Multiplexer sessions live in ./mux.sh, sourced below so the deprecated wt_*tmux*
# aliases at the end of this file keep working for anyone sourcing only this one.
#
# Helpers stay quiet and return status codes; each caller owns its user-facing
# messages. Unavoidable git output goes to stderr, so a caller's stdout can stay a
# pure path emitter.

[[ -n "${_DOTLESS_WORKTREE_SH:-}" ]] && return 0
_DOTLESS_WORKTREE_SH=1

# shellcheck source=mux.sh
source "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)/mux.sh"

# Root where sibling worktrees live: the dir containing the git common dir.
wt_worktree_root() { dirname "$(cd "$(git rev-parse --git-common-dir)" && pwd)"; }

# The remote to resolve <main> against: origin when there is one, else the
# first remote that carries it. A clone whose upstream is named something else -
# upstream, github - then resolves like any other. Empty when none does.
wt_remote_for() {
	local main="$1" remote
	local -a remotes
	git config --get remote.origin.url >/dev/null 2>&1 && {
		echo origin
		return 0
	}
	mapfile -t remotes < <(git remote)
	for remote in "${remotes[@]}"; do
		git show-ref -q --verify "refs/remotes/$remote/$main" && {
			echo "$remote"
			return 0
		}
	done
	return 1
}

# <remote>/<main> when that ref exists, else the bare local <main>.
wt_resolve_base() {
	local main="$1" remote
	remote="$(wt_remote_for "$main")" || {
		echo "$main"
		return 0
	}
	if git show-ref -q --verify "refs/remotes/$remote/$main"; then
		echo "$remote/$main"
	else
		echo "$main"
	fi
}

# ------------------------------------------------------------------- naming
#
# One definition of what a worktree, a session and a Doom workspace are called,
# because three callers deriving it from different inputs is how they drift:
# `git pr' filed BTNL-1538-feature-x while `git wt finish' rebuilt feature-x from
# the branch and so never killed its session.

# Directory name for <branch>, optionally filed under <prefix>: (<branch> [prefix]).
# Nested names flatten to one component, since the result is one directory. A
# branch that already leads with the prefix keeps its tail and has the prefix
# respelled canonically, so btnl-1538-limiter under BTNL-1538 is
# BTNL-1538-limiter rather than BTNL-1538-btnl-1538-limiter.
wt_slug() {
	local branch=$1 prefix=${2:-} slug="${1//\//-}" restore
	[[ -n "$prefix" ]] || {
		printf '%s\n' "$slug"
		return 0
	}
	# Restored rather than unset: a library must not leave the caller's globbing
	# in a state the caller did not choose.
	restore="$(shopt -p nocasematch)"
	shopt -s nocasematch
	case "$slug" in
		"$prefix" | "$prefix"-*) slug="$prefix${slug:${#prefix}}" ;;
		*) slug="$prefix-$slug" ;;
	esac
	eval "$restore"
	printf '%s\n' "$slug"
}

# Session and Doom workspace name for <slug>: <repo directory>/<slug>.
wt_session() { printf '%s/%s\n' "$(basename "$(wt_worktree_root)")" "$1"; }

# Slug of the worktree <branch> is checked out in, or empty. The directory on
# disk outranks any name we would compute: a worktree made under an older scheme,
# or by the other front end, must still be found by whoever retires it.
wt_slug_existing() {
	local wt
	wt="$(wt_for_branch "$1")"
	[[ -n "$wt" ]] || return 0
	basename "$wt"
}

# ---------------------------------------------------------------- worktrees

# Path of the worktree checked out on <branch>, or empty.
# The awk reads to the end rather than exiting on the match: closing the pipe
# early can SIGPIPE git, which `set -o pipefail' turns into a silent abort.
wt_for_branch() {
	git worktree list --porcelain | awk -v ref="refs/heads/$1" '
		/^worktree / { wt = substr($0, 10) }
		$1 == "branch" && $2 == ref && !found { print wt; found = 1 }'
}

# Whether <branch> has merged into <base>: tip is an ancestor (merge commit /
# fast-forward) or every commit is patch-equivalent upstream (rebase merge, which
# git cherry marks with '-', unmerged with '+'). Squash merges rewrite patch-ids
# and so are not detected.
wt_is_merged() {
	local branch=$1 base=$2 cherry
	git merge-base --is-ancestor "$branch" "$base" 2>/dev/null && return 0
	cherry="$(git cherry "$base" "$branch" 2>/dev/null)" || return 1
	[[ -n "$cherry" ]] && ! grep -q '^+' <<<"$cherry"
}

# Idempotent worktree at <dest> on <branch>, created from <start> when new.
# Echoes the final path (an existing checkout of <branch> wins over <dest>);
# git/worktree chatter goes to stderr so stdout carries only that path.
wt_add() {
	local dest=$1 branch=$2 start=$3 existing
	existing="$(wt_for_branch "$branch")"
	if [[ -n "$existing" ]]; then
		echo "$existing"
		return 0
	fi
	if git worktree list --porcelain | grep -qxF "worktree $dest"; then
		: # dest is already a worktree (e.g. an earlier run) - reuse it
	elif [[ -e "$dest" ]]; then
		echo "wt_add: '$dest' exists and is not a worktree" >&2
		return 1
	elif git show-ref -q --verify "refs/heads/$branch"; then
		git worktree add "$dest" "$branch" >&2
	else
		git worktree add -b "$branch" "$dest" "$start" >&2
	fi
	command -v zoxide >/dev/null 2>&1 && zoxide add "$dest" >/dev/null 2>&1 || true
	echo "$dest"
}

# Deprecated: kept so consumers pinned to the pre-mux.sh API keep working.
# Use mux_ensure_session / mux_switch / mux_kill / mux_new_window instead.
wt_ensure_tmux() { mux_ensure_session "$@"; }
wt_tmux_switch() { mux_switch "$@"; }
wt_tmux_kill() { mux_kill "$@"; }

# nvim in its own window of <session>, so it shares the session: (<session> <dir>).
wt_open_nvim() { mux_new_window "$1" "$2" editor nvim .; }

# zed opens <dir> as a project window.
wt_open_zed() { zed "$1" & }
