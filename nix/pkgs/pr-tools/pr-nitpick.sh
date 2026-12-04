# shellcheck shell=bash

# pr-nitpick - review a pull request in Emacs' nitpick pane.
#
# Usage:
#   pr-nitpick <owner/repo>#<number> | <pr-url> [--base <ref>]
#
# Bound to `e` in gh-dash and tea-dash (dotless's devstation preset), the Emacs
# counterpart of `R`. Two routes, because nitpick's forge backend is the `gh`
# CLI (dotless #99):
#
#   GitHub - `nitpick --pr`, which opens the forge's own diff at once and
#            checks the PR out at the first file asked for. Comments work.
#   anything else - `git pr` first, then `nitpick --review` on that worktree
#            against the PR's base. Reading only: a comment needs the forge.
#
# Either way the checkout is `git pr`, the worktree `pr-diff` and `pr-review`
# already share, so all three keys read one checkout at the PR head. --base
# names the base branch; a dashboard passes the one the PR declares, and
# without it the repository's main branch stands in.

die() {
	echo "pr-nitpick: $*" >&2
	exit 1
}

usage() {
	cat >&2 <<'EOF'
usage:
  pr-nitpick <owner/repo>#<number> [--base <ref>]   e.g. pr-nitpick dlvhdr/gh-dash#447
  pr-nitpick <pr-url> [--base <ref>]                any forge: /pull/<n> or /pulls/<n>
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

# The patch route needs no checkout of ours: nitpick-pr makes its own when a
# file is asked for, and the URL is all it is given.
if [[ "$host" == github.com ]]; then
	exec nitpick --pr "$pr_url"
fi

# Captured, so git-pr stays a pure path emitter: the session and editor
# workspace it builds when run bare would fight the pane we are about to open.
dest="$(git pr "$pr_url")" || die "could not check out $pr_url"

cd "$dest" || die "cannot enter $dest"

# shellcheck source=/dev/null
source "$DOTLESS_SH_LIB/worktree.sh"

[[ -n "$base" ]] || base="$(git-main-branch)" || die "cannot work out the base branch of $dest"

# Three dots: what the branch changed since it left its base, which is the
# forge's own "Files changed" and what nitpick spells a merge-base with.
exec nitpick --review "$dest" --base "$(wt_resolve_base "$base")..."
