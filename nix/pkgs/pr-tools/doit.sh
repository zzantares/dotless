# shellcheck shell=bash

# doit - start work on an issue-tracker ticket in its own worktree.
#
# Usage:
#   doit BTNL-1538                    slug the branch from the ticket summary
#   doit BTNL-1538 fix login bug      slug it from the words you pass instead
#   doit --linear BIT-123             look the ticket up in Linear, not Jira
#   doit -b origin/release BTNL-1538  stack the work on another branch
#   doit                              prompt for the id and the description
#
# The ticket id may be a bare key (BTNL-1538) or a pasted browse URL; the key is
# extracted either way. The worktree, branch, session and Doom workspace are all
# named <KEY>-<slug>, so `git wt finish <KEY>-<slug>` tears down all four - the
# reason the branch is flat and carries no $USER/ prefix.
#
# The ticket key alone is the identity. A re-run adopts the branch that already
# starts with <KEY>- no matter what slug it would pick this time, so the same
# ticket can never end up with two worktrees.
#
# Everything past naming is `git wt start` and the shared library: the worktree,
# the branch, the session and the Emacs project all come from there.
#
# Environment, still TASK_ for the muscle memory of the two scripts this
# replaces (and because DOIT_ is pydoit's):
#   TASK_WORKSPACE  repo to use when not run inside one; its master worktree
#   TASK_EDITOR     emacs (default) | nvim | zed
#   TASK_TRACKER    jira (default) | linear
#   JIRA_BASE_URL   Jira site, overriding the one acli is logged into

# The worktree/mux/emacs library, in the store. DOTLESS_SH_LIB is exported by
# the wrapper, not the copy the zsh module installs under ~/.local/lib/sh, so
# this works without that module.
# shellcheck source=/dev/null
source "$DOTLESS_SH_LIB/all.sh"

usage() {
	cat >&2 <<'EOF'
usage: doit [-b <ref>] [--jira|--linear] [<KEY-123>] [description words...]

  Creates a worktree, branch, background session and Emacs project for a
  ticket, then briefs Claude on it. All four are named <KEY>-<slug>, so
  `git wt finish <KEY>-<slug>` removes them again.

  <KEY-123>             ticket key, or a browse URL to pull the key out of.
                        Prompted for when omitted.
  description words     slug for the branch name. Taken from the ticket
                        summary when omitted, prompted for when that fails.
  -b, --base <ref>      branch off <ref> rather than the main branch.
  --jira | --linear     which tracker to brief Claude about ($TASK_TRACKER).

  The Jira browse URL comes from the site acli is logged into, unless
  $JIRA_BASE_URL overrides it.
EOF
}

die() {
	echo "doit: $*" >&2
	exit 1
}

tracker="${TASK_TRACKER:-jira}"
base_branch=""
args=()
while (($#)); do
	case "$1" in
		-b | --base | --base-branch)
			[[ -n "${2:-}" ]] || die "-b needs a ref"
			base_branch="$2"
			shift 2
			;;
		--jira)
			tracker=jira
			shift
			;;
		--linear)
			tracker=linear
			shift
			;;
		-h | --help)
			usage
			exit 0
			;;
		-*) die "unrecognized option '$1'" ;;
		*)
			args+=("$1")
			shift
			;;
	esac
done
set -- "${args[@]}"

case "$tracker" in
	jira | linear) ;;
	*) die "unknown tracker '$tracker' (jira|linear)" ;;
esac

# Accept the ticket id as the first argument or prompt for it. Shift it off so
# "$*" holds the description words alone.
task_id="${1:-}"
if [[ -z "$task_id" ]]; then
	read -rp "Ticket ID: " task_id
else
	shift
fi

# Normalize to an uppercase KEY-123: accept a bare key or a pasted browse URL and
# take the first such token. Keys are uppercase in both trackers, and this keeps
# the branch and session names stable however the id was pasted.
#
# `sed -n 1p`, not `head -1`: head closes the pipe on the first line, which
# SIGPIPEs grep, which `set -o pipefail` turns into a silent abort. `|| true` for
# the same reason: without it a non-matching grep aborts before the die below.
task_id="$(printf '%s' "$task_id" | grep -oiE '[a-z]+-[0-9]+' | sed -n 1p | tr '[:lower:]' '[:upper:]' || true)"
[[ -n "$task_id" ]] || die "could not parse a ticket key (expected something like BTNL-1538)"

# Lowercase, strip punctuation, spaces to hyphens, collapse and trim hyphens:
# "Fix Auth Bug!" -> "fix-auth-bug". GNU sed comes from runtimeInputs, so the
# `\+` quantifier works on darwin too.
slugify() {
	echo "$1" |
		tr '[:upper:]' '[:lower:]' |
		tr -cd 'a-z0-9 -' |
		tr ' ' '-' |
		sed 's/-\+/-/g; s/^-\+//; s/-\+$//'
}

# Compact a summary into at most <max> descriptive words, so a verbose title
# does not become an unwieldy branch name:
#   "Investigate and fix the intermittent login redirect loop on Safari"
#   -> "investigate-fix-intermittent-login"
# Heuristic, not semantic: it ranks by position, not by importance. Prints
# nothing when every word is a stop word, rather than aborting on grep's miss.
descriptive_slug() {
	local max="${2:-4}"
	printf '%s\n' "$1" |
		tr '[:upper:]' '[:lower:]' |
		tr -c 'a-z0-9' '\n' |
		grep -vxE '(a|an|the|and|or|but|nor|of|to|for|in|on|at|by|with|from|into|onto|is|are|was|were|be|been|being|as|that|this|these|those|it|its|we|you|our|your|then|than|so|if|when|while|via|need|needs|should|make|allow)' |
		grep . |
		sed -n "1,${max}p" |
		paste -sd '-' - || true
}

# The ticket's summary, so the names are descriptive without typing one. Jira
# goes through acli, which needs a one-time `acli jira auth login`. Linear has no
# fetch yet: linear-cli's view command is unverified here, and a guessed flag
# would fail silently. Any failure prints nothing, so the caller prompts.
fetch_summary() {
	case "$tracker" in
		jira)
			command -v acli >/dev/null 2>&1 || return 0
			# acli renamed "issue" to "workitem". --fields keeps the payload
			# small; the jq fallback accepts either a REST-shaped
			# {fields:{summary}} or a flattened {summary}.
			acli jira workitem view "$task_id" --json --fields summary 2>/dev/null |
				jq -r '.fields.summary // .summary // empty' 2>/dev/null
			;;
	esac
}

# The Jira site to build a browse URL from: $JIRA_BASE_URL, else whichever site
# acli is logged into, else nothing. `auth status` has no --json, so this reads
# its "Site: <host>" line with any colour codes stripped.
jira_site() {
	[[ -n "${JIRA_BASE_URL:-}" ]] && {
		printf '%s\n' "$JIRA_BASE_URL"
		return 0
	}
	command -v acli >/dev/null 2>&1 || return 0
	acli jira auth status 2>/dev/null |
		sed -e 's/\x1b\[[0-9;]*m//g' -e 's/\r$//' |
		sed -n 's/^[[:space:]]*Site:[[:space:]]*//p' |
		sed -n 1p || true
}

# Branches already claimed by this ticket. The trailing hyphen in the pattern
# matters: BTNL-1 must not match BTNL-15-foo.
existing_branch() {
	local -a matches
	mapfile -t matches < <(git for-each-ref --format='%(refname:short)' "refs/heads/${task_id}-*")
	((${#matches[@]})) || return 0
	((${#matches[@]} > 1)) &&
		echo "doit: branches ${matches[*]} all match ${task_id}-; using ${matches[0]}" >&2
	printf '%s\n' "${matches[0]}"
}

# git wt runs where we stand. Outside a repo, fall back to the master worktree of
# $TASK_WORKSPACE - every other worktree there is its sibling.
repo="$(git rev-parse --show-toplevel 2>/dev/null || true)"
if [[ -z "$repo" ]]; then
	[[ -n "${TASK_WORKSPACE:-}" ]] ||
		die "not inside a git repository, and TASK_WORKSPACE is unset"
	repo="$TASK_WORKSPACE/master"
	[[ -d "$repo" ]] || die "$repo does not exist"
fi
cd "$repo" || die "could not enter $repo"

ticket="$(existing_branch)"
if [[ -n "$ticket" ]]; then
	slug="${ticket#"${task_id}-"}"
	echo "doit: reusing branch $ticket" >&2
else
	slug="$(slugify "$*")"
	if [[ -z "$slug" ]]; then
		# `|| true` so a failed fetch (no CLI, not logged in, offline, unknown
		# key) falls through to the prompt instead of aborting under errexit.
		summary="$(fetch_summary || true)"
		if [[ -n "$summary" ]]; then
			echo "doit: $tracker summary: $summary" >&2
			slug="$(descriptive_slug "$summary" 4)"
		fi
	fi
	if [[ -z "$slug" ]]; then
		read -rp "Short description: " slug
		slug="$(slugify "$slug")"
	fi
	[[ -n "$slug" ]] || die "no description to name the branch after"
	ticket="${task_id}-${slug}"
fi

# Same name git wt start will give the session, so we can tell a session it just
# created from one left over from an earlier run on this ticket.
session="$(basename "$(wt_worktree_root)")/$ticket"
had_session=0
[[ -n "$(mux_find "$session")" ]] && had_session=1

# The worktree, the branch, the session and the projectile project, with the
# bounded fetch and the base resolution that come with them.
wt_args=(start)
[[ -n "$base_branch" ]] && wt_args+=(--base "$base_branch")
wt_args+=("$ticket")
dest="$(git wt "${wt_args[@]}")" || die "git wt start failed; see above"

# Brief Claude in the session, but only on the run that created it: a re-run
# attaches to whatever is already going on in there.
if [[ "$had_session" -eq 1 ]]; then
	echo "doit: reusing session $session" >&2
elif [[ -n "$(mux_find "$session")" ]]; then
	if [[ "$tracker" == linear ]]; then
		ticket_ref="Linear ticket ${task_id} (${slug})"
	else
		# acli reports a bare host and the override may carry a scheme: strip
		# both ends down to the host, then put https:// back on.
		site="$(jira_site)"
		site="${site%/}"
		site="${site#http://}"
		site="${site#https://}"
		if [[ -n "$site" ]]; then
			# The browse URL gives the Atlassian MCP an unambiguous handle.
			ticket_ref="Jira ticket ${task_id} (${slug}) at https://${site}/browse/${task_id}"
		else
			ticket_ref="Jira ticket ${task_id} (${slug})"
		fi
	fi

	prompt="Look up ${ticket_ref} and understand the requirements."
	prompt+=" Then explore the relevant parts of the codebase and give your assessment of the task."
	if [[ -n "$base_branch" ]]; then
		prompt+=" The work goes on top of ${base_branch}, so assess it on top of those changes."
	fi

	mux_send "$session" "claude '$prompt'" ||
		echo "doit: could not brief Claude in $session" >&2
fi

# nvim is a TUI, so it gets a window inside the session; Emacs and Zed are GUI
# apps. The daemon restart, the bounded emacsclient calls and the
# projectile-dired safeguard all live in wt_emacs_add.
case "${TASK_EDITOR:-emacs}" in
	# start_daemon=1 restarts a down or wedged daemon and waits for it;
	# switch=1 also switches the project, since you asked for this worktree.
	emacs)
		wt_emacs_add "$ticket" "$dest" 1 1 ||
			echo "doit: no Emacs daemon reachable; skipped the project switch" >&2
		;;
	# Only on the run that created the session: a re-run would stack a second
	# editor window beside the one already open on this worktree.
	nvim)
		if [[ "$had_session" -eq 1 ]]; then
			echo "doit: session exists; left its editor window alone" >&2
		else
			wt_open_nvim "$session" "$dest" ||
				echo "doit: no session to open nvim in" >&2
		fi
		;;
	zed) wt_open_zed "$dest" ;;
	*) die "unknown TASK_EDITOR '${TASK_EDITOR}'" ;;
esac

# Before the switch, which blocks when it has to attach.
echo "$dest"

mux_switch "$session" || true
