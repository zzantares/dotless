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
while [[ $# -gt 0 ]]; do
	case "$1" in
		-h | --help)
			usage
			exit 0
			;;
		--pr | --review | --base)
			value="${2:-}"
			[[ -n "$value" && "$value" != -* ]] || {
				usage
				exit 2
			}
			case "$1" in
				--pr) pr="$value" ;;
				--review) review="$value" ;;
				--base) base="$value" ;;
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
[[ -n "$pr" && -n "$review" ]] && {
	usage
	exit 2
}
if [[ -n "$review" ]]; then
	[[ -n "$base" ]] || die "--review needs --base <rev>"
	[[ -d "$review" ]] || die "not a directory: $review"
elif [[ -n "$base" ]]; then
	die "--base belongs to --review"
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

# A path can hold a backslash or a quote, and the form below is built as text.
elisp_string() {
	printf '"%s"' "$(printf '%s' "$1" | sed -e 's/[\\"]/\\&/g')"
}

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
