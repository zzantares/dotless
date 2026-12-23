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
#   git wt reap               Finish every worktree whose branch has merged.
#                             --all sweeps every repository under the roots
#                             `git pr' scans; -n lists without removing.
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
  git wt reap [branch...]   finish every worktree whose branch has merged into
                            main, leaving anything else alone. Without
                            arguments, every worktree of this repository.
      -n, --dry-run         print what would be finished, remove nothing.
      -q, --quiet           say nothing about what was left alone.
      --all                 every repository under $GIT_PR_REPO_ROOTS
                            (default ~/workspace), not just this one.
      --gone                also finish a branch whose remote branch has been
                            deleted but whose merge cannot be verified, which
                            is what a squash merge leaves behind.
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

require_repo() {
	git rev-parse --git-dir >/dev/null 2>&1 || die "not inside a git repository"
}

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
	shift
	local -a cmd=(git fetch "$remote" --quiet "$@")
	if [[ -n "$FETCH_TIMEOUT" ]]; then
		cmd=("$FETCH_TIMEOUT" 20 "${cmd[@]}")
	fi
	# Once per remote per process. `reap' fetches, then calls `finish' per
	# branch, and each of those would fetch the same remote again.
	[[ " ${WT_FETCHED:-} " == *" $remote "* ]] && return 0
	out="$(GIT_SSH_COMMAND="${GIT_SSH_COMMAND:-ssh} -o ConnectTimeout=5" "${cmd[@]}" 2>&1)" || {
		echo "git wt: fetch $remote failed, using local refs: ${out:-timed out}" >&2
		return 1
	}
	WT_FETCHED="${WT_FETCHED:-} $remote"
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
	require_repo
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
	require_repo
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

# ------------------------------------------------------------------- reaping
#
# `finish' for every branch at once, for the worktrees that pile up while the
# pull requests they belong to are merged elsewhere. Run from a timer, so the
# rule is that it would rather leave a worktree standing than take one down:
# everything it cannot prove is finished is skipped, and said so.
#
# The forge being unreachable is the case that matters. `resolve_base' falls
# back to the local main branch when a fetch fails, which is right for `start'
# and wrong here: a local main that is weeks behind calls branches merged that
# are not. So this does its own fetch and stops on failure, having reaped
# nothing.

# Whether <branch> can be taken down, printing why not when it cannot.
reap_candidate() {
	local branch=$1 base=$2 path=$3 gone=$4 track session
	local merged=0

	REAP_FINISH_FORCE=0
	wt_is_merged "$branch" "$base" && merged=1
	track="$(git for-each-ref --format='%(upstream:track)' "refs/heads/$branch")"
	if [[ "$merged" -eq 0 ]]; then
		if [[ "$gone" -eq 1 && "$track" == *"[gone]"* ]]; then
			# `finish' refuses an unmerged branch of its own accord, so this
			# path has to force it. Safe only because the guards below have
			# already established there is nothing in the worktree to lose.
			REAP_FINISH_FORCE=1
			reap_say "$branch: remote branch deleted, merge unverified - finishing anyway"
		else
			reap_skip "$branch" "not merged into $base"
			return 1
		fi
	fi

	# Guards against taking work down with the worktree. `finish' refuses a
	# dirty worktree by itself, but it dies rather than moving on, which would
	# end a sweep at its first untidy branch.
	if [[ -n "$(git -C "$path" status --porcelain 2>/dev/null)" ]]; then
		reap_skip "$branch" "worktree has uncommitted changes"
		return 1
	fi
	if [[ "$track" == *ahead* ]]; then
		reap_skip "$branch" "has commits the remote does not"
		return 1
	fi
	session="$(wt_session "$(basename "$path")")"
	if reap_attached "$session"; then
		reap_skip "$branch" "session $session is attached"
		return 1
	fi
}

# Whether someone is looking at <session> right now. `start' leaves a session
# behind and `finish' kills it, so a session existing says nothing at all; a
# client attached to one says the worktree is in use. tmux only, and absent
# tmux the answer is no: the other backends have no such notion, and the
# guards that matter are the dirty and ahead checks above.
reap_attached() {
	local session=$1
	command -v tmux >/dev/null 2>&1 || return 1
	[[ -n "$(tmux list-sessions -F '#{session_name} #{session_attached}' 2>/dev/null |
		awk -v s="$session" '$1 == s && $2 > 0 { print 1 }')" ]]
}

# The primary worktree of a non-bare clone, which git refuses to remove at
# all. Empty for a bare clone, which has none: there every worktree is linked.
reap_primary() {
	local common
	common="$(git rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || return 0
	if [[ "$(basename "$common")" == ".git" ]]; then
		dirname "$common"
	fi
	# Explicit: a bare clone makes the test above false, and a function whose
	# last command failed fails, which under `set -e' ends the sweep.
	return 0
}

reap_say() { [[ "$REAP_QUIET" -eq 1 ]] || echo "git wt: $*" >&2; }
reap_skip() { reap_say "kept $1: $2"; }

# Every worktree of this repository, as <branch>\t<path>. The main worktree and
# any detached HEAD are left out: neither is something `finish' can take down.
reap_worktrees() {
	git worktree list --porcelain | awk '
		/^worktree / { path = substr($0, 10); branch = "" }
		/^branch / { branch = substr($0, 8); sub("refs/heads/", "", branch)
		             print branch "\t" path }'
}

reap_here() {
	local main base remote reaped=0
	main="$(git-main-branch 2>/dev/null || echo master)"
	remote="$(wt_remote_for "$main")" || {
		reap_say "$(basename "$(wt_worktree_root)"): no remote to check against"
		return 0
	}
	# --prune is what turns a merged-and-deleted branch into an upstream marked
	# gone. The failure path returns 0: a forge that is down is not an error
	# worth waking anyone for, it just means there is nothing to reap today.
	fetch_remote "$remote" --prune || {
		reap_say "$(basename "$(wt_worktree_root)"): $remote unreachable, nothing reaped"
		return 0
	}
	base="$(wt_resolve_base "$main")"

	local branch path primary
	primary="$(reap_primary)"
	while IFS=$'\t' read -r branch path; do
		[[ -n "$branch" && "$branch" != "$main" ]] || continue
		if [[ -n "$primary" && "$path" == "$primary" ]]; then
			reap_skip "$branch" "it is this clone's primary worktree"
			continue
		fi
		# Never the worktree the caller is standing in: `finish' steps out to the
		# repository root to remove it, which would pull the rug from a sweep.
		case "$PWD/" in
			"$path"/*) reap_skip "$branch" "it is the worktree you are in" && continue ;;
		esac
		[[ -n "$REAP_ONLY" && " $REAP_ONLY " != *" $branch "* ]] && continue
		reap_candidate "$branch" "$base" "$path" "$REAP_GONE" || continue
		if [[ "$REAP_DRY" -eq 1 ]]; then
			echo "git wt: would finish $branch ($path)" >&2
		elif [[ "$REAP_FINISH_FORCE" -eq 1 ]]; then
			cmd_finish -f "$branch"
		else
			cmd_finish "$branch"
		fi
		reaped=$((reaped + 1))
	done < <(reap_worktrees)

	[[ "$reaped" -eq 0 ]] && reap_say "$(basename "$(wt_worktree_root)"): nothing to reap"
	return 0
}

# Every repository under the roots `git pr' searches, so a timer needs no list
# of its own. A root is scanned for the .git of a clone, bare or not, and each
# hit is reaped in its own process: cmd_finish changes directory, and a sweep
# must not carry that into the next repository.
# The worktree to sweep a repository from: the one main is checked out in, and
# failing that the first with any branch at all. Not simply the first, which in
# a bare clone is whichever sorts earliest - that worktree would then be the one
# the sweep is standing in, and so the one it can never take down.
#
# The awk reads to the end rather than exiting on the match: closing the pipe
# early can SIGPIPE git, which `set -o pipefail' turns into a silent abort.
reap_main_worktree() {
	local dir=$1 main wt
	main="$(cd "$dir" && git-main-branch 2>/dev/null || echo master)"
	wt="$(git -C "$dir" worktree list --porcelain 2>/dev/null | awk -v ref="refs/heads/$main" '
		/^worktree / { wt = substr($0, 10) }
		/^branch / { if ($2 == ref && !found) { print wt; found = 1 } }')"
	[[ -n "$wt" ]] || wt="$(git -C "$dir" worktree list --porcelain 2>/dev/null | awk '
		/^worktree / { wt = substr($0, 10) }
		/^branch / { if (!found) { print wt; found = 1 } }')"
	echo "$wt"
}

reap_all() {
	local roots="${GIT_PR_REPO_ROOTS:-$HOME/workspace}" depth="${GIT_PR_SCAN_DEPTH:-4}"
	local root dir common start found=0
	local -a seen=()
	while IFS= read -r -d: root; do
		[[ -d "$root" ]] || continue
		while IFS= read -r dir; do
			# One repository answers to several hits: its own HEAD, the .git of
			# every worktree. Fold them onto the common directory they share.
			common="$(git -C "$dir" rev-parse --path-format=absolute --git-common-dir 2>/dev/null)" || continue
			[[ -n "$common" ]] || continue
			[[ " ${seen[*]-} " == *" $common "* ]] && continue
			seen+=("$common")
			start="$(reap_main_worktree "$dir")"
			[[ -n "$start" ]] || continue
			found=1
			# A subshell per repository: `finish' changes directory, and that
			# must not be carried into the next one.
			(cd "$start" && reap_here) || true
		done < <(find "$root" -mindepth 1 -maxdepth "$depth" \
			\( -name .git -o -name HEAD \) -printf '%h\n' 2>/dev/null |
			sort -u)
	done <<<"$roots:"
	[[ "$found" -eq 1 ]] || reap_say "no repositories found under $roots"
}

cmd_reap() {
	REAP_DRY=0 REAP_QUIET=0 REAP_GONE=0 REAP_ONLY="" REAP_FINISH_FORCE=0
	local all=0
	while [[ $# -gt 0 ]]; do
		case "$1" in
			-n | --dry-run) REAP_DRY=1 ;;
			-q | --quiet) REAP_QUIET=1 ;;
			--gone) REAP_GONE=1 ;;
			--all) all=1 ;;
			-*) die "reap: unknown option '$1'" ;;
			*) REAP_ONLY="$REAP_ONLY $1" ;;
		esac
		shift
	done
	REAP_ONLY="${REAP_ONLY# }"

	if [[ "$all" -eq 1 ]]; then
		[[ -z "$REAP_ONLY" ]] || die "reap: --all takes no branch names"
		reap_all
	else
		require_repo
		reap_here
	fi
}

# Nothing but a path on stdout, so this composes in a command substitution:
# every message goes to stderr, and a miss is a non-zero exit rather than an
# empty string the caller would hand on as the current directory.
cmd_path() {
	require_repo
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
	reap)
		shift
		cmd_reap "$@"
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
		die "unknown subcommand '$sub' (try: git wt start <branch> | git wt finish [branch] | git wt path [branch] | git wt reap)"
		;;
esac
