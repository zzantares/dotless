# shellcheck shell=bash

# git-wt - start and finish work on a feature branch in its own worktree.
#
# Usage:
#   git wt start <branch>     Create a sibling worktree + branch off the main
#                             branch, a background session, and (if a Doom
#                             daemon is up) a projectile project. Prints the path.
#                             -b <ref> branches off <ref> instead of main.
#   git wt finish [branch]    Tear all of that back down once the branch has
#                             merged: remove the worktree, delete the branch,
#                             kill the session, drop the projectile project.
#                             Branch defaults to the one checked out in $PWD.
#   git wt path [branch]      Print where a branch's worktree is, for commands
#                             that take a directory: git -C "$(git wt path x)"
#                             rebase master. Without a branch, pick with fzf.
#   git wt pull <pr>          Check out someone else's pull request in one, by
#                             number or URL. `git pr' under a name that fits
#                             the family; every argument is passed through.
#
# This is the new-branch counterpart to `git pr` (which checks out an
# existing PR). Shared worktree/mux/emacs primitives come from dotless. `start`
# refuses a nested branch name (feat/foo) so the worktree directory always
# spells the branch; the session / Doom workspace are named <repo>/<branch>.
# `finish` and `path` still accept nested names, for worktrees `git pr` made.
#
# The session is a tmux session, a herdr workspace or a wezterm workspace,
# whichever you are running (see mux.sh). Side effects degrade gracefully:
# session steps are skipped when none is up, and Emacs steps are a no-op unless
# a Doom daemon is already running (they never start one - run `git pr` to start
# it on demand).

# The worktree/mux/emacs library, in the store. DOTLESS_SH_LIB is exported by
# the wrapper, not the copy the zsh module installs under ~/.local/lib/sh, so
# this works without that module.
# shellcheck source=/dev/null
source "$DOTLESS_SH_LIB/all.sh"

usage() {
	cat >&2 <<'EOF'
usage:
  git wt start <branch>     create a worktree + branch off main, plus a background
                            session and (if a Doom daemon is up) projectile
                            project. Prints the worktree path on stdout.
                            The name must not contain '/': the worktree
                            directory is named after the branch.
      -b, --base <ref>      branch off <ref> rather than main, for work that
                            stacks on another branch.
  git wt finish [branch]    remove the worktree, delete the branch, kill the
                            session and drop the projectile project. Refuses
                            unless the branch has merged into main; -f overrides.
                            Branch defaults to the one checked out in $PWD.
  git wt path [branch]      print the path of that branch's worktree, so it can
                            be handed to a command that takes a directory:
                            git -C "$(git wt path feat/foo)" rebase master.
                            Without a branch, pick one with fzf.
  git wt pull <pr> [...]    check out a pull request by number or URL, with a
                            review session and editor workspace. The same tool
                            as `git pr', which keeps working; see `git pr -h'
                            for its options.
EOF
}

die() {
	echo "git wt: $*" >&2
	exit 1
}

git rev-parse --git-dir >/dev/null 2>&1 || die "not inside a git repository"

# timeout(1) bounds the fetch below; macOS ships it as gtimeout via Homebrew.
if command -v timeout >/dev/null 2>&1; then
	FETCH_TIMEOUT="timeout"
elif command -v gtimeout >/dev/null 2>&1; then
	FETCH_TIMEOUT="gtimeout"
else
	FETCH_TIMEOUT=""
fi

# Best-effort refresh of origin's refs; callers fall back to local ones.
# Bounded twice: ConnectTimeout for a host that never answers, timeout(1)
# for a transfer that stalls once open. A failure warns, never hangs.
# Returns non-zero on failure so callers can distrust origin/*.
fetch_remote() {
	local remote="$1" out
	local -a cmd=(git fetch "$remote" --quiet)
	if [[ -n "$FETCH_TIMEOUT" ]]; then
		cmd=("$FETCH_TIMEOUT" 20 "${cmd[@]}")
	fi
	out="$(GIT_SSH_COMMAND="${GIT_SSH_COMMAND:-ssh} -o ConnectTimeout=5" "${cmd[@]}" 2>&1)" || {
		echo "git wt: fetch $remote failed, using local refs: ${out:-timed out}" >&2
		return 1
	}
}

# Base ref for branching and merge checks. wt_resolve_base prefers the remote's
# <main>, which is right only when the fetch landed; a stale one can be months
# behind. On failure use the local branch, the one master's worktree is on.
#
# The remote is whichever carries <main> - origin for most clones, upstream or
# github for one made from a fork - and is fetched by that name.
resolve_base() {
	local main=$1 remote
	local fetched=1
	remote="$(wt_remote_for "$main")" || remote=""
	if [[ -n "$remote" ]]; then
		fetch_remote "$remote" || fetched=0
	else
		fetched=0
	fi
	if [[ "$fetched" -eq 0 ]] && git show-ref -q --verify "refs/heads/$main"; then
		echo "git wt: ${remote:-no remote} is stale, using local $main" >&2
		echo "$main"
	else
		wt_resolve_base "$main"
	fi
}

cmd_start() {
	local branch="" base_override=""
	while [[ $# -gt 0 ]]; do
		case "$1" in
			-b | --base)
				[[ -n "${2:-}" ]] || die "start: -b needs a ref"
				base_override="$2"
				shift 2
				;;
			-*) die "start: unknown option '$1'" ;;
			*)
				branch="$1"
				shift
				;;
		esac
	done
	[[ -n "$branch" ]] || {
		usage
		exit 1
	}

	# A nested name would land in a directory that no longer spells the branch
	# ($root/feat-foo for feat/foo), so the two cannot be used interchangeably.
	# We pick these names ourselves, so refuse rather than flatten. `git pr`
	# still flattens: its branches come from the forge.
	[[ "$branch" == */* ]] &&
		die "branch names must not contain '/' (worktree dirs spell the branch); try ${branch//\//-}"

	local main base root slug dest session
	main="$(git-main-branch 2>/dev/null || echo master)"
	[[ "$branch" == "$main" ]] && die "refusing to start work on the main branch ($main)"

	if [[ -n "$base_override" ]]; then
		# Fetch first when the override names a remote, so stacked work starts
		# from the pushed tip rather than a local copy of it.
		if [[ "$base_override" == */* ]] &&
			git config --get "remote.${base_override%%/*}.url" >/dev/null 2>&1; then
			fetch_remote "${base_override%%/*}" || true
		fi
		git rev-parse --verify --quiet "$base_override^{commit}" >/dev/null ||
			die "start: base '$base_override' is not a ref in this repository"
		base="$base_override"
	else
		base="$(resolve_base "$main")"
	fi
	root="$(wt_worktree_root)"
	slug="$(wt_slug "$branch")"
	dest="$root/$slug"
	session="$(wt_session "$slug")"

	dest="$(wt_add "$dest" "$branch" "$base")" || exit 1

	# wt_add only wires an upstream when it starts from a remote-tracking ref,
	# so a local base would leave `git status` with no ahead/behind counts.
	if [[ "$base" != origin/* ]] && git show-ref -q --verify "refs/remotes/origin/$main"; then
		git branch --set-upstream-to="origin/$main" "$branch" 2>/dev/null || true
	fi

	# Background session in the worktree - a detached tmux session, an unfocused
	# herdr workspace or a hidden wezterm workspace. Never steals focus, so it is
	# safe to run non-interactively (e.g. from an agent). Enter it later with your
	# switcher. wezterm alone cannot be switched from outside (see mux.sh), so it
	# is the one backend that has to say how to get in.
	# `|| mux_rc=$?', not a bare call: 1 (session exists) and 2 (no backend)
	# are results, and errexit would abort the command that captured them.
	local mux_rc=0
	mux_ensure_session "$session" "$dest" || mux_rc=$?
	case $mux_rc in
		0) echo "git wt: created $(mux_backend) session $session" >&2 ;;
		1) echo "git wt: reusing session $session" >&2 ;;
		2) echo "git wt: no multiplexer running; skipped session $session" >&2 ;;
	esac
	if [[ $mux_rc -ne 2 && "$(mux_backend)" == wezterm ]]; then
		echo "git wt: enter it with the workspace picker (LEADER B)" >&2
	fi

	# Register-only, and only against an already-running daemon.
	wt_emacs_add "$slug" "$dest" || echo "git wt: no Emacs daemon; skipped projectile setup" >&2

	echo "$dest"
}

cmd_finish() {
	local force=0 branch=""
	while [[ $# -gt 0 ]]; do
		case "$1" in
			-f | --force) force=1 ;;
			-*) die "finish: unknown option '$1'" ;;
			*) branch="$1" ;;
		esac
		shift
	done

	# Default to the branch checked out in the current worktree.
	if [[ -z "$branch" ]]; then
		branch="$(git symbolic-ref --quiet --short HEAD 2>/dev/null || true)"
		[[ -n "$branch" ]] || die "finish: could not infer branch; pass one explicitly"
	fi

	local main base root slug dest session
	main="$(git-main-branch 2>/dev/null || echo master)"
	[[ "$branch" == "$main" ]] && die "refusing to finish the main branch ($main)"

	base="$(resolve_base "$main")"

	if [[ "$force" -ne 1 ]] && ! wt_is_merged "$branch" "$base"; then
		die "branch '$branch' does not appear merged into $base; use -f to force"
	fi

	root="$(wt_worktree_root)"
	dest="$(wt_for_branch "$branch")"
	# What is on disk outranks what we would compute: `git pr' files a worktree
	# under <ticket>-<branch>, and rebuilding the name from the branch alone left
	# its session and Doom workspace standing after the worktree was gone.
	if [[ -n "$dest" ]]; then
		slug="$(basename "$dest")"
	else
		slug="$(wt_slug "$branch")"
		dest="$root/$slug"
	fi
	session="$(wt_session "$slug")"

	# We cannot remove the worktree we are standing in - step out to the repo root.
	case "$PWD/" in
		"$dest"/*) cd "$root" || die "finish: could not leave $dest" ;;
	esac

	# Worktree: remove if present. --force only when the caller asked, so we do
	# not silently discard uncommitted work.
	if git worktree list --porcelain | grep -qxF "worktree $dest"; then
		if [[ "$force" -eq 1 ]]; then
			git worktree remove --force "$dest" && echo "git wt: removed worktree $dest" >&2
		elif ! git worktree remove "$dest" 2>/dev/null; then
			die "worktree $dest has changes; commit/stash them or re-run with -f"
		else
			echo "git wt: removed worktree $dest" >&2
		fi
	fi

	# Branch: -D because a rebase/squash merge leaves the tip un-ancestored, so
	# -d would refuse even though we verified it merged above.
	if git show-ref -q --verify "refs/heads/$branch"; then
		git branch -D "$branch" >&2
	fi

	# Session and Doom workspace/projectile project. mux_kill asks every backend,
	# so a session started under tmux is still cleaned up from wezterm.
	mux_kill "$session" && echo "git wt: killed session $session" >&2
	wt_emacs_remove "$slug" "$dest"
}

# Nothing but a path on stdout, so this composes in a command substitution:
# every message goes to stderr, and a miss is a non-zero exit rather than an
# empty string the caller would hand on as the current directory.
cmd_path() {
	local branch="${1:-}" dest

	if [[ -z "$branch" ]]; then
		command -v fzf >/dev/null 2>&1 ||
			die "path: no branch given and fzf is not installed"
		dest="$(git worktree list | fzf --prompt='worktree> ' --height=40% --reverse |
			awk '{ print $1 }')"
		[[ -n "$dest" ]] || die "path: nothing picked"
		echo "$dest"
		return 0
	fi

	dest="$(wt_for_branch "$branch")"
	[[ -n "$dest" ]] || die "path: no worktree checked out for '$branch'"
	echo "$dest"
}

sub="${1:-}"
case "$sub" in
	start)
		shift
		cmd_start "$@"
		;;
	finish)
		shift
		cmd_finish "$@"
		;;
	path)
		shift
		cmd_path "$@"
		;;
	# Delegated, not reimplemented: checking out someone else's PR is 600 lines
	# of forge - URL shapes, cloning, upstream recovery, tracker keys - and both
	# front ends already share every name and primitive they have in common.
	pull)
		shift
		exec git-pr "$@"
		;;
	-h | --help | help)
		usage
		exit 0
		;;
	"")
		usage
		exit 1
		;;
	*)
		die "unknown subcommand '$sub' (try: git wt start <branch> | git wt finish [branch] | git wt path [branch])"
		;;
esac
