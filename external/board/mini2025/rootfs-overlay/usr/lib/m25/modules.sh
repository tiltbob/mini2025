# shellcheck shell=sh
# Driver-group loading/unloading, fan and hub control.

GROUPS_CONF=$M25_ETC/groups.conf
GROUP_STATE=$M25_RUN/groups
LOADED_GROUPS=""        # in load order

group_items() { sed -n "s/^$1[[:space:]]*=[[:space:]]*//p" "$GROUPS_CONF" | tail -n 1; }
group_exists() { grep -q "^$1[[:space:]]*=" "$GROUPS_CONF"; }
group_loaded() { case " $LOADED_GROUPS " in *" $1 "*) return 0 ;; esac; return 1; }
group_sticky() { case " $(group_items STICKY) " in *" $1 "*) return 0 ;; esac; return 1; }

mods_now() { awk '{print $1}' /proc/modules | sort; }

# Expand "modules=" from a plan into an ordered group list.
expand_modules() {
	_out=""
	for _g in $(printf '%s' "$1" | tr ',' ' '); do
		case $_g in
		none) ;;
		full) _out="$_out $(group_items FULL)" ;;
		-*) _out=$(printf '%s' " $_out " | sed "s/ ${_g#-} / /g") ;;
		*) _out="$_out $_g" ;;
		esac
	done
	# de-duplicate, keep order
	printf '%s\n' $_out | awk 'NF && !s[$0]++' | tr '\n' ' ' | sed 's/ $//'
}

load_item() {
	local _d _cls _m _pass
	case $1 in
	@pci:*)
		_cls=${1#@pci:}
		for _d in /sys/bus/pci/devices/*; do
			case $(rd "$_d/class") in 0x"$_cls"*) modprobe -q "$(rd "$_d/modalias")" 2>/dev/null || true ;; esac
		done ;;
	@all)
		# two passes: buses created by the first pass expose new devices
		for _pass in 1 2; do
			find /sys/devices -name modalias -type f 2>/dev/null | while read -r _m; do
				modprobe -q "$(cat "$_m" 2>/dev/null)" 2>/dev/null || true
			done
			sleep 2
		done ;;
	*)
		modprobe "$1" 2>> "$M25_RUN/modprobe.err" || echo "modprobe $1 failed" >> "$M25_RUN/modprobe.err" ;;
	esac
}

group_load() {
	local _i
	group_loaded "$1" && return 0
	if ! group_exists "$1"; then warn "unknown driver group '$1'"; return 1; fi
	mkdir -p "$GROUP_STATE"
	mods_now > "$GROUP_STATE/.before"
	for _i in $(group_items "$1"); do load_item "$_i"; done
	# let probing, firmware loading and enumeration finish
	sleep 3
	mods_now > "$GROUP_STATE/.after"
	comm -13 "$GROUP_STATE/.before" "$GROUP_STATE/.after" > "$GROUP_STATE/$1"
	LOADED_GROUPS="$LOADED_GROUPS $1"
	LOADED_GROUPS=${LOADED_GROUPS# }
}

group_unload() {
	local _m _pass _left=0
	group_loaded "$1" || return 0
	if group_sticky "$1"; then return 1; fi
	[ "$1" = fan ] && fan_set_ec
	# several passes: dependencies come free one layer at a time
	for _pass in 1 2 3 4 5; do
		_left=0
		while read -r _m; do
			[ -d "/sys/module/$_m" ] || continue
			rmmod "$_m" 2>/dev/null || _left=1
		done < "$GROUP_STATE/$1"
		[ "$_left" = 0 ] && break
		sleep 1
	done
	LOADED_GROUPS=$(printf '%s' " $LOADED_GROUPS " | sed "s/ $1 / /; s/^ *//; s/ *$//")
	if [ "$_left" = 1 ]; then
		warn "group $1: some modules stayed loaded: $(while read -r _m; do [ -d "/sys/module/$_m" ] && printf '%s ' "$_m"; done < "$GROUP_STATE/$1")"
	fi
	return 0
}

# Make the loaded set equal to the wanted (ordered) list.
# Returns 1 and sets MODULES_SKIP_REASON if that needs unloading a sticky group.
MODULES_SKIP_REASON=""
modules_apply() {
	local _g _rev _want
	_want=" $1 "
	MODULES_SKIP_REASON=""
	for _g in $LOADED_GROUPS; do
		case $_want in *" $_g "*) continue ;; esac
		if group_sticky "$_g"; then
			MODULES_SKIP_REASON="needs group '$_g' unloaded, which is only possible by rebooting"
			return 1
		fi
	done
	# unload in reverse load order
	_rev=""
	for _g in $LOADED_GROUPS; do _rev="$_g $_rev"; done
	for _g in $_rev; do
		case $_want in *" $_g "*) ;; *)
			[ "$_g" = usb ] && data_umount
			group_unload "$_g" ;;
		esac
	done
	for _g in $1; do group_load "$_g"; done
	return 0
}

# ---- fan (gpd-fan hwmon) ---------------------------------------------------------
fan_hwmon() {
	for _h in /sys/class/hwmon/hwmon*; do
		[ "$(rd "$_h/name")" = gpd_fan ] && { printf '%s' "$_h"; return 0; }
	done
	return 1
}

# Hand the fan back to the EC. Safe to call at any time, any number of times.
# If the driver refuses the write, unbinding it makes the driver itself write
# "automatic" to the EC (gpd-fan does that in its devm release action).
fan_set_ec() {
	local _h
	_h=$(fan_hwmon) || return 0
	echo 2 > "$_h/pwm1_enable" 2>/dev/null
	if [ "$(rd "$_h/pwm1_enable")" != 2 ]; then
		warn "gpd_fan did not accept pwm1_enable=2; removing the module to restore EC control"
		rmmod gpd_fan 2>/dev/null || true
	fi
	return 0
}

fan_set_manual() { # pwm 0..255
	local _h
	_h=$(fan_hwmon) || return 1
	echo 1 > "$_h/pwm1_enable" 2>/dev/null || return 1
	echo "$1" > "$_h/pwm1" 2>/dev/null || return 1
}

# Background guard while the fan is in manual mode: restore EC control and
# flag the run if anything gets hot.
FAN_GUARD_PID=""
fan_guard_start() { # limit in millidegrees
	rm -f "$M25_RUN/overtemp"
	(
		while :; do
			_t=$(max_temp_mc)
			if [ "$_t" -ge "$1" ]; then
				fan_set_ec
				echo "$_t" > "$M25_RUN/overtemp"
				printf 'm25: OVERTEMP %s mC, fan returned to EC control\n' "$_t" > /dev/kmsg
				exit 0
			fi
			sleep 2
		done
	) &
	FAN_GUARD_PID=$!
}
fan_guard_stop() {
	[ -n "$FAN_GUARD_PID" ] && kill "$FAN_GUARD_PID" 2>/dev/null
	FAN_GUARD_PID=""
}

# ---- internal USB hub (05e3:0606) -------------------------------------------------
HUB_VID=05e3
HUB_PID=0606
HUB_UNBOUND=""
HUB_PORT_DISABLED=""

hub_dev() { usb_find "$HUB_VID" "$HUB_PID" | head -n 1; }

hub_port_attr() { # sysfs device dir -> the parent's per-port "disable" attribute
	_n=${1##*/}
	case $_n in
	*.*) _par=${_n%.*}; _port=${_n##*.} ; printf '/sys/bus/usb/devices/%s:1.0/%s-port%s/disable' "$_par" "$_par" "$_port" ;;
	*-*) _bus=${_n%%-*}; _port=${_n##*-}; printf '/sys/bus/usb/devices/%s-0:1.0/usb%s-port%s/disable' "$_bus" "$_bus" "$_port" ;;
	esac
}

hub_restore() {
	if [ -n "$HUB_UNBOUND" ]; then
		echo "$HUB_UNBOUND" > /sys/bus/usb/drivers/usb/bind 2>/dev/null || true
		HUB_UNBOUND=""
	fi
	if [ -n "$HUB_PORT_DISABLED" ]; then
		echo 0 > "$HUB_PORT_DISABLED" 2>/dev/null || true
		HUB_PORT_DISABLED=""
	fi
	sleep 2
}

# hub_apply active|unbound|portoff ; result word in HUB_STATUS
# (not printed: it must run in the main shell to remember what to restore)
HUB_STATUS=""
hub_apply() {
	local _d _a
	hub_restore
	_d=$(hub_dev)
	if [ -z "$_d" ]; then HUB_STATUS=absent; return 0; fi
	case $1 in
	active|'') HUB_STATUS=active ;;
	unbound)
		if echo "${_d##*/}" > /sys/bus/usb/drivers/usb/unbind 2>/dev/null; then
			HUB_UNBOUND=${_d##*/}; HUB_STATUS=unbound
		else HUB_STATUS=unbind-failed; fi ;;
	portoff)
		_a=$(hub_port_attr "$_d")
		if [ -w "$_a" ] && echo 1 > "$_a" 2>/dev/null; then
			HUB_PORT_DISABLED=$_a; HUB_STATUS=portoff
		else HUB_STATUS=portoff-unsupported; fi ;;
	*) HUB_STATUS=bad-hub-mode ;;
	esac
}
