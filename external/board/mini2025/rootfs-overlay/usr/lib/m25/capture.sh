# shellcheck shell=sh
# State snapshots and the suspend cycle itself.

PMC_DBG=$DBG/amd_pmc

# snapshot <dir>: everything the requirements list "before and after".
snapshot() {
	local _f _p _h _z _d _drv
	mkdir -p "$1"
	date -u +%s > "$1/epoch"
	boottime > "$1/boottime"
	grep -r . /sys/power/suspend_stats/ 2>/dev/null | sed 's|^/sys/power/suspend_stats/||' > "$1/suspend_stats.txt"
	if [ -d "$PMC_DBG" ]; then
		for _f in "$PMC_DBG"/*; do
			case ${_f##*/} in stb*) continue ;; esac
			cat "$_f" > "$1/amd_pmc_${_f##*/}.txt" 2>&1
		done
	else
		echo "amd_pmc debugfs directory not present" > "$1/amd_pmc_MISSING.txt"
	fi
	for _p in /sys/class/power_supply/*; do
		[ -e "$_p/uevent" ] || continue
		{ echo "## ${_p##*/}"; cat "$_p/uevent" 2>/dev/null; }
	done > "$1/power_supply.txt"
	cat $DBG/wakeup_sources > "$1/wakeup_sources.txt" 2>/dev/null
	grep -H . /sys/firmware/acpi/interrupts/* 2>/dev/null | sed 's|^/sys/firmware/acpi/interrupts/||' | awk '$2 != 0 || /sci|ff_|gpe_all/' > "$1/acpi_interrupts.txt"
	cat /proc/interrupts > "$1/proc_interrupts.txt"
	{
		_h=$(fan_hwmon) && {
			echo "hwmon=$_h"
			echo "fan1_input=$(rd "$_h/fan1_input")"
			echo "pwm1_enable=$(rd "$_h/pwm1_enable")"
			echo "pwm1=$(cat "$_h/pwm1" 2>&1)"
		} || echo "gpd_fan=not-loaded"
		for _f in /sys/class/hwmon/hwmon*/fan*_input; do [ -e "$_f" ] && echo "$_f=$(rd "$_f")"; done
	} > "$1/fan.txt"
	cat /proc/modules > "$1/modules.txt"
	{
		for _z in /sys/class/thermal/thermal_zone*; do [ -e "$_z/temp" ] && echo "${_z##*/} $(rd "$_z/type") $(rd "$_z/temp")"; done
		for _f in /sys/class/hwmon/hwmon*/temp*_input; do [ -e "$_f" ] && echo "$(rd "${_f%/*}/name") ${_f##*/} $(rd "$_f")"; done
	} > "$1/thermal.txt"
	for _d in /sys/bus/pci/devices/*; do
		_drv=none; [ -e "$_d/driver" ] && _drv=$(basename "$(readlink "$_d/driver")")
		echo "${_d##*/} class=$(rd "$_d/class") id=$(rd "$_d/vendor"):$(rd "$_d/device") driver=$_drv power_state=$(rd "$_d/power_state") runtime=$(rd "$_d/power/runtime_status") wakeup=$(rd "$_d/power/wakeup") d3cold_allowed=$(rd "$_d/d3cold_allowed")"
	done > "$1/pci_power.txt"
	for _d in /sys/bus/usb/devices/*; do
		[ -e "$_d/idVendor" ] || continue
		echo "${_d##*/} $(rd "$_d/idVendor"):$(rd "$_d/idProduct") speed=$(rd "$_d/speed") runtime=$(rd "$_d/power/runtime_status") wakeup=$(rd "$_d/power/wakeup") product=$(rd "$_d/product")"
	done > "$1/usb_devices.txt"
	{ echo "lid=$(lid_state)"; echo "ac_online=$(ac_online)"; echo "max_temp_mc=$(max_temp_mc)"; } > "$1/state.txt"
}

# Print "name delta" for every counter that grew between two snapshots of
# /sys/firmware/acpi/interrupts.
gpe_delta() {
	awk 'NR==FNR { sub(":", "", $1); a[$1] = $2; next }
	     { sub(":", "", $1); d = $2 - a[$1]; if (d > 0) printf "%s:%d ", $1, d }' "$1" "$2"
}

# Wakeup sources whose event_count (3rd column) grew.
wakeup_delta() {
	awk 'NR==FNR { a[$1] = $3; next } FNR > 1 { d = $3 - a[$1]; if (d > 0) printf "%s:%d ", $1, d }' "$1" "$2"
}

# /proc/interrupts rows whose per-CPU sum grew, with the delta.
interrupts_diff() {
	awk 'function total(   i, t) { t = 0; for (i = 2; i <= NF; i++) if ($i ~ /^[0-9]+$/) t += $i; else break; return t }
	     function label(   i, s) { s = ""; for (i = 2; i <= NF; i++) if ($i !~ /^[0-9]+$/) { for (; i <= NF; i++) s = s " " $i; break } return s }
	     FNR == 1 { next }
	     NR == FNR { a[$1] = total(); next }
	     { d = total() - a[$1]; if (d > 0) printf "%-8s +%-8d%s\n", $1, d, label() }' "$1" "$2"
}

# Arm the wake timer and suspend. Sets SUSPEND_RC, SUSPEND_ERR, SLEPT_S.
do_suspend() { # seconds until the RTC alarm (0 = no alarm)
	local _rtc _t0 _t1
	_rtc=$(rtc_dir) || _rtc=""
	if [ -n "$_rtc" ]; then
		echo 0 > "$_rtc/wakealarm" 2>/dev/null
		[ "$1" -gt 0 ] && echo "+$1" > "$_rtc/wakealarm" 2>/dev/null
	fi
	sync
	_t0=$(boottime)
	SUSPEND_ERR=$( { echo mem > /sys/power/state; } 2>&1 )
	SUSPEND_RC=$?
	_t1=$(boottime)
	[ -n "$_rtc" ] && echo 0 > "$_rtc/wakealarm" 2>/dev/null
	SLEPT_S=$(calc '%.1f' "$_t1 - $_t0")
}

# run_cycle <cycle dir> <config name> <n> <trigger> <duration> <fan mode>
# Writes cycle.env and prints a one-line verdict. Returns 0 always; the verdict
# is data, not an error.
run_cycle() {
	_cd=$1; _cfg=$2; _n=$3; _trig=$4; _dur=$5; _fanmode=$6
	mkdir -p "$_cd"
	_id="$_cfg/$_n"
	printf 'm25: CYCLE-BEGIN %s\n' "$_id" > /dev/kmsg

	_alarm=$_dur
	_trig_note=""
	case $_trig in
	lid)
		_alarm=$((_dur + 240))
		prompt_box "MANUAL STEP: lid close" \
			"1. Close the lid NOW (within 60 s)." \
			"2. Leave it closed for about $_dur seconds." \
			"3. Open the lid. If the screen stays dark for 10 s, press a key," \
			"   then the power button briefly." \
			"(A safety alarm wakes the machine after $_alarm s regardless.)"
		_w=0
		while [ "$(lid_state)" != closed ] && [ "$_w" -lt 300 ]; do sleep 0.2; _w=$((_w + 1)); done
		[ "$(lid_state)" = closed ] || _trig_note="lid-not-closed-within-60s"
		;;
	power)
		_alarm=$((_dur + 240))
		_pb=$(input_event_by_name "Power Button") || _pb=""
		prompt_box "MANUAL STEP: power button" \
			"1. Press the power button briefly NOW (within 60 s). Do not hold it." \
			"2. Wait about $_dur seconds while the machine sleeps." \
			"3. Press the power button briefly again to wake it." \
			"(A safety alarm wakes the machine after $_alarm s regardless.)"
		if [ -z "$_pb" ]; then _trig_note="no-power-button-input-device"
		elif ! wait_input_event "$_pb" 60; then _trig_note="power-button-not-pressed-within-60s"; fi
		;;
	esac

	# Unless manual fan mode is the thing under test, the EC owns the fan
	# across suspend.
	[ "$_fanmode" = manual ] || fan_set_ec

	snapshot "$_cd/before"
	_e0=$(battery_energy_uwh)
	_ac0=$(ac_online)
	say "    cycle $_n: suspending ($_trig, ${_dur}s) - the screen may go dark"
	do_suspend "$_alarm"
	# first thing after resume: battery, before anything else burns energy
	_e1=$(battery_energy_uwh)
	_ac1=$(ac_online)
	_wirq=$(cat /sys/power/pm_wakeup_irq 2>/dev/null)
	_fan_after_pwm_enable=""; _h=$(fan_hwmon) && _fan_after_pwm_enable=$(rd "$_h/pwm1_enable")
	printf 'm25: CYCLE-RESUMED %s rc=%s slept=%s\n' "$_id" "$SUSPEND_RC" "$SLEPT_S" > /dev/kmsg
	sleep "${SETTLE:-5}"
	snapshot "$_cd/after"
	[ "$_fanmode" = manual ] && fan_set_ec

	dmesg | awk -v m="m25: CYCLE-BEGIN $_id" 'index($0, m) { buf = ""; on = 1 } on { buf = buf $0 "\n" } END { printf "%s", buf }' > "$_cd/dmesg.txt"
	grep -E -i "failed to (suspend|resume|freeze)|returns? -[0-9]+|error -[0-9]+|didn't reach deepest|can't set config|IO_PAGE_FAULT|\*ERROR\*|ACPI BIOS Error|ACPI Error|PM: Some devices failed|Wakeup|wakeup from IRQ|is active: |timed out|Call Trace|BUG:|WARNING:" "$_cd/dmesg.txt" > "$_cd/dmesg_flags.txt"

	interrupts_diff "$_cd/before/proc_interrupts.txt" "$_cd/after/proc_interrupts.txt" > "$_cd/interrupts_diff.txt"
	_gpe=$(gpe_delta "$_cd/before/acpi_interrupts.txt" "$_cd/after/acpi_interrupts.txt")
	_wsrc=""
	[ -s "$_cd/before/wakeup_sources.txt" ] && _wsrc=$(wakeup_delta "$_cd/before/wakeup_sources.txt" "$_cd/after/wakeup_sources.txt")

	# ---- hardware sleep ------------------------------------------------------
	_hw=$(sed -n 's/^last_hw_sleep://p' "$_cd/after/suspend_stats.txt")
	_fail0=$(sed -n 's/^fail://p' "$_cd/before/suspend_stats.txt")
	_fail1=$(sed -n 's/^fail://p' "$_cd/after/suspend_stats.txt")
	_res=""
	if [ "$SUSPEND_RC" != 0 ] || [ "${_fail1:-0}" != "${_fail0:-0}" ]; then
		_verdict=ERROR
	elif [ -z "$_hw" ]; then
		_verdict=NOSTAT
	else
		_res=$(calc '%.1f' "($SLEPT_S > 0) ? $_hw / 1e6 / $SLEPT_S * 100 : 0")
		_verdict=$(awk -v r="$_res" -v h="$_hw" -v t="${S0I3_MIN_PCT:-90}" 'BEGIN { print (h <= 0) ? "FAIL" : (r >= t) ? "PASS" : "PARTIAL" }')
	fi

	# ---- drain -----------------------------------------------------------------
	_drain=""; _drain_note=""
	if [ -z "$_e0" ] || [ -z "$_e1" ]; then _drain_note="no-battery-reading"
	elif [ "$_ac0" = 1 ] || [ "$_ac1" = 1 ]; then _drain_note="on-ac"
	elif [ "$SUSPEND_RC" != 0 ]; then _drain_note="suspend-failed"
	else
		_drain=$(calc '%.0f' "($SLEPT_S > 0) ? ($_e0 - $_e1) / 1000 / ($SLEPT_S / 3600) : 0")
		[ "$_e0" = "$_e1" ] && _drain_note="no-change-in-gauge(interval-too-short)"
	fi

	# ---- wake reason -------------------------------------------------------------
	_wname=""
	[ -n "$_wirq" ] && _wname=$(rd "/sys/kernel/irq/$_wirq/actions")
	_early=0
	[ "$_trig" = rtc ] && [ "$SUSPEND_RC" = 0 ] && _early=$(awk -v s="$SLEPT_S" -v d="$_dur" 'BEGIN { print (s < d * 0.9) ? 1 : 0 }')
	_wclass=other
	case " $_gpe $_wsrc $_wname " in
	*ff_rt_clk*|*" rtc"*|*alarmtimer*) _wclass=rtc ;;
	esac
	case " $_gpe $_wsrc " in *ff_pwr_btn*|*PNP0C0C*|*LNXPWRBN*) _wclass=power-button ;; esac
	case " $_wsrc " in *PNP0C0D*) _wclass=lid ;; esac
	[ "$_wclass" = other ] && [ "$_trig" = rtc ] && [ "$_early" = 0 ] && _wclass="rtc(assumed:full-duration)"
	if [ "$_trig" != rtc ] && [ "$SUSPEND_RC" = 0 ] && awk -v s="$SLEPT_S" -v a="$_alarm" 'BEGIN { exit !(s >= a - 3) }'; then
		_wclass="safety-alarm(manual-wake-did-not-work-or-was-not-tried)"
	fi
	_wake="$_wclass irq=${_wirq:-none}(${_wname:-?})"
	[ -n "$_gpe" ] && _wake="$_wake gpe=[${_gpe% }]"
	[ -n "$_wsrc" ] && _wake="$_wake src=[${_wsrc% }]"

	# ---- blocker ---------------------------------------------------------------
	_blk=""
	if [ "$_verdict" = ERROR ]; then
		_blk="suspend aborted: ${SUSPEND_ERR##*: } dev=$(sed -n 's/^last_failed_dev://p' "$_cd/after/suspend_stats.txt" | tr '\n' ',') errno=$(sed -n 's/^last_failed_errno://p' "$_cd/after/suspend_stats.txt" | tr '\n' ',') step=$(sed -n 's/^last_failed_step://p' "$_cd/after/suspend_stats.txt" | tr '\n' ',')"
	elif [ "$_verdict" = FAIL ] || [ "$_verdict" = PARTIAL ]; then
		_idle=$(sed -n 's/.*SMU idlemask s0i3: //p' "$_cd/dmesg.txt" | tail -n 1)
		_nodrv=$(awk '/driver=none/ && $0 !~ /class=0x06/ { printf "%s ", $1 }' "$_cd/before/pci_power.txt")
		_blk="no/low hardware sleep"
		[ "$_early" = 1 ] && _blk="$_blk; woke early ($_wclass)"
		[ -n "$_idle" ] && _blk="$_blk; idlemask=$_idle"
		[ -n "$_nodrv" ] && _blk="$_blk; PCI devices without driver (stay in D0): ${_nodrv% }"
		grep -q "can't set config" "$_cd/dmesg.txt" && _blk="$_blk; USB 'can't set config' errors in this cycle"
	fi
	[ "$_early" = 1 ] && [ "$_verdict" = PASS ] && _blk="woke early ($_wclass)"

	_f="$_cd/cycle.env"
	: > "$_f"
	kv_put "$_f" schema 1
	kv_put "$_f" config "$_cfg"
	kv_put "$_f" cycle "$_n"
	kv_put "$_f" trigger "$_trig"
	kv_put "$_f" trigger_note "$_trig_note"
	kv_put "$_f" requested_s "$_dur"
	kv_put "$_f" start_epoch "$(cat "$_cd/before/epoch")"
	kv_put "$_f" slept_s "$SLEPT_S"
	kv_put "$_f" suspend_rc "$SUSPEND_RC"
	kv_put "$_f" suspend_err "$SUSPEND_ERR"
	kv_put "$_f" hw_sleep_us "$_hw"
	kv_put "$_f" residency_pct "$_res"
	kv_put "$_f" s0i3 "$_verdict"
	kv_put "$_f" ac_before "$_ac0"
	kv_put "$_f" ac_after "$_ac1"
	kv_put "$_f" energy_before_uwh "$_e0"
	kv_put "$_f" energy_after_uwh "$_e1"
	kv_put "$_f" drain_mw "$_drain"
	kv_put "$_f" drain_note "$_drain_note"
	kv_put "$_f" early_wake "$_early"
	kv_put "$_f" wake_class "$_wclass"
	kv_put "$_f" wake_irq "$_wirq"
	kv_put "$_f" wake_irq_name "$_wname"
	kv_put "$_f" wake_gpe "${_gpe% }"
	kv_put "$_f" wake_sources "${_wsrc% }"
	kv_put "$_f" wake "$_wake"
	kv_put "$_f" blocker "$_blk"
	kv_put "$_f" fan_rpm_before "$(sed -n 's/^fan1_input=//p' "$_cd/before/fan.txt")"
	kv_put "$_f" fan_rpm_after "$(sed -n 's/^fan1_input=//p' "$_cd/after/fan.txt")"
	kv_put "$_f" pwm_enable_before "$(sed -n 's/^pwm1_enable=//p' "$_cd/before/fan.txt")"
	kv_put "$_f" pwm_enable_at_resume "$_fan_after_pwm_enable"
	kv_put "$_f" max_temp_mc_after "$(sed -n 's/^max_temp_mc=//p' "$_cd/after/state.txt")"
	kv_put "$_f" dmesg_flag_lines "$(wc -l < "$_cd/dmesg_flags.txt")"

	CYCLE_VERDICT=$_verdict
	CYCLE_LINE="$_verdict  slept ${SLEPT_S}s  hw-sleep ${_res:-?}%  drain ${_drain:-n/a}${_drain:+ mW}  wake: $_wclass${_blk:+  [$_blk]}"
}
