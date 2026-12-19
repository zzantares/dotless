# shellcheck shell=bash

# nit - record and read back "learning tips": the small corrections about how
# code should be expressed that come up mid-session and are otherwise lost when
# the session ends.
#
# The store is one Emacs org file (NITS_FILE, default ~/Documents/org/nits.org),
# readable and editable outside any agent. Entries are level-2 headings grouped
# under a level-1 domain heading, so `list --domain' can hand an agent only the
# tips that bear on what it is touching.
#
# The `nit' and `ousterhout' skills in nix/modules/home-manager/programs/agentic
# drive this; every harness dotless ships gets both.

die() {
	echo "nit: $*" >&2
	exit 1
}

usage() {
	cat >&2 <<'EOF'
usage:
  nit add --domain <d> --title <t> [--tags a,b]   record a tip; body on stdin
  nit list [--domain <d>] [--tag <t>]             print whole entries
  nit titles [--domain <d>]                       one line per tip
  nit domains                                     the domain headings in use
  nit search <regex>                              titles and bodies matching
  nit path                                        the org file this resolves to
  nit edit                                        open it in $EDITOR

The body is optional: a title that reads as an imperative rule is often the
whole tip. Keep bodies short - a reason and, when it helps, a bad/good pair.
EOF
}

file="${NITS_FILE:-$HOME/Documents/org/nits.org}"

# A fresh file gets a header once; every other command can then assume the file
# exists and `list' on an empty store prints nothing rather than failing.
ensure_file() {
	if [[ -e "$file" ]]; then
		return 0
	fi
	mkdir -p "$(dirname "$file")"
	cat > "$file" <<'EOF'
#+title: Nits
#+startup: content
#+filetags: :nits:

Learning tips recorded with `nit add', read back by the `ousterhout' skill.
One level-1 heading per domain, one level-2 heading per tip.
EOF
}

# Org tags are :colon:delimited: and conventionally lowercase with no spaces.
org_tags() {
	echo "$1" | tr '[:upper:]' '[:lower:]' | tr -s ', \t' ':' | sed -e 's/^://' -e 's/:$//'
}

# Where the tip was noticed. Useful months later when a tip reads as cryptic.
origin() {
	if [[ -n "${NIT_ORIGIN:-}" ]]; then
		echo "$NIT_ORIGIN"
		return
	fi
	local root repo url
	root="$(git rev-parse --show-toplevel 2>/dev/null)" || { basename "$PWD"; return; }
	repo="$(basename "$root")"
	if url="$(git remote get-url origin 2>/dev/null)"; then
		repo="$(basename "${url%.git}")"
	fi
	echo "$repo@$(git rev-parse --abbrev-ref HEAD 2>/dev/null)"
}

cmd_add() {
	local domain="" title="" tags=""
	while [[ $# -gt 0 ]]; do
		case "$1" in
			--domain) domain="${2:?--domain needs a value}"; shift 2 ;;
			--title) title="${2:?--title needs a value}"; shift 2 ;;
			--tags) tags="${2:?--tags needs a value}"; shift 2 ;;
			*) die "add: unknown argument '$1'" ;;
		esac
	done
	[[ -n "$domain" ]] || die "add: --domain is required (see \`nit domains')"
	[[ -n "$title" ]] || die "add: --title is required"
	if [[ "$title" == *$'\n'* ]]; then
		die "add: --title must be one line"
	fi
	(( ${#title} <= 80 )) || die "add: --title is ${#title} chars, cap is 80"

	ensure_file
	if entry_titles | grep -Fxq -- "$title"; then
		die "add: a tip titled '$title' is already recorded; edit it instead"
	fi

	local body=""
	[[ -t 0 ]] || body="$(cat)"
	(( ${#body} <= 1500 )) || echo "nit: body is ${#body} chars; tips that long tend to go unread" >&2

	local entry
	entry="$(mktemp)"
	# shellcheck disable=SC2064 # expand $entry now, not at trap time
	trap "rm -f '$entry'" EXIT
	{
		echo ""
		if [[ -n "$tags" ]]; then
			echo "** $title    :$(org_tags "$tags"):"
		else
			echo "** $title"
		fi
		echo ":PROPERTIES:"
		echo ":ADDED: $(date '+[%Y-%m-%d %a]')"
		echo ":ORIGIN: $(origin)"
		echo ":END:"
		if [[ -n "$body" ]]; then
			echo ""
			echo "$body"
		fi
	} > "$entry"

	local out
	out="$(mktemp)"
	# Insert at the end of the domain's subtree, so tips stay grouped and the
	# file keeps one heading per domain however many times this runs.
	awk -v dom="* $domain" -v entryfile="$entry" '
		function emit(   line) {
			while ((getline line < entryfile) > 0) print line
			close(entryfile)
			done = 1
		}
		$0 == dom || index($0, dom " ") == 1 { indom = 1; print; next }
		/^\* / {
			if (indom && !done) { emit(); print "" }
			indom = 0
			print
			next
		}
		{ print }
		END {
			if (!done) {
				if (!indom) { print ""; print dom }
				emit()
			}
		}
	' "$file" > "$out"
	mv "$out" "$file"
	echo "nit: recorded under '$domain' in $file"
}

# Headings with their org tag block stripped, so a title can be compared as the
# plain string it was passed in as.
entry_titles() {
	[[ -e "$file" ]] || return 0
	sed -n 's/^\*\* //p' "$file" | sed 's/[[:space:]]\+:[^[:space:]]*:$//'
}

# Everything from a level-2 heading to the next heading of either level is one
# entry; `want' decides whether that run is printed.
cmd_list() {
	local domain="" tag="" headings=0
	while [[ $# -gt 0 ]]; do
		case "$1" in
			--domain) domain="${2:?--domain needs a value}"; shift 2 ;;
			--tag) tag="${2:?--tag needs a value}"; shift 2 ;;
			--titles-only) headings=1; shift ;;
			*) die "list: unknown argument '$1'" ;;
		esac
	done
	[[ -e "$file" ]] || return 0
	awk -v want_dom="$domain" -v want_tag="$tag" -v titles="$headings" '
		/^\* / {
			dom = substr($0, 3)
			sub(/[ \t]+:.*:$/, "", dom)
			indom = (want_dom == "" || dom == want_dom)
			shown = 0
			show = 0
			next
		}
		/^\*\* / {
			show = indom && (want_tag == "" || index($0, ":" want_tag ":") > 0)
			if (show) {
				if (!shown) { print "* " dom; shown = 1 }
				if (!titles) print ""
				print $0
			}
			next
		}
		{ if (show && !titles) print }
	' "$file"
}

cmd_domains() {
	[[ -e "$file" ]] || return 0
	sed -n 's/^\* //p' "$file" | sed 's/[ \t]\+:.*:$//'
}

# Dedup check before `add', and the human's grep. Reports the domain each hit
# sits under, because a title alone rarely says which one that is.
cmd_search() {
	[[ $# -eq 1 ]] || die "search: needs exactly one regex"
	[[ -e "$file" ]] || return 0
	awk -v re="$1" '
		/^\* / { dom = substr($0, 3); next }
		/^\*\* / { title = $0 }
		$0 ~ re {
			if ($0 == title) printf "%s\t%s\n", dom, title
			else printf "%s\t%s\t%s\n", dom, title, $0
		}
	' "$file"
}

[[ $# -gt 0 ]] || { usage; exit 1; }
cmd="$1"
shift
case "$cmd" in
	-h | --help | help) usage ;;
	add) cmd_add "$@" ;;
	list) cmd_list "$@" ;;
	titles) cmd_list --titles-only "$@" ;;
	domains) cmd_domains ;;
	search) cmd_search "$@" ;;
	path) echo "$file" ;;
	edit) ensure_file; exec "${EDITOR:-vi}" "$file" ;;
	*) die "unknown command '$cmd' (try \`nit --help')" ;;
esac
