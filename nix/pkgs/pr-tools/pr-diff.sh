# shellcheck shell=bash

# pr-diff - review a pull request in diffnav, from the PR's own worktree.
#
# Usage:
#   pr-diff <owner/repo>#<number> | <pr-url> [--base <ref>]
#
# Bound to `d` in gh-dash and tea-dash (dotless's devstation preset). diffnav
# resolves `o` (open in editor) against `git rev-parse --show-toplevel` of its
# own working directory, so a PR reviewed from an unrelated checkout opens that
# checkout's copy of the file, never the revision on screen. Checking the PR out
# first and starting diffnav from inside it makes `o` land on the right file,
# editable.
#
# The checkout is `git pr`, which owns all of it: finding the clone the URL
# names, the sibling worktree on the PR's own source branch, and the ticket key
# its directory is filed under. See that script for the tracker credentials.
#
# diffnav's own `--pr` is GitHub-only (api.github.com GraphQL, and a `/pull/<n>`
# URL), so a PR of any other forge is diffed from the worktree instead: the
# three-dot range against its base, which is what the forge's own "Files
# changed" shows. --base names that base branch; a dashboard passes the one the
# PR declares, and without it the repository's main branch stands in.

die() {
	echo "pr-diff: $*" >&2
	exit 1
}

usage() {
	cat >&2 <<'EOF'
usage:
  pr-diff <owner/repo>#<number> [--base <ref>]   e.g. pr-diff dlvhdr/gh-dash#447
  pr-diff <pr-url> [--base <ref>]                any forge: /pull/<n> or /pulls/<n>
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

# Captured, so git-pr stays a pure path emitter: no session and no editor
# workspace get built just to read a diff. Run `git pr` yourself for those.
# Its progress chatter is already on stderr.
dest="$(git pr "$pr_url")" || die "could not check out $pr_url"

cd "$dest" || die "cannot enter $dest"

if [[ "$host" == github.com ]]; then
	exec diffnav --pr "$pr_url"
fi

# shellcheck source=/dev/null
source "$DOTLESS_SH_LIB/worktree.sh"

[[ -n "$base" ]] || base="$(git-main-branch)" || die "cannot work out the base branch of $dest"
git diff "$(wt_resolve_base "$base")..." | diffnav
