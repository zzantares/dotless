# shellcheck shell=bash

# pr-review - review a pull request in nvim, from the PR's own worktree.
#
# Usage:
#   pr-review <owner/repo>#<number> | <pr-url> [--base <ref>]
#
# Bound to `R` in gh-dash and tea-dash (dotless's devstation preset), the
# writing half of what `d` shows: octo.nvim for inline comments, suggestions,
# approve and request-changes. nvim deliberately, whatever GIT_PR_EDITOR says
# elsewhere - `nitpick` is the Emacs review path and keeps its own bindings.
#
# The checkout is `git pr`, the same worktree `d` sends diffnav into, so both
# keys land on one checkout at the PR head. octo is configured use_local_fs,
# which makes the right-hand side of the review read those files instead of
# fetched blobs: LSP and treesitter work, and an edit is a real edit.
#
# Opens the PR buffer; start the review from there (`Octo review start`), so a
# glance at a PR does not open a pending review on it.
#
# octo drives the `gh` CLI and GitHub's GraphQL API, so it has no answer for
# Gitea, Forgejo or Codeberg. A PR of one of those opens in diffview instead -
# the three-dot range against its base, the forge's own "Files changed", over
# the real files of the worktree. Reading only: a comment there has nowhere to
# go. --base names the base branch, and without it the repository's main branch
# stands in.

die() {
	echo "pr-review: $*" >&2
	exit 1
}

usage() {
	cat >&2 <<'EOF'
usage:
  pr-review <owner/repo>#<number> [--base <ref>]   e.g. pr-review dlvhdr/gh-dash#447
  pr-review <pr-url> [--base <ref>]                any forge: /pull/<n> or /pulls/<n>
EOF
}

spec=""
base=""
while [[ $# -gt 0 ]]; do
	case "$1" in
		-h | --help)
			usage
			exit 0
			;;
		--base)
			base="${2:-}"
			[[ -n "$base" ]] || {
				usage
				exit 2
			}
			shift 2
			;;
		-*)
			usage
			exit 2
			;;
		*)
			[[ -z "$spec" ]] || {
				usage
				exit 2
			}
			spec="$1"
			shift
			;;
	esac
done

# owner/repo#number is gh-dash's spelling and GitHub's alone; a URL names its
# own forge, which is the only way the other ones arrive.
case "$spec" in
	*/*#*)
		repo="${spec%%#*}"
		pr="${spec##*#}"
		[[ "$pr" =~ ^[0-9]+$ ]] || die "expected a PR number, got '$pr'"
		pr_url="https://github.com/$repo/pull/$pr"
		;;
	http://* | https://*)
		pr_url="$spec"
		;;
	*)
		usage
		exit 2
		;;
esac

host="${pr_url#*://}"
host="${host%%/*}"
number="${pr_url##*/}"

have() { command -v "$1" >/dev/null 2>&1; }
have nvim || die "nvim is not on PATH"

# Captured, so git-pr stays a pure path emitter: the session and editor
# workspace it builds when run bare would fight the nvim we are about to start.
dest="$(git pr "$pr_url")" || die "could not check out $pr_url"

cd "$dest" || die "cannot enter $dest"

if [[ "$host" == github.com ]]; then
	exec nvim -c "Octo pr edit $number"
fi

# shellcheck source=/dev/null
source "$DOTLESS_SH_LIB/worktree.sh"

[[ -n "$base" ]] || base="$(git-main-branch)" || die "cannot work out the base branch of $dest"
exec nvim -c "DiffviewOpen $(wt_resolve_base "$base")...HEAD"
