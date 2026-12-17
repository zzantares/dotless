# shellcheck shell=bash
#
# Issue-tracker lookups for doit and git-pr:
#
#   source "$HOME/.local/lib/sh/tracker.sh"
#
# Jira goes through acli, which holds the credentials itself after a one-time
# `acli jira auth login`: no per-call token, and no site to configure. Every
# helper prints nothing and returns 0 when acli is missing, logged out or
# unreachable, so a caller reads an empty answer as "not known" and carries on.

[[ -n "${_DOTLESS_TRACKER_SH:-}" ]] && return 0
_DOTLESS_TRACKER_SH=1

# Whether a Jira lookup can even be attempted.
_jira_ready() { command -v acli >/dev/null 2>&1 && command -v jq >/dev/null 2>&1; }

# The Jira site as a bare host: $JIRA_BASE_URL when set, else the site acli is
# logged into. `auth status` has no --json, so this reads its "Site: <host>"
# line with colour codes and CRs stripped. The override may carry a scheme and a
# trailing slash, so both ends are trimmed back to the host.
jira_site() {
	local site="${JIRA_BASE_URL:-}"
	if [[ -z "$site" ]] && command -v acli >/dev/null 2>&1; then
		site="$(acli jira auth status 2>/dev/null |
			sed -e 's/\x1b\[[0-9;]*m//g' -e 's/\r$//' |
			sed -n 's/^[[:space:]]*Site:[[:space:]]*//p' |
			sed -n 1p || true)"
	fi
	site="${site%/}"
	site="${site#http://}"
	printf '%s\n' "${site#https://}"
}

# Browse URL for <key>, or nothing when no site is known.
jira_browse_url() {
	local site
	site="$(jira_site)"
	[[ -n "$site" ]] || return 0
	printf 'https://%s/browse/%s\n' "$site" "$1"
}

# One field of work item <key>: (<key> <field>). Jira keeps `key` on the
# envelope rather than among the fields, so ask jira_key for that one; here it
# would come back null. acli has flattened `fields` before, so try both shapes.
jira_field() {
	local key=$1 field=$2
	_jira_ready || return 0
	acli jira workitem view "$key" --json --fields "$field" 2>/dev/null |
		jq -r --arg f "$field" '.fields[$f]? // .[$f]? // empty' 2>/dev/null || true
}

# <key> echoed back when it names a real work item, else nothing. Confirmed by
# the key in the payload rather than by acli's exit status, which would not tell
# a bogus key apart from a logged-out acli.
#
# Asks for `summary` and reads the key off the envelope: `--fields key` answers
# null, because key is not one of the fields.
jira_key() {
	local key=$1 found
	_jira_ready || return 0
	found="$(acli jira workitem view "$key" --json --fields summary 2>/dev/null |
		jq -r '.key // .fields.key // empty' 2>/dev/null || true)"
	# Uppercased here rather than trusted from acli: every name built from a key
	# (worktree, session, Doom workspace) must spell it one way.
	[[ "${found^^}" == "${key^^}" ]] && printf '%s\n' "${found^^}"
	return 0
}
