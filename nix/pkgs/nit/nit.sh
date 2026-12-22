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
# Every tip carries a stable `:ID: n<N>'. Titles get reworded by hand; the id is
# what a report, a `show', and a `tighten' can refer to.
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
  nit add --domain <d> --title <t> [--tags a,b] [--not-when <t>]
                                                  record a tip; body on stdin
  nit tighten <id> --not-when <text>              narrow when a tip applies
  nit show <id>                                   one entry
  nit list [--domain <d>] [--tag <t>]             print whole entries
  nit titles [--domain <d>]                       one line per tip, with ids
  nit domains                                     the domain headings in use
  nit search <regex>                              titles and bodies matching
  nit reindex                                     give ids to hand-added tips
  nit path                                        the org file this resolves to
  nit init                                        create that file if absent, print it
  nit origin                                      the repo@commit a tip would record
  nit edit                                        open it in $EDITOR

The body is optional: a title that reads as an imperative rule is often the
whole tip. `--not-when' records the case the rule does NOT cover, which is what
keeps a tip from firing on code it was never about.
EOF
}

file="${NITS_FILE:-$HOME/Documents/org/nits.org}"

# The literal a Not-when line is found and rewritten by. Org renders `- ' as a
# list item, so the exception reads as part of the tip.
nw_prefix="- Not when: "

# A fresh file gets a header once; every other command can then assume the file
# exists and `list' on an empty store prints nothing rather than failing.
ensure_file() {
	if [[ -e "$file" ]]; then
		return 0
	fi
	mkdir -p "$(dirname "$file")"
	cat > "$file" <<'EOF'
#+title: Nits
#+nit_last_id: 0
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

# Where the tip was noticed. The commit outlives the branch, so it is the half
# worth keeping; a tip that reads as cryptic months later is read against it.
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
	echo "$repo@$(git rev-parse --short HEAD 2>/dev/null || echo unknown)"
}

# Ids are never reused: a report naming n7 must keep meaning n7 after a delete.
# Hence the header high-water mark - the live ids alone would hand a deleted
# tip's number straight to the next one. Hand-editing the header is how a user
# would reset it, so the live maximum still wins if it is higher.
last_id() {
	local header live
	header="$(sed -n 's/^#+nit_last_id: \([0-9]\+\)$/\1/p' "$file" 2>/dev/null | head -1)"
	live="$(sed -n 's/^:ID: n\([0-9]\+\)$/\1/p' "$file" 2>/dev/null | sort -n | tail -1)"
	if (( ${header:-0} > ${live:-0} )); then echo "${header:-0}"; else echo "${live:-0}"; fi
}

next_id() {
	echo "n$(( $(last_id) + 1 ))"
}

set_last_id() {
	if grep -q '^#+nit_last_id: ' "$file"; then
		sed -i "s/^#+nit_last_id: .*/#+nit_last_id: $1/" "$file"
	else
		sed -i "1a #+nit_last_id: $1" "$file"
	fi
}

# Headings with their org tag block stripped, so a title can be compared as the
# plain string it was passed in as.
entry_titles() {
	[[ -e "$file" ]] || return 0
	sed -n 's/^\*\* //p' "$file" | sed 's/[[:space:]]\+:[^[:space:]]*:$//'
}

cmd_add() {
	local domain="" title="" tags="" notwhen=""
	while [[ $# -gt 0 ]]; do
		case "$1" in
			--domain) domain="${2:?--domain needs a value}"; shift 2 ;;
			--title) title="${2:?--title needs a value}"; shift 2 ;;
			--tags) tags="${2:?--tags needs a value}"; shift 2 ;;
			--not-when) notwhen="${2:?--not-when needs a value}"; shift 2 ;;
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

	local id entry out
	id="$(next_id)"
	entry="$(mktemp)"
	out="$(mktemp)"
	# shellcheck disable=SC2064 # expand the paths now, not at trap time
	trap "rm -f '$entry' '$out'" EXIT
	{
		echo ""
		if [[ -n "$tags" ]]; then
			echo "** $title    :$(org_tags "$tags"):"
		else
			echo "** $title"
		fi
		echo ":PROPERTIES:"
		echo ":ID: $id"
		echo ":ADDED: $(date '+[%Y-%m-%d %a]')"
		echo ":ORIGIN: $(origin)"
		echo ":END:"
		if [[ -n "$body" ]]; then
			echo ""
			echo "$body"
		fi
		if [[ -n "$notwhen" ]]; then
			echo ""
			echo "$nw_prefix$notwhen"
		fi
	} > "$entry"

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
	set_last_id "${id#n}"
	echo "nit: recorded $id under '$domain' in $file"
}

# One entry at a time, buffered, so an operation can look at the whole of it -
# its id sits inside the drawer, below the heading it belongs to.
#
# mode: show prints only the hit, tighten rewrites the hit and prints the rest,
# reindex fills in a missing id. `want' is the id, `arg' the mode's argument.
entry_pass() {
	local mode="$1" want="${2:-}" arg="${3:-}"
	awk -v mode="$mode" -v want="$want" -v arg="$arg" -v nwp="$nw_prefix" '
		function flush(   i, placed) {
			if (n == 0) return
			if (hit) {
				changed = 1
				if (mode == "tighten") {
					for (i = 1; i <= n; i++)
						if (index(buf[i], nwp) == 1) { buf[i] = nwp arg; placed = 1 }
					if (!placed) {
						while (n > 1 && buf[n] == "") n--
						buf[++n] = ""
						buf[++n] = nwp arg
						buf[++n] = ""
					}
				}
				if (mode == "show") { print "* " dom; for (i = 1; i <= n; i++) print buf[i] }
			}
			if (mode != "show") for (i = 1; i <= n; i++) print buf[i]
			n = 0
			hit = 0
		}
		/^\* / {
			flush()
			dom = substr($0, 3)
			sub(/[ \t]+:.*:$/, "", dom)
			if (mode != "show") print
			next
		}
		/^\*\* / {
			flush()
			buf[++n] = $0
			if (mode == "reindex") needs_id = 1
			next
		}
		{
			if (n == 0) { if (mode != "show") print; next }
			buf[++n] = $0
			if ($0 == ":ID: " want) hit = 1
			if (mode == "reindex" && $0 ~ /^:ID: /) needs_id = 0
		}
		END {
			flush()
			if (!changed && mode != "reindex") exit 1
		}
	' "$file"
}

cmd_show() {
	[[ $# -eq 1 ]] || die "show: needs exactly one id (e.g. n7)"
	[[ -e "$file" ]] || die "show: no tips recorded yet"
	entry_pass show "$1" || die "show: no tip with id '$1'"
}

cmd_tighten() {
	local id="" notwhen=""
	[[ $# -gt 0 ]] && { id="$1"; shift; }
	while [[ $# -gt 0 ]]; do
		case "$1" in
			--not-when) notwhen="${2:?--not-when needs a value}"; shift 2 ;;
			*) die "tighten: unknown argument '$1'" ;;
		esac
	done
	[[ -n "$id" ]] || die "tighten: needs an id (e.g. n7)"
	[[ -n "$notwhen" ]] || die "tighten: --not-when is required"
	[[ -e "$file" ]] || die "tighten: no tips recorded yet"

	local out
	out="$(mktemp)"
	# shellcheck disable=SC2064 # expand $out now, not at trap time
	trap "rm -f '$out'" EXIT
	entry_pass tighten "$id" "$notwhen" > "$out" || die "tighten: no tip with id '$id'"
	mv "$out" "$file"
	echo "nit: $id now excludes: $notwhen"
}

# Tips added by hand in Emacs have no drawer. Backfill so every tip can be
# referred to; ids already present are left exactly as they are.
cmd_reindex() {
	[[ -e "$file" ]] || return 0
	local out added=0 id
	out="$(mktemp)"
	# shellcheck disable=SC2064 # expand $out now, not at trap time
	trap "rm -f '$out'" EXIT
	while IFS= read -r title; do
		id="$(next_id)"
		awk -v title="$title" -v id=":ID: $id" '
			seeking && index($0, "** " title) == 1 { print; pend = 1; seeking = 0; next }
			pend == 1 && $0 == ":PROPERTIES:" { print; print id; pend = 0; next }
			pend == 1 { print ":PROPERTIES:"; print id; print ":END:"; pend = 0; print; next }
			{ print }
			BEGIN { seeking = 1 }
		' "$file" > "$out"
		mv "$out" "$file"
		out="$(mktemp)"
		added=$(( added + 1 ))
		set_last_id "${id#n}"
	done < <(entries_without_id)
	echo "nit: gave ids to $added tip(s)"
}

# Titles of entries whose drawer carries no :ID:, tag block already stripped.
entries_without_id() {
	awk '
		function flush() {
			if (head != "" && !has) print head
			head = ""
			has = 0
		}
		/^\*\* / {
			flush()
			head = substr($0, 4)
			sub(/[ \t]+:[^ \t]*:$/, "", head)
			next
		}
		/^\* / { flush(); next }
		/^:ID: / { has = 1 }
		END { flush() }
	' "$file"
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
		function head_out() {
			if (!shown) { print "* " dom; shown = 1 }
			if (!titles) print ""
			print (titles && id != "") ? id "  " head : head
			head = ""
		}
		/^\* / {
			if (head != "") head_out()
			dom = substr($0, 3)
			sub(/[ \t]+:.*:$/, "", dom)
			indom = (want_dom == "" || dom == want_dom)
			shown = 0
			show = 0
			next
		}
		/^\*\* / {
			if (head != "") head_out()
			show = indom && (want_tag == "" || index($0, ":" want_tag ":") > 0)
			id = ""
			if (show) {
				# titles mode waits for the id, which is a line below.
				if (titles) { head = $0; next }
				head = $0
				head_out()
			}
			next
		}
		{
			if (!show) next
			if (titles && head != "" && $0 ~ /^:ID: /) { id = substr($0, 6); head_out(); next }
			if (!titles) print
		}
		END { if (head != "") head_out() }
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
		function flush() {
			if (pending) printf "%s\t%s\t%s\n", dom, id, title
			pending = 0
		}
		/^\* / { flush(); dom = substr($0, 3); next }
		/^\*\* / {
			flush()
			title = $0
			id = ""
			pending = ($0 ~ re)
			next
		}
		/^:ID: / { id = substr($0, 6); flush() }
		$0 ~ re { printf "%s\t%s\t%s\t%s\n", dom, id, title, $0 }
		END { flush() }
	' "$file"
}

[[ $# -gt 0 ]] || { usage; exit 1; }
cmd="$1"
shift
case "$cmd" in
	-h | --help | help) usage ;;
	add) cmd_add "$@" ;;
	tighten) cmd_tighten "$@" ;;
	show) cmd_show "$@" ;;
	list) cmd_list "$@" ;;
	titles) cmd_list --titles-only "$@" ;;
	domains) cmd_domains ;;
	search) cmd_search "$@" ;;
	reindex) cmd_reindex ;;
	path) echo "$file" ;;
	init) ensure_file; echo "$file" ;;
	origin) origin ;;
	edit) ensure_file; exec "${EDITOR:-vi}" "$file" ;;
	*) die "unknown command '$cmd' (try \`nit --help')" ;;
esac
