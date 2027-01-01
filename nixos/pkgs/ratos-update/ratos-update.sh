# ratos-update - updates the RatOS system from the binary cache, and rolls back.
#
#   ratos-update status      what runs now, what boots next, what the cache offers
#   ratos-update check       exit 0 if the cache offers another system, 1 if not
#   ratos-update apply       fetch the offered system and make it the one that
#                            boots next; it takes effect on reboot
#                            (--allow-older: also take an older system)
#   ratos-update rollback    make the previous system the one that boots next
#   ratos-update list        the systems kept on this printer
#   ratos-update versions    the installed and the offered version, in a form
#                            that programs can compare (for Moonraker)
#
# A system is one store path holding everything: kernel, Kalico, MCU firmware,
# the configurator, the RatOS configuration. The cache (`nixos/build.sh cache`)
# holds such paths, signed, and a small file per board naming the current one.
# Updating fetches that path, which downloads only what this printer lacks,
# and records it as a new generation. Earlier generations stay until they are
# deleted, so going back is a matter of choosing one.
#
# Only signed paths are accepted (nix.settings.trusted-public-keys). The file
# that names the current system is not signed, so whoever controls the cache
# host could point it at an older signed system. apply therefore refuses a
# system whose source is older than that of the one it would replace.
#
# Each update leaves the systems kept at $keep (the newest ones) and removes
# what only older ones needed. The running system is never removed.
#
# apply and rollback need root. Run by anyone else they start
# ratos-update@apply.service or ratos-update@rollback.service, which the
# printer's user may do, and print what the service says. That is how the
# configurator and Moonraker's update manager run them.

set -euo pipefail

machine=@machine@
cache=@cache@
profile=/nix/var/nix/profiles/system
keep=3

usage() { sed -n '3,12p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
# Goes on as root, or hands the action to its service and exits with its result.
need_root() {
	[ "$(id -u)" -eq 0 ] && return 0
	if [ $# -gt 1 ]; then
		echo "ratos-update $* must run as root"
		exit 1
	fi
	local unit="ratos-update@$1.service" cursor status=0
	cursor=$(journalctl --lines 0 --show-cursor --quiet | sed -n 's/^-- cursor: //p')
	systemctl start "$unit" || status=$?
	journalctl --unit "$unit" ${cursor:+--after-cursor "$cursor"} --output cat --no-pager || true
	# Don't leave the unit behind as a failed part of the system.
	[ "$status" -eq 0 ] || systemctl reset-failed "$unit" 2> /dev/null || true
	exit "$status"
}
version_of() { cat "$1/ratos-version" 2>/dev/null || echo "unknown"; }
# When a system's source is from, in seconds; 0 for one that does not say.
source_date_of() {
	local date
	date=$(cat "$1/ratos-source-date" 2>/dev/null || echo 0)
	[[ "$date" =~ ^[0-9]+$ ]] || date=0
	echo "$date"
}

# Prints the store path the cache offers for this board.
offered() {
	[ -n "$cache" ] || { echo "No binary cache is configured for this system (ratos.binaryCache)." >&2; return 1; }
	local path
	path=$(curl --fail --silent --show-error --location --max-time 30 "$cache/system-$machine") || {
		echo "Could not read $cache/system-$machine" >&2
		return 1
	}
	# The file is not signed, so it is not trusted to be anything but a store path.
	[[ "$path" =~ ^/nix/store/[a-z0-9]{32}-[A-Za-z0-9._+-]+$ ]] || {
		echo "$cache/system-$machine does not name a system" >&2
		return 1
	}
	echo "$path"
}

# A version that programs can compare as a semantic version:
# <release>-<time of the source, UTC>.<commit>[.dirty]. The time comes first
# because it is what decides whether a system is newer (see apply).
comparable() {
	local version=$1 date=$2 release stamp=0 commit out
	# The tag may carry a prefix, as in source/v2.1.3-38-g0123abc.
	release=$(sed -n 's/^\([^0-9]*[/]\)\{0,1\}v\{0,1\}\([0-9]\+\.[0-9]\+\.[0-9]\+\).*/\2/p' <<< "$version")
	[ "$date" -gt 0 ] && stamp=$(date --utc --date "@$date" +%Y%m%d%H%M)
	commit=$(grep --only-matching 'g[0-9a-f]\{7,\}' <<< "$version" | head -n 1 || true)
	out="${release:-0.0.0}-$stamp${commit:+.$commit}"
	[[ "$version" == *-dirty ]] && out+=.dirty
	echo "$out"
}

# Prints the comparable version of the system the cache offers, given the
# comparable version and the source date of the installed one. The cache
# says which version it offers in a file of its own, which is not signed
# either; it decides only what is shown, never what is installed.
offered_comparable() {
	local installed=$1 installed_date=$2 info version
	info=$(curl --fail --silent --location --max-time 30 "$cache/system-$machine.version" 2> /dev/null || true)
	local pattern='^([A-Za-z0-9._+/-]{1,80}) ([0-9]{1,12})$'
	if [[ "$info" =~ $pattern ]]; then
		version=$(comparable "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}")
	else
		# A cache that does not say: something later than what is installed.
		version=$(comparable "unknown" "$((installed_date + 60))")
	fi
	# Another system built from the same source, with other settings.
	[ "$version" = "$installed" ] && version+=.rebuilt
	echo "$version"
}

activate_for_next_boot() {
	nix-env --profile "$profile" --set "$1"
	"$1/bin/switch-to-configuration" boot
}

case "${1:-}" in
status)
	running=$(readlink -f /run/current-system)
	next=$(readlink -f "$profile")
	echo "running:    $(version_of "$running")  $running"
	if [ "$next" != "$running" ]; then
		echo "next boot:  $(version_of "$next")  $next"
	fi
	if path=$(offered 2>/dev/null); then
		if [ "$path" = "$next" ]; then
			echo "cache:      nothing newer"
		else
			echo "cache:      offers $path"
		fi
	else
		echo "cache:      $(offered 2>&1 >/dev/null || true)"
	fi
	;;
check)
	path=$(offered)
	[ "$path" != "$(readlink -f "$profile")" ] && echo "$path"
	;;
apply)
	need_root "$@"
	path=$(offered)
	if [ "$path" = "$(readlink -f "$profile")" ]; then
		echo "Already up to date."
		exit 0
	fi
	echo "Fetching $path"
	# No root is added here: the profile becomes one below.
	nix-store --realise "$path" > /dev/null 2> >(grep -v "add-root" >&2)
	[ -x "$path/bin/switch-to-configuration" ] || { echo "$path is not a system"; exit 1; }
	if [ "${2:-}" != "--allow-older" ] &&
		[ "$(source_date_of "$path")" -lt "$(source_date_of "$(readlink -f "$profile")")" ]; then
		echo "The offered system ($(version_of "$path")) is older than the current one ($(version_of "$(readlink -f "$profile")")). Not updating."
		echo "To take it anyway: ratos-update apply --allow-older"
		exit 1
	fi
	activate_for_next_boot "$path"
	# Old systems go only after the new one is in place.
	nix-env --profile "$profile" --delete-generations "+$keep" || true
	"$path/bin/switch-to-configuration" boot > /dev/null || true
	nix-store --gc > /dev/null 2>&1 || echo "Could not remove old files; the update itself is done."
	echo "Updated to $(version_of "$path"). Reboot to start it."
	;;
rollback)
	need_root "$@"
	before=$(readlink -f "$profile")
	nix-env --profile "$profile" --rollback
	after=$(readlink -f "$profile")
	if [ "$after" = "$before" ]; then
		echo "There is no earlier system to go back to."
		exit 1
	fi
	"$after/bin/switch-to-configuration" boot
	echo "Went back to $(version_of "$after"). Reboot to start it."
	;;
list)
	current=$(readlink "$profile")
	for link in "$profile"-*-link; do
		[ -e "$link" ] || continue
		mark=" "
		[ "$(basename "$link")" = "$current" ] && mark="*"
		number=${link##*system-}
		echo "$mark ${number%-link}  $(version_of "$link")  $(readlink -f "$link")"
	done
	;;
versions)
	next=$(readlink -f "$profile")
	date=$(source_date_of "$next")
	installed=$(comparable "$(version_of "$next")" "$date")
	echo "installed $installed"
	[ "${2:-}" = "--installed" ] && exit 0
	if path=$(offered 2> /dev/null) && [ "$path" != "$next" ]; then
		echo "offered $(offered_comparable "$installed" "$date")"
	else
		echo "offered $installed"
	fi
	;;
*) usage ;;
esac
