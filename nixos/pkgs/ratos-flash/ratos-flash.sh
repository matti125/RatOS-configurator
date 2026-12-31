# ratos-flash - flashes firmware built with the system to a USB-connected MCU.
#
# Runs as root from ratos-flash@.service; the configurator starts that unit
# instead of running a script with sudo. The one argument is the unit's
# instance name:
#
#   path|<serial>|<mcu path>|<flash path>   reboot the board into its bootloader
#                                           through <flash path> (default: the
#                                           MCU path) and flash it
#   dfu|<serial>|<mcu path>|                flash the board that is waiting in
#                                           DFU mode
#
# <serial> names the firmware (@firmware@/<serial>), <mcu path> is the serial
# link that comes back once the new firmware runs. This follows
# configuration/scripts/flash-path.sh, which does the same on Raspberry Pi OS
# with the firmware compiled in the Kalico checkout.
#
# The argument comes from an unprivileged user, so everything in it is checked
# and the firmware can only come from the system's own set.

set -u

firmware_dir=@firmware@
tools_dir=@tools@
python=@python@

IFS='|' read -r mode serial mcu flash_path <<< "${1:-}"

fail() { echo "ERROR: $*"; exit 1; }

case "$mode" in path | dfu) ;; *) fail "unknown request '$mode'" ;; esac
[[ "$serial" =~ ^[a-z0-9][a-z0-9-]*$ ]] || fail "invalid firmware name '$serial'"
valid_device() { [[ "$1" =~ ^/dev/[A-Za-z0-9._:+/-]+$ ]] && [[ "$1" != *..* ]]; }
valid_device "$mcu" || fail "invalid MCU path '$mcu'"
flash_path=${flash_path:-$mcu}
valid_device "$flash_path" || fail "invalid flash path '$flash_path'"

dir=$firmware_dir/$serial
[ -f "$dir/flash.env" ] || fail "this system has no firmware for '$serial'"
MCU="" FLASH_START="" FILE=""
while IFS='=' read -r key value; do
	case "$key" in MCU) MCU=$value ;; FLASH_START) FLASH_START=$value ;; FILE) FILE=$value ;; esac
done < "$dir/flash.env"
[ -n "$MCU" ] && [ -f "$dir/$FILE" ] || fail "the firmware for '$serial' is incomplete"

readonly DFU_USB_ID="0483:df11"
# Seconds to wait for the MCU to come back after flashing
readonly MCU_WAIT_TIMEOUT=${MCU_WAIT_TIMEOUT:-20}
# Seconds a new DFU device has to stay connected before the board counts as stuck in DFU mode.
# A board passes through DFU mode briefly on every flash.
readonly DFU_SETTLE_TIME=${DFU_SETTLE_TIME:-5}

dfu_device_count() { lsusb | grep -c "$DFU_USB_ID"; }

# Prints "mcu" once the MCU's serial link exists, "dfu" once a new DFU device
# has stayed connected for DFU_SETTLE_TIME seconds, or "timeout".
wait_for_mcu() {
	local dfu_before=$1 dfu_seconds=0
	local deadline=$((SECONDS + MCU_WAIT_TIMEOUT))
	while ((SECONDS < deadline)); do
		if [ -h "$mcu" ]; then
			echo "mcu"
			return
		fi
		if (($(dfu_device_count) > dfu_before)); then
			dfu_seconds=$((dfu_seconds + 1))
			if ((dfu_seconds >= DFU_SETTLE_TIME)); then
				echo "dfu"
				return
			fi
		else
			dfu_seconds=0
		fi
		sleep 1
	done
	if [ -h "$mcu" ]; then echo "mcu"; else echo "timeout"; fi
}

# flash_usb.py finds its helper programs relative to the working directory.
flash() {
	local args=(-t "$MCU" -d "$1" --no-sudo)
	[ -n "$FLASH_START" ] && args+=(-s "$FLASH_START")
	(cd "$tools_dir" && "$python" scripts/flash_usb.py "${args[@]}" "$dir/$FILE")
}

systemctl stop klipper
trap 'systemctl start klipper' EXIT

dfu_before=$(dfu_device_count)
result="not_connected"
if [ "$mode" = dfu ]; then
	[ "$dfu_before" -eq 1 ] || fail "expected one board in DFU mode ($DFU_USB_ID), found $dfu_before"
	echo "Flashing $serial through $DFU_USB_ID"
	flash "$DFU_USB_ID"
	result=$(wait_for_mcu 1)
elif [ -h "$flash_path" ]; then
	echo "Flashing $mcu through $flash_path"
	flash "$flash_path"
	result=$(wait_for_mcu "$dfu_before")
	# Only flash through the DFU USB ID when this board is the only one in DFU mode.
	if [ "$result" != "mcu" ] && [ "$dfu_before" -eq 0 ] && [ "$(dfu_device_count)" -eq 1 ]; then
		echo "$mcu didn't come back and is in DFU mode. Flashing it through $DFU_USB_ID..."
		flash "$DFU_USB_ID"
		result=$(wait_for_mcu 1)
	fi
else
	echo "$mcu doesn't seem to be connected, it was not found at $flash_path"
fi

if [ "$result" = "mcu" ]; then
	echo "Flashing successful."
	exit 0
fi
echo "Flashing failed."
if [ "$result" = "not_connected" ]; then
	echo "It was not found at $flash_path."
elif [ "$(dfu_device_count)" -gt "$dfu_before" ] || [ "$mode" = dfu ] && [ "$(dfu_device_count)" -gt 0 ]; then
	echo "It is still in DFU mode ($DFU_USB_ID)."
else
	echo "It did not come back within ${MCU_WAIT_TIMEOUT}s. Check its connection."
fi
exit 1
