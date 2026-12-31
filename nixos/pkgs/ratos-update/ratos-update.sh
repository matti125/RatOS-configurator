# ratos-update - updates the RatOS system from the binary cache, and rolls back.
#
#   ratos-update status      what runs now, what boots next, what the cache offers
#   ratos-update check       exit 0 if the cache offers another system, 1 if not
#   ratos-update apply       fetch the offered system and make it the one that
#                            boots next; it takes effect on reboot
#   ratos-update rollback    make the previous system the one that boots next
#   ratos-update list        the systems kept on this printer
#
# A system is one store path holding everything: kernel, Kalico, MCU firmware,
# the configurator, the RatOS configuration. The cache (`nixos/build.sh cache`)
# holds such paths, signed, and a small file per board naming the current one.
# Updating fetches that path, which downloads only what this printer lacks,
# and records it as a new generation. Earlier generations stay until they are
# deleted, so going back is a matter of choosing one.
#
# Only signed paths are accepted (nix.settings.trusted-public-keys). The file
# that names the current system is not signed: whoever controls the cache host
# can offer an older signed system, but nothing that was not built and signed
# for RatOS.
#
# apply and rollback need root; the configurator starts them as
# ratos-update@apply.service and ratos-update@rollback.service.

set -euo pipefail

machine=@machine@
cache=@cache@
profile=/nix/var/nix/profiles/system

usage() { sed -n '3,9p' "$0" | sed 's/^# \{0,1\}//'; exit 2; }
need_root() { [ "$(id -u)" -eq 0 ] || { echo "ratos-update $1 must run as root"; exit 1; }; }
version_of() { cat "$1/ratos-version" 2>/dev/null || echo "unknown"; }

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
	need_root apply
	path=$(offered)
	if [ "$path" = "$(readlink -f "$profile")" ]; then
		echo "Already up to date."
		exit 0
	fi
	echo "Fetching $path"
	nix-store --realise "$path" > /dev/null
	[ -x "$path/bin/switch-to-configuration" ] || { echo "$path is not a system"; exit 1; }
	activate_for_next_boot "$path"
	echo "Updated to $(version_of "$path"). Reboot to start it."
	;;
rollback)
	need_root rollback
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
*) usage ;;
esac
