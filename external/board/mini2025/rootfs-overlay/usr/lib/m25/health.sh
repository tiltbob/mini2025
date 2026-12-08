# shellcheck shell=sh
# Resume-health checks. Each probe prints "status detail" where status is
#   ok      device present and responding
#   broken  device present (or expected) but not responding
#   absent  device/driver not there in this configuration
# health_run compares against the pre-suspend baseline: a device counts as
# "broken after resume" only if it was ok before the suspend.

HEALTH_DEVICES="display keyboard touchpad gamepad imu fan wifi hub bluetooth"

probe_display() {
	if [ -d /sys/module/amdgpu ]; then
		for _c in /sys/class/drm/card*-eDP-*; do
			[ -e "$_c/status" ] || continue
			if [ "$(rd "$_c/status")" = connected ] && [ "$(rd "$_c/enabled")" = enabled ]; then
				echo "ok ${_c##*/} enabled dpms=$(rd "$_c/dpms")"; return
			fi
			echo "broken ${_c##*/} status=$(rd "$_c/status") enabled=$(rd "$_c/enabled")"; return
		done
		echo "broken amdgpu loaded but no eDP connector"; return
	fi
	[ -e /dev/fb0 ] && { echo "ok firmware framebuffer $(rd /sys/class/graphics/fb0/name)"; return; }
	echo "absent no framebuffer"
}

probe_keyboard() {
	_e=$(input_event_by_name "eyboard") && { echo "ok $(rd "/sys/class/input/${_e##*/}/device/name")"; return; }
	echo "absent no keyboard input device"
}

probe_touchpad() {
	for _d in /sys/class/input/event*; do
		_n=$(rd "$_d/device/name")
		case $_n in *0911:5288*|*[Tt]ouchpad*|*[Tt]ouch[Pp]ad*)
			# the i2c-hid device must still be bound to its driver
			if [ -e "$_d/device/device/driver" ]; then echo "ok $_n"; else echo "broken $_n has no driver"; fi
			return ;;
		esac
	done
	echo "absent no touchpad input device"
}

probe_gamepad() {
	for _id in "045e 028e" "2f24 0137"; do
		# shellcheck disable=SC2086
		_d=$(usb_find $_id | head -n 1)
		[ -n "$_d" ] || continue
		_bound=0
		for _i in "$_d":*; do [ -e "$_i/driver" ] && _bound=1; done
		if [ "$_bound" = 1 ]; then echo "ok usb $(echo "$_id" | tr ' ' ':') ${_d##*/}"; else echo "broken usb $(echo "$_id" | tr ' ' ':') present, no driver bound"; fi
		return
	done
	echo "absent gamepad not enumerated"
}

probe_imu() {
	for _d in /sys/bus/iio/devices/iio:device*; do
		case $(rd "$_d/name") in bmi2*) ;; *) continue ;; esac
		if _v=$(cat "$_d/in_accel_x_raw" 2>&1) && _w=$(cat "$_d/in_accel_z_raw" 2>&1); then
			echo "ok $(rd "$_d/name") accel x=$_v z=$_w"
		else
			echo "broken $(rd "$_d/name") read failed: $_v"
		fi
		return
	done
	echo "absent no bmi2xx iio device"
}

probe_fan() {
	_h=$(fan_hwmon) || { echo "absent gpd_fan not loaded"; return; }
	if _r=$(cat "$_h/fan1_input" 2>&1) && _m=$(cat "$_h/pwm1_enable" 2>&1); then
		echo "ok rpm=$_r pwm1_enable=$_m"
	else
		echo "broken gpd_fan read failed: $_r"
	fi
}

probe_wifi() {
	for _n in /sys/class/net/*; do
		[ -e "$_n/phy80211" ] || continue
		_if=${_n##*/}
		ip link set "$_if" up 2>/dev/null || { echo "broken $_if: cannot bring link up"; return; }
		_bss=$(iw dev "$_if" scan 2>/dev/null | grep -c '^BSS ')
		if [ "$_bss" -gt 0 ]; then echo "ok $_if scan found $_bss networks"
		else
			# retry once: a scan right after resume can be refused as busy
			sleep 3
			_bss=$(iw dev "$_if" scan 2>/dev/null | grep -c '^BSS ')
			if [ "$_bss" -gt 0 ]; then echo "ok $_if scan found $_bss networks"; else echo "broken $_if scan found no networks"; fi
		fi
		return
	done
	echo "absent no wireless interface"
}

probe_hub() {
	_d=$(hub_dev)
	[ -n "$_d" ] && { echo "ok ${_d##*/} children=$(ls -d "$_d"/[0-9]*-*[0-9] 2>/dev/null | wc -l)"; return; }
	echo "absent 05e3:0606 not enumerated"
}

probe_bluetooth() {
	for _b in /sys/class/bluetooth/hci*; do
		[ -e "$_b" ] && { echo "ok ${_b##*/}"; return; }
	done
	echo "absent no hci device"
}

# health_snapshot <file>: one "device=status detail" line per device.
health_snapshot() {
	local _dev
	: > "$1"
	for _dev in $HEALTH_DEVICES; do
		printf '%s=%s\n' "$_dev" "$("probe_$_dev")" >> "$1"
	done
}

# health_compare <baseline> <after> <out.env>: sets HEALTH_BROKEN.
health_compare() {
	local _dev _b _a
	HEALTH_BROKEN=""
	for _dev in $HEALTH_DEVICES; do
		_b=$(sed -n "s/^$_dev=//p" "$1"); _a=$(sed -n "s/^$_dev=//p" "$2")
		case "${_b%% *}/${_a%% *}" in
		ok/ok|absent/*|broken/*) ;;   # only "worked before, not after" counts
		*) HEALTH_BROKEN="$HEALTH_BROKEN $_dev" ;;
		esac
	done
	HEALTH_BROKEN=${HEALTH_BROKEN# }
	kv_put "$3" health_broken "$HEALTH_BROKEN"
}

# Interactive checks: the operator proves each input device still works.
# Appends "<device>_interactive=ok|no-response|absent" lines to <file>.
health_interactive() {
	local _out _x _tp _d _gp _imu _a _b _i _moved
	_out=$1
	prompt_box "RESUME CHECK - needs you, about one minute" "Follow each prompt within 20 seconds."
	printf 'Can you read this? Press ENTER on the built-in keyboard... '
	if read -r -t 20 _x; then echo "display_interactive=ok" >> "$_out"; echo "keyboard_interactive=ok" >> "$_out"
	else echo; echo "display_interactive=no-response" >> "$_out"; echo "keyboard_interactive=no-response" >> "$_out"; fi

	_tp=""
	for _d in /sys/class/input/event*; do
		case $(rd "$_d/device/name") in *0911:5288*|*[Tt]ouchpad*) _tp=/dev/input/${_d##*/}; break ;; esac
	done
	if [ -n "$_tp" ]; then
		printf 'Touch the touchpad now... '
		if wait_input_event "$_tp" 20; then echo ok; echo "touchpad_interactive=ok" >> "$_out"; else echo "NO RESPONSE"; echo "touchpad_interactive=no-response" >> "$_out"; fi
	else echo "touchpad_interactive=absent" >> "$_out"; fi

	_gp=$(input_event_by_name "X-Box") || _gp=$(input_event_by_name "Xbox") || _gp=$(input_event_by_name "360") || _gp=""
	if [ -n "$_gp" ]; then
		printf 'Press any gamepad button (A/B/X/Y) now... '
		if wait_input_event "$_gp" 20; then echo ok; echo "gamepad_interactive=ok" >> "$_out"; else echo "NO RESPONSE"; echo "gamepad_interactive=no-response" >> "$_out"; fi
	else echo "gamepad_interactive=absent" >> "$_out"; fi

	_imu=""
	for _d in /sys/bus/iio/devices/iio:device*; do case $(rd "$_d/name") in bmi2*) _imu=$_d ;; esac; done
	if [ -n "$_imu" ]; then
		printf 'Tilt or shake the device for 5 seconds... '
		_a=$(rd "$_imu/in_accel_x_raw"); _moved=0; _i=0
		while [ "$_i" -lt 25 ]; do
			_b=$(rd "$_imu/in_accel_x_raw")
			[ -n "$_a" ] && [ -n "$_b" ] && [ $((_a - _b)) -gt 300 -o $((_b - _a)) -gt 300 ] && _moved=1
			sleep 0.2; _i=$((_i + 1))
		done
		if [ "$_moved" = 1 ]; then echo ok; echo "imu_interactive=ok" >> "$_out"; else echo "NO CHANGE"; echo "imu_interactive=no-response" >> "$_out"; fi
	else echo "imu_interactive=absent" >> "$_out"; fi
}
