# shellcheck shell=bash
#
# boom - bootstrap Doom: install, upgrade and activate Doom Emacs.
#
# Usage:
#   boom install    clone Doom into $DOOM_DIR, run doom install + sync
#   boom upgrade    reinstall at the pinned revision, rolling back on failure
#   boom activate   clear a stray ~/.emacs.d and restart the daemon
#
# install and upgrade both activate when they finish. Nix owns the Emacs binary
# and the daemon; Doom itself is a git checkout, which is why this is a script
# and not a derivation.
#
# Environment: DOOM_DIR (default $XDG_CONFIG_HOME/emacs), DOOM_REPO, and DOOM_REF
# to override the pinned revision for one run (a rev, tag or branch all work).

# The Emacs module of dotless's shared shell library; wt_emacs_restart branches
# launchd vs systemd. DOTLESS_SH_LIB is the library directory in the store,
# exported by the wrapper - not the copy the zsh module installs under
# ~/.local/lib/sh, so this script works without that module.
# shellcheck source=/dev/null
source "$DOTLESS_SH_LIB/emacs.sh"

# macOS GUI processes do not inherit the shell environment, so Doom needs its
# own envvars file there; on Linux the daemon gets its environment from systemd.
# --aot native-compiles ahead of time rather than on first use of each file.
case "$OSTYPE" in
	darwin*) doom_install_flags=(--aot --env) ;;
	*) doom_install_flags=(--no-env) ;;
esac

doom_repo="${DOOM_REPO:-https://github.com/doomemacs/doomemacs}"
doom_ref="${DOOM_REF:-$DOOM_PINNED_REV}"
doom_dir="${DOOM_DIR:-${XDG_CONFIG_HOME:-$HOME/.config}/emacs}"
tmp="${TMPDIR:-/tmp}"

die() {
	echo "boom: $*" >&2
	exit 1
}

usage() {
	cat >&2 <<'EOF'
usage:
  boom install    clone Doom, then run `doom install` and `doom sync`
  boom upgrade    reinstall at the pinned revision, restoring the old checkout
                  if either step fails. A no-op when that revision is already
                  checked out; pass --force to rebuild anyway
  boom activate   move a stray ~/.emacs.d aside and restart the Emacs daemon so
                  it picks Doom up
EOF
}

# Clone + set up. Kept as one unit so `upgrade` can roll back on either half.
#
# Fetched by ref rather than `clone --branch`, which rejects a bare commit: the
# pin is a revision. One fetch covers a rev, a tag and a branch alike. The
# checkout is left detached, so Doom's own `doom upgrade` will not work - the
# revision comes from dotless now.
#
# `doom install` is what initializes the sources/doom+ submodule, and it reads
# the gitlink of whatever revision is checked out, so the pin fixes the module
# tree too.
install_doom() {
	git init -q "$doom_dir" &&
		git -C "$doom_dir" remote add origin "$doom_repo" &&
		git -C "$doom_dir" fetch --depth 1 -q origin "$doom_ref" &&
		git -C "$doom_dir" checkout -q FETCH_HEAD &&
		"$doom_dir/bin/doom" install "${doom_install_flags[@]}" &&
		"$doom_dir/bin/doom" sync
}

# Emacs prefers ~/.emacs.d over the XDG dir whenever it exists, and the daemon
# starts at login - before Doom is ever installed - so it creates ~/.emacs.d and
# then shadows Doom permanently. Move it aside, then restart so emacsclient
# frames come up as Doom rather than the stock Emacs the daemon started as.
cmd_activate() {
	if [[ -e "$HOME/.emacs.d" ]]; then
		local stray
		stray="$tmp/dot-emacs.d-$(date +%Y%m%d-%H%M%S)"
		mv "$HOME/.emacs.d" "$stray"
		echo "moved stray ~/.emacs.d aside to $stray (it was shadowing $doom_dir)"
	fi

	if wt_emacs_restart; then
		echo "restarted the Emacs daemon so it picks up Doom"
	else
		# No unit or agent yet (e.g. mid-onboarding, before the first
		# activation) is fine - there is simply no daemon to restart.
		echo "no Emacs daemon to restart"
	fi
}

cmd_install() {
	[[ -e "$doom_dir" ]] && die "$doom_dir already exists - use 'boom upgrade'"

	install_doom || die "install failed; $doom_dir is left in place for inspection"

	cmd_activate
	echo "Doom installed at $doom_dir"
}

# Reinstalling a revision that is already checked out costs minutes and
# restarts the daemon to arrive where it started, and `just upgrade` runs this
# every time. Only a full sha can be compared without a network round trip, so
# a tag or branch passed through DOOM_REF always rebuilds.
cmd_upgrade() {
	local force=
	case "${1:-}" in
		"") ;;
		-f | --force) force=1 ;;
		*) die "unknown option for upgrade: $1" ;;
	esac

	[[ -d "$doom_dir" ]] || die "no Doom at $doom_dir - run 'boom install' first"

	if [[ -z "$force" && "$doom_ref" =~ ^[0-9a-f]{40}$ ]]; then
		local head
		head="$(git -C "$doom_dir" rev-parse HEAD 2>/dev/null || true)"
		if [[ "$head" == "$doom_ref" ]]; then
			echo "Doom is already at ${doom_ref:0:9}, nothing to do (--force rebuilds anyway)"
			return 0
		fi
	fi

	local backup
	backup="$tmp/emacs-$(date +%Y%m%d-%H%M%S)"
	mv "$doom_dir" "$backup"
	echo "previous configuration backed up at $backup"

	if ! install_doom; then
		rm -rf "${doom_dir:?}"
		mv "$backup" "$doom_dir"
		cmd_activate
		die "upgrade failed, rolled back to the previous configuration"
	fi

	cmd_activate
	echo "Doom upgraded at $doom_dir (previous checkout: $backup)"
}

case "${1:-}" in
	install) cmd_install ;;
	upgrade) cmd_upgrade "${2:-}" ;;
	activate) cmd_activate ;;
	-h | --help | help)
		usage
		exit 0
		;;
	*)
		usage
		exit 1
		;;
esac
