# shellcheck shell=sh
# Common helpers for the mini2025 sleep harness (busybox ash).

M25_ETC=${M25_ETC:-/etc/m25}
M25_SHARE=${M25_SHARE:-/usr/share/m25}
M25_RUN=${M25_RUN:-/run/m25}
DATA_MNT=${DATA_MNT:-/mnt/data}
DATA_LABEL=M25DATA
DBG=/sys/kernel/debug

# ---- output -----------------------------------------------------------------
# say: progress line to the screen, the run log and the kernel log (so it is
# interleaved with driver messages in every captured dmesg).
say() {
	printf '%s\n' "$*"
	[ -n "${RUNDIR:-}" ] && printf '%s %s\n' "$(date -u +%H:%M:%S)" "$*" >> "$RUNDIR/progress.log"
	printf 'm25: %s\n' "$*" > /dev/kmsg 2>/dev/null || true
}

banner() {
	printf '\n\033[1;37;44m %-70s \033[0m\n' "$*"
	[ -n "${RUNDIR:-}" ] && printf '%s == %s\n' "$(date -u +%H:%M:%S)" "$*" >> "$RUNDIR/progress.log"
	printf 'm25: == %s\n' "$*" > /dev/kmsg 2>/dev/null || true
}

warn() { say "WARNING: $*"; }

# Loud prompt for the manual test steps.
prompt_box() {
	printf '\n\033[1;30;43m%-72s\033[0m\n' " "
	for _l in "$@"; do printf '\033[1;30;43m  %-70s\033[0m\n' "$_l"; done
	printf '\033[1;30;43m%-72s\033[0m\n\n' " "
	printf 'm25: PROMPT %s\n' "$*" > /dev/kmsg 2>/dev/null || true
}

# ---- small utilities ----------------------------------------------------------
rd() { cat "$1" 2>/dev/null || true; }           # read a sysfs file, never fail
boottime() { cut -d' ' -f1 /proc/uptime; }       # seconds, includes time asleep
calc() { awk "BEGIN { printf \"$1\", $2 }"; }
now_utc() { date -u +%Y%m%dT%H%M%SZ; }

# key=value files: values are restricted to one line; never sourced.
kv_get() { # file key [default]
	_v=$(sed -n "s/^[[:space:]]*$2[[:space:]]*=[[:space:]]*//p" "$1" 2>/dev/null | tr -d '\r' | tail -n 1)
	printf '%s' "${_v:-${3:-}}"
}
kv_put() { # file key value
	printf '%s=%s\n' "$2" "$(printf '%s' "$3" | tr '\n\r' '  ')" >> "$1"
}

cmdline_get() { # m25.plan -> value ("" if absent)
	tr ' ' '\n' < /proc/cmdline | sed -n "s/^$1=//p" | tail -n 1
}

# Kernel parameters that are not part of the standard boot line: this is what
# distinguishes e.g. the acpi.ec_no_wakeup=1 runs in the report.
cmdline_extra() {
	tr ' ' '\n' < /proc/cmdline | grep -v -E '^(BOOT_IMAGE=|initrd=|console=|fbcon=|m25\.|quiet$|loglevel=|log_buf_len=|$)' | tr '\n' ' ' | sed 's/ $//'
}

# ---- results partition --------------------------------------------------------
# Only a partition labelled M25DATA that sits on a USB device is accepted, so
# nothing on the internal disk can ever be mounted by the harness.
data_find() {
	local _b _n
	for _b in /sys/class/block/*; do
		_n=${_b##*/}
		[ -e "/dev/$_n" ] || continue
		case $(readlink -f "$_b") in */usb[0-9]*/*) ;; *) continue ;; esac
		if blkid "/dev/$_n" 2>/dev/null | grep -q "LABEL=\"$DATA_LABEL\""; then
			printf '/dev/%s' "$_n"
			return 0
		fi
	done
	return 1
}

data_mounted() { grep -q " $DATA_MNT vfat " /proc/mounts; }

# DATA_ERR holds the reason for the last failure, for the operator.
DATA_ERR=""
data_mount() {
	local _dev _try
	data_mounted && return 0
	mkdir -p "$DATA_MNT"
	_try=0
	while [ "$_try" -lt 5 ]; do
		if _dev=$(data_find); then
			DATA_ERR=$(mount -t vfat -o rw,noatime,utf8,errors=remount-ro "$_dev" "$DATA_MNT" 2>&1) && return 0
			DATA_ERR="mount $_dev: $DATA_ERR"
		else
			DATA_ERR="no USB partition labelled $DATA_LABEL"
		fi
		_try=$((_try + 1))
		sleep 1
	done
	return 1
}

data_umount() {
	data_mounted || return 0
	sync
	umount "$DATA_MNT" 2>/dev/null || { sleep 1; umount "$DATA_MNT" 2>/dev/null; } || true
}

data_wait() { # seconds
	local _t
	_t=0
	while [ "$_t" -lt "$1" ]; do
		data_find >/dev/null && return 0
		sleep 1
		_t=$((_t + 1))
	done
	return 1
}

# Results are written to tmpfs first and copied to the stick at checkpoints.
# The stick is mounted only for the copy, so a hard power-off during a hung
# suspend cannot corrupt it, and configurations that run with the USB stack
# unloaded still keep their data (it is copied once USB is back).
FLUSH_PENDING=0
flush_results() { # [subdir relative to RUNDIR]; no argument = everything
	local _dst _f _rc
	[ -n "${RUNDIR:-}" ] || return 0
	if ! data_mount; then
		FLUSH_PENDING=1
		return 1
	fi
	_dst="$DATA_MNT/results/$RUN_NAME"
	mkdir -p "$_dst"
	if [ "$FLUSH_PENDING" = 1 ] || [ -z "${1:-}" ]; then
		cp -r "$RUNDIR/." "$_dst/" 2>/dev/null
	else
		for _f in "$RUNDIR"/*; do [ -f "$_f" ] && cp "$_f" "$_dst/"; done
		mkdir -p "$_dst/$1"
		cp -r "$RUNDIR/$1/." "$_dst/$1/" 2>/dev/null
	fi
	_rc=$?
	data_umount
	[ "$_rc" = 0 ] && FLUSH_PENDING=0
	return "$_rc"
}

# ---- hardware lookups ----------------------------------------------------------
battery_dir() {
	for _p in /sys/class/power_supply/*; do
		[ "$(rd "$_p/type")" = Battery ] || continue
		# skip HID/peripheral batteries
		[ "$(rd "$_p/scope")" = Device ] && continue
		printf '%s' "$_p"; return 0
	done
	return 1
}

ac_online() { # 1, 0 or "" when unknown
	local _p _seen=""
	for _p in /sys/class/power_supply/*; do
		case $(rd "$_p/type") in Mains|USB*) ;; *) continue ;; esac
		[ "$(rd "$_p/online")" = 1 ] && { printf 1; return; }
		_seen=1
	done
	[ -n "${_seen:-}" ] && printf 0
	return 0
}

# Battery energy in uWh ("" if unknown). Falls back to charge * voltage.
battery_energy_uwh() {
	_b=$(battery_dir) || return 0
	if [ -r "$_b/energy_now" ]; then
		cat "$_b/energy_now"
	elif [ -r "$_b/charge_now" ] && [ -r "$_b/voltage_now" ]; then
		awk -v c="$(cat "$_b/charge_now")" -v v="$(cat "$_b/voltage_now")" 'BEGIN { printf "%.0f", c * v / 1e6 }'
	fi
}

max_temp_mc() { # highest temperature in millidegrees C across thermal zones and hwmon
	local _m _f _v
	_m=0
	for _f in /sys/class/thermal/thermal_zone*/temp /sys/class/hwmon/hwmon*/temp*_input; do
		_v=$(rd "$_f")
		case $_v in ''|*[!0-9]*) continue ;; esac
		[ "$_v" -gt "$_m" ] && [ "$_v" -lt 150000 ] && _m=$_v
	done
	printf '%s' "$_m"
}

rtc_dir() {
	for _r in /sys/class/rtc/rtc*; do
		[ -e "$_r/wakealarm" ] && { printf '%s' "$_r"; return 0; }
	done
	return 1
}

lid_state() { # open | closed | "" (no lid device)
	sed -n 's/^state:[[:space:]]*//p' /proc/acpi/button/lid/*/state 2>/dev/null | head -n 1
}

input_event_by_name() { # substring of the input device name -> /dev/input/eventN
	local _d
	for _d in /sys/class/input/event*; do
		case $(rd "$_d/device/name") in *"$1"*) printf '/dev/input/%s' "${_d##*/}"; return 0 ;; esac
	done
	return 1
}

# Wait up to $2 seconds for one input event (24 bytes) from device $1.
wait_input_event() {
	[ -e "$1" ] || return 2
	[ "$(timeout "$2" dd if="$1" bs=24 count=1 2>/dev/null | wc -c)" -ge 24 ]
}

usb_find() { # vid pid -> sysfs device dirs, one per line
	for _d in /sys/bus/usb/devices/*; do
		[ "$(rd "$_d/idVendor")" = "$1" ] && [ "$(rd "$_d/idProduct")" = "$2" ] && printf '%s\n' "$_d"
	done
	return 0
}
