# shellcheck shell=bash

# nitpick - read a diff in Emacs' nitpick pane, as `| diffnav` does. The modes
# are in usage() below; `--pr' reads a pull request, `--review' a worktree that
# is already checked out at one.
#
# Emacs cannot be piped into, so the diff is spooled to a file and the running
# daemon is told to read it. One spool per repository: a second pipe refreshes
# the pane rather than adding one. See nix/pkgs/emacs/nitpick/README.md.

die() {
	echo "nitpick: $*" >&2
	exit 1
}

usage() {
	cat >&2 <<'EOF'
usage:
  git diff | nitpick                     read the diff on standard input
  nitpick <file.diff>                    read a patch file
  nitpick --pr <pull request>            review one named by URL, owner/repo#N
                                         or number (GitHub; `gh' fetches it)
  nitpick --review <dir> --base <rev>    review the worktree at <dir> against
                                         <rev> - any forge, no patch fetched
  nitpick --find [<pull request>]        print the review document(s) of one
                                         named by URL, owner/repo#N or number;
                                         with none, those with stale comments
  nitpick --rebase <document.org>        re-anchor a review document on its
                                         worktree's head (`M-x nitpick-rebase')
EOF
}

# Daemon liveness and bounded emacsclient. DOTLESS_SH_LIB is the store copy the
# wrapper exports, so this needs no ~/.local/lib/sh.
# shellcheck source=/dev/null
source "$DOTLESS_SH_LIB/emacs.sh"

# `--pr' reads the forge rather than a patch of ours: `nitpick-pr' fetches the
# diff and checks the PR out when a file is asked for. `--review' is the half
# of that for a worktree someone else checked out - `pr-nitpick' for a forge
# `gh' cannot answer for. No stdin in either case.
pr=""
review=""
base=""
rebase=""
find_spec=""
finding=0
while [[ $# -gt 0 ]]; do
	case "$1" in
		-h | --help)
			usage
			exit 0
			;;
		# The one flag whose value is optional: with no pull request named,
		# `--find' answers with the reviews that have something outstanding.
		--find)
			finding=1
			if [[ -n "${2:-}" && "$2" != -* ]]; then
				find_spec="$2"
				shift 2
			else
				shift
			fi
			;;
		--pr | --review | --base | --rebase)
			value="${2:-}"
			[[ -n "$value" && "$value" != -* ]] || {
				usage
				exit 2
			}
			case "$1" in
				--pr) pr="$value" ;;
				--review) review="$value" ;;
				--base) base="$value" ;;
				--rebase) rebase="$value" ;;
			esac
			shift 2
			;;
		-*)
			usage
			exit 2
			;;
		*)
			break
			;;
	esac
done

# One mode at a time, and `--review' is the only one `--base' means anything to.
modes=0
[[ -n "$pr" ]] && modes=$((modes + 1))
[[ -n "$review" ]] && modes=$((modes + 1))
[[ -n "$rebase" ]] && modes=$((modes + 1))
[[ "$finding" == 1 ]] && modes=$((modes + 1))
[[ $modes -gt 1 ]] && {
	usage
	exit 2
}
if [[ -n "$review" ]]; then
	[[ -n "$base" ]] || die "--review needs --base <rev>"
	[[ -d "$review" ]] || die "not a directory: $review"
elif [[ -n "$base" ]]; then
	die "--base belongs to --review"
fi

# A path can hold a backslash or a quote, and the form below is built as text.
elisp_string() {
	printf '"%s"' "$(printf '%s' "$1" | sed -e 's/[\\"]/\\&/g')"
}

# Where the review documents live. `nitpick-org-directory' is the authority;
# this is its default, overridable for anyone who moved it.
review_dir() {
	printf '%s' "${NITPICK_ORG_DIR:-$HOME/Documents/org/nitpick}"
}

# host and owner/repo out of a git remote URL, as `<host> <path>'. The three
# spellings git takes: https://host/o/r.git, git@host:o/r.git and
# ssh://git@host:2222/o/r - so a port is a port only when there was a scheme,
# since `host:123/r' with none of one is a path.
split_remote() {
	local url="$1" scheme=0 rest host path
	[[ "$url" == *://* ]] && scheme=1
	url="${url%.git}"
	url="${url%/}"
	rest="${url#*://}"
	rest="${rest#*@}"
	host="${rest%%[:/]*}"
	path="${rest#"$host"}"
	path="${path#:}"
	if [[ "$scheme" == 1 && "$path" == [0-9]*/* && "${path%%/*}" =~ ^[0-9]+$ ]]; then
		path="${path#*/}"
	fi
	path="${path#/}"
	[[ -n "$host" && -n "$path" ]] || return 1
	printf '%s %s' "$host" "$path"
}

# Every document of <path> numbered <n>, by number alone: the branch half of the
# name is there to read, and a branch renamed mid-review must not hide the file.
find_documents() {
	local host="$1" path="$2" n="$3" dir
	if [[ -n "$host" ]]; then
		dir="$(review_dir)/$host/$path"
		find "$dir" -maxdepth 1 \( -name "$n-*.org" -o -name "$n.org" \) 2>/dev/null
	else
		# No host to go on - the same repository path under any forge.
		find "$(review_dir)" \( -path "*/$path/$n-*.org" -o -path "*/$path/$n.org" \) \
			2>/dev/null
	fi
}

# `--find': the filesystem and git, never Emacs. Which document a pull request
# has is not a question a daemon should have to be up to answer.
nitpick_find() {
	local spec="$1" host="" path="" n="" base remote
	if [[ -z "$spec" ]]; then
		# Nothing named: the reviews with something outstanding in them.
		grep -rl 'NITPICK_DRIFT: stale' "$(review_dir)" 2>/dev/null ||
			die "no review has stale comments under $(review_dir)"
		return 0
	fi
	case "$spec" in
		*.org)
			[[ -r "$spec" ]] || die "cannot read $spec"
			realpath "$spec"
			return 0
			;;
		*://*)
			# .../pull/N, .../pulls/N and .../-/merge_requests/N, which is
			# every spelling `nitpick-forge-pr-url-formats' writes.
			n="${spec##*/}"
			base="${spec%/*}"
			base="${base%/pull}"
			base="${base%/pulls}"
			base="${base%/merge_requests}"
			base="${base%/-}"
			read -r host path <<<"$(split_remote "$base")" ||
				die "no host and repository in $spec"
			;;
		*/*)
			# owner/repo#N, and owner/repo/N for a path pasted without it.
			n="${spec##*[#/]}"
			path="${spec%[#/]"$n"}"
			;;
		*)
			n="$spec"
			;;
	esac
	[[ "$n" =~ ^[0-9]+$ ]] || die "not a pull request number: ${n:-$spec}"
	if [[ -z "$path" ]]; then
		remote="$(git remote get-url "${NITPICK_REMOTE:-origin}" 2>/dev/null)" ||
			die "no git remote here: name the repository, the URL or the document"
		read -r host path <<<"$(split_remote "$remote")" ||
			die "no host and repository in $remote"
	fi
	local found
	found="$(find_documents "$host" "$path" "$n")"
	[[ -n "$found" ]] || die "no review document for $path#$n under $(review_dir)"
	printf '%s\n' "$found"
}

if [[ "$finding" == 1 ]]; then
	nitpick_find "$find_spec"
	exit 0
fi

# `--rebase': the arithmetic half of a re-anchor, run in the Emacs that is
# probably holding the document open. `nitpick-rebase-file' is what settles the
# buffer, the unsaved changes and the nothing-to-do case - see its docstring.
if [[ -n "$rebase" ]]; then
	[[ -r "$rebase" ]] || die "cannot read $rebase"
	wt_emacs_daemon 0 ||
		die "no Emacs daemon answering; run M-x nitpick-rebase in the document"
	elisp="(nitpick-rebase-file $(elisp_string "$(realpath "$rebase")"))"
	answer="$(wt_emacsclient 60 --eval "$elisp" 2>&1)" || {
		case "$answer" in
			*'*ERROR*'*) die "${answer#*\*ERROR\*: }" ;;
			"") die "emacsclient said nothing" ;;
			*) die "$answer" ;;
		esac
	}
	case "$answer" in
		*'*ERROR*'*) die "${answer#*\*ERROR\*: }" ;;
	esac
	# emacsclient prints the elisp value, so a string arrives quoted.
	answer="${answer#\"}"
	answer="${answer%\"}"
	printf '%s\n' "$answer"
	exit 0
fi

# The worktree the patch is of, when it is of one: its files are the new side of
# every change, and what `o` in the pane opens.
root="$(git rev-parse --show-toplevel 2>/dev/null || true)"

if [[ -z "$pr" && -z "$review" ]]; then
	spool_dir="${TMPDIR:-/tmp}/nitpick"
	mkdir -p "$spool_dir" || die "cannot make $spool_dir"

	if [[ $# -eq 1 ]]; then
		patch="$1"
		[[ -r "$patch" ]] || die "cannot read $patch"
		# Absolute: the daemon's working directory is not this shell's.
		patch="$(realpath "$patch")"
	elif [[ $# -gt 1 ]]; then
		usage
		exit 2
	else
		[[ -t 0 ]] && {
			usage
			exit 2
		}
		# Named after the repository, so a second pipe refreshes its pane.
		if [[ -n "$root" ]]; then
			patch="$spool_dir/$(basename "$root").diff"
		else
			patch="$spool_dir/stdin.diff"
		fi
		cat >"$patch" || die "cannot write $patch"
		[[ -s "$patch" ]] || {
			rm -f "$patch"
			die "nothing on standard input"
		}
	fi
elif [[ $# -gt 0 ]]; then
	usage
	exit 2
fi

# Probed, never started: an unanswered ping means a wedged Emacs as often as a
# missing one, and restarting the editor someone works in is not a `git diff`'s
# call to make.
wt_emacs_daemon 0 || die "no Emacs daemon answering; start Emacs and pipe again"

if [[ -n "$review" ]]; then
	# Absolute, and the daemon's working directory is not this shell's.
	form="(nitpick-tree $(elisp_string "$(realpath "$review")") $(elisp_string "$base"))"
elif [[ -n "$pr" ]]; then
	form="(nitpick-pr $(elisp_string "$pr"))"
	# Bound where we were run, so a bare number and the clone `git pr' looks
	# for resolve against this repository, not whatever buffer Emacs is on.
	if [[ -n "$root" ]]; then
		form="(let ((default-directory $(elisp_string "$root"))) $form)"
	fi
else
	if [[ -n "$root" ]]; then
		where="$(elisp_string "$root")"
	else
		where="nil"
	fi
	form="(nitpick-patch $(elisp_string "$patch") $where)"
fi

# Raised as well as opened: the pipe was typed in a terminal and the review is
# in Emacs. Nothing to raise when the daemon has no graphical frame.
elisp="(progn
  $form
  (when (display-graphic-p) (select-frame-set-input-focus (selected-frame)))
  t)"

# emacsclient prints an elisp error as well as exiting non-zero over it, so what
# it said is the complaint either way; `*ERROR*: ' in front of a `user-error' is
# noise to whoever typed the pipe.
complain() {
	case "$1" in
		*'*ERROR*'*) die "${1#*\*ERROR\*: }" ;;
		"") die "emacsclient said nothing" ;;
		*) die "$1" ;;
	esac
}

answer="$(wt_emacsclient 30 --eval "$elisp" 2>&1)" || complain "$answer"

case "$answer" in
	*'*ERROR*'*) complain "$answer" ;;
esac
