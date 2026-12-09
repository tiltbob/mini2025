# shellcheck shell=sh
# Shell reimplementation of the amd-s2idle prerequisite checks
# (amd-debug-tools). See docs/amd-s2idle-parity.md for the mapping and for
# the checks that are not reimplemented.
# Output: one line per check, "PASS|FAIL|WARN|INFO|SKIP name: detail".

pci_driver() { [ -e "$1/driver" ] && basename "$(readlink "$1/driver")" || echo none; }
u32_at() { hexdump -s "$2" -n 4 -e '1/4 "%u"' "$1" 2>/dev/null; }

prereq_run() {
	_fam=$(awk -F': ' '/^cpu family/ { print $2; exit }' /proc/cpuinfo)
	_mod=$(awk -F': ' '/^model\t/ { print $2; exit }' /proc/cpuinfo)
	echo "INFO cpu: $(awk -F': ' '/^model name/ { print $2; exit }' /proc/cpuinfo) family=$_fam model=$_mod vendor=$(awk -F': ' '/^vendor_id/ { print $2; exit }' /proc/cpuinfo)"

	# 1 ASPM
	if grep -qw 'pcie_aspm=off' /proc/cmdline; then echo "FAIL aspm: disabled on kernel command line"
	else
		_p=$(tr ' ' '\n' < /sys/module/pcie_aspm/parameters/policy 2>/dev/null | grep '^\[')
		case $_p in '[default]') echo "PASS aspm: policy default" ;; '') echo "WARN aspm: policy not readable" ;; *) echo "FAIL aspm: policy set to $_p" ;; esac
	fi

	# 2 I2C HID devices (IDEA5002 is the only known-bad one upstream)
	for _d in /sys/bus/i2c/devices/*; do
		[ -e "$_d/firmware_node/hid" ] || continue
		_hid=$(rd "$_d/firmware_node/hid")
		case $_hid in *IDEA5002*) echo "FAIL i2c_hid: $_hid may cause spurious wakeups" ;; *) echo "INFO i2c_dev: ${_d##*/} hid=$_hid path=$(rd "$_d/firmware_node/path") driver=$(pci_driver "$_d")" ;; esac
	done

	# 3 pinctrl-amd
	_gp=0; for _d in /sys/bus/platform/drivers/amd_gpio/*; do [ -L "$_d" ] && _gp=1; done
	if [ "$_gp" = 1 ]; then
		_w=$(sed -n 's/^WAKE_INT_MASTER_REG: *//p' $DBG/gpio 2>/dev/null | head -n 1)
		echo "PASS pinctrl_amd: bound, WAKE_INT_MASTER_REG=${_w:-unreadable}"
	else echo "FAIL pinctrl_amd: GPIO driver not bound"; fi

	# 6 amd_pmc
	_pmc=""
	for _d in /sys/bus/platform/drivers/amd_pmc/*; do [ -L "$_d" ] && _pmc=$_d; done
	if [ -n "$_pmc" ]; then
		_v=$(cat "$_pmc/smu_fw_version" 2>&1); _pr=$(cat "$_pmc/smu_program" 2>&1)
		case $_v in *[Tt]imed*|*rror*) echo "FAIL amd_pmc: bound (${_pmc##*/}) but cannot talk to SMU: $_v" ;; *) echo "PASS amd_pmc: bound (${_pmc##*/}) program=$_pr firmware=$_v" ;; esac
	else echo "FAIL amd_pmc: did not bind to any ACPI device"; fi

	# 7/8 SMU-version specific warnings apply to family 17h/19h only
	echo "SKIP smu_version_quirks: only defined for family 0x17/0x19 parts (this is family $_fam)"

	# 9 PCIe hotplug (built in here, so /sys/module/pciehp may not exist)
	if [ -d /sys/module/pciehp ] || [ -d /sys/bus/pci_express/drivers/pciehp ]; then echo "PASS pciehp: available"; else echo "FAIL pciehp: PCIe hotplug driver missing"; fi

	# 10/11 USB3, USB4 controllers bound
	for _d in /sys/bus/pci/devices/*; do
		case $(rd "$_d/class") in
		0x0c0330) [ "$(pci_driver "$_d")" = xhci_hcd ] && echo "PASS usb3: ${_d##*/} bound to xhci_hcd" || echo "FAIL usb3: ${_d##*/} not using xhci_hcd (driver: $(pci_driver "$_d"))" ;;
		0x0c0340) [ "$(pci_driver "$_d")" = thunderbolt ] && echo "PASS usb4: ${_d##*/} bound to thunderbolt" || echo "FAIL usb4: ${_d##*/} thunderbolt driver missing (driver: $(pci_driver "$_d"))" ;;
		0x0280*) [ "$(pci_driver "$_d")" != none ] && echo "PASS wlan: ${_d##*/} $(rd "$_d/vendor"):$(rd "$_d/device") bound to $(pci_driver "$_d")" || echo "WARN wlan: ${_d##*/} $(rd "$_d/vendor"):$(rd "$_d/device") has no driver" ;;
		0x0108*) echo "INFO nvme: ${_d##*/} driver=$(pci_driver "$_d") power_state=$(rd "$_d/power_state") (kernels >= 6.10 force simple suspend on Zen with low-power S0)" ;;
		esac
	done

	# 12 sleep mode
	if [ ! -e /sys/power/mem_sleep ]; then echo "FAIL sleep_mode: kernel has no mem_sleep"
	elif grep -q 'mem_sleep_default=deep' /proc/cmdline; then echo "FAIL sleep_mode: command line selects deep"
	elif grep -q '\[s2idle\]' /sys/power/mem_sleep; then echo "PASS sleep_mode: s2idle ($(cat /sys/power/mem_sleep))"
	else echo "FAIL sleep_mode: s2idle not selected ($(cat /sys/power/mem_sleep))"; fi

	# 15/16 amdgpu
	_gpu=0
	for _d in /sys/bus/pci/devices/*; do
		case $(rd "$_d/class") in 0x0300*|0x0380*) ;; *) continue ;; esac
		[ "$(rd "$_d/vendor")" = 0x1002 ] || continue
		_gpu=1
		if [ "$(pci_driver "$_d")" = amdgpu ]; then
			echo "PASS amdgpu: ${_d##*/} $(rd "$_d/device") bound"
			# 21 DMCUB (only DMU 3.5.0 without a USB4 controller)
			_dm="$_d/ip_discovery/die/0/DMU/0"
			if [ -e "$_dm/major" ]; then
				_dmv="$(rd "$_dm/major").$(rd "$_dm/minor").$(rd "$_dm/revision")"
				_fw=$(rd "$_d/fw_version/dmcub_fw_version")
				echo "INFO dmcub: DMU $_dmv firmware ${_fw:-unknown}"
				if [ "$_dmv" = 3.5.0 ] && ! grep -q '^0x0c0340' /sys/bus/pci/devices/*/class 2>/dev/null && [ -n "$_fw" ]; then
					[ $((_fw)) -ge $((0x09001B00)) ] && echo "PASS dmcub: firmware new enough" || echo "FAIL dmcub: firmware $_fw older than 0x09001B00"
				fi
			fi
		else echo "FAIL amdgpu: ${_d##*/} not bound to amdgpu (driver: $(pci_driver "$_d"))"; fi
	done
	[ "$_gpu" = 1 ] || echo "FAIL amdgpu: integrated AMD GPU not found"
	if [ -e /sys/module/amdgpu/parameters/ppfeaturemask ]; then
		_m=$(cat /sys/module/amdgpu/parameters/ppfeaturemask)
		[ "$_m" = 0xfff7bfff ] && echo "PASS amdgpu_ppfeaturemask: default" || echo "FAIL amdgpu_ppfeaturemask: overridden to $_m"
	fi
	if dmesg | grep 'Direct firmware load for amdgpu.*failed' | grep -v 'amdgpu/isp' | grep -q .; then echo "FAIL amdgpu_firmware: firmware missing: $(dmesg | grep 'Direct firmware load for amdgpu.*failed' | grep -v amdgpu/isp | head -n 1)"; fi

	# 17 CPU model support
	case "$_fam/$_mod" in
	23/4[89]|23/5[0-9]|23/6[0-2]|25/8|25/24) echo "FAIL cpu: model does not support hardware sleep over s2idle" ;;
	*) echo "PASS cpu: model not on the unsupported list" ;;
	esac
	_pres=$(rd /sys/devices/system/cpu/present); _kmax=$(rd /sys/devices/system/cpu/kernel_max)
	echo "SKIP cpu_core_limit: CPUID 0x80000026 topology read not reimplemented; present=$_pres kernel_max=$_kmax online=$(rd /sys/devices/system/cpu/online)"

	# 18 SMT
	case $(rd /sys/devices/system/cpu/smt/control) in
	notsupported) echo "PASS smt: not supported on this CPU" ;;
	*) [ "$(rd /sys/devices/system/cpu/smt/active)" = 0 ] && echo "FAIL smt: SMT is not enabled" || echo "PASS smt: enabled" ;;
	esac

	# 19 IOMMU (family 1Ah models 0x20-0x2E, 0x60-0x6E, 0x70-0x7E)
	_io=0
	if [ "$_fam" = 26 ]; then
		if [ "$_mod" -ge 32 ] && [ "$_mod" -le 46 ]; then _io=1; fi
		if [ "$_mod" -ge 96 ] && [ "$_mod" -le 126 ]; then _io=1; fi
	fi
	if [ "$_io" = 1 ]; then
		if ! ls /sys/class/iommu/* >/dev/null 2>&1; then echo "PASS iommu: disabled"
		elif ! grep -qs MSFT0201 /sys/bus/acpi/devices/*/hid; then echo "FAIL iommu: misconfigured, MSFT0201 ACPI device missing"
		else
			_fl=$(u32_at /sys/firmware/acpi/tables/IVRS 36)
			if [ -z "$_fl" ]; then echo "WARN iommu: IVRS table not readable"
			elif [ $((_fl & 2)) -ne 0 ]; then echo "PASS iommu: pre-boot DMA protection enabled"
			else echo "WARN iommu: pre-boot DMA protection flag clear; the IVHD/IVMD mapping check for MSFT0201 is not reimplemented, inspect sysinfo/acpi-tables/IVRS"; fi
		fi
	else echo "SKIP iommu: check only applies to family 1Ah models 20h-2Eh/60h-7Eh"; fi

	# 23 FADT low-power S0
	if dmesg | grep -q 'Low-power S0 idle used by default for system suspend'; then echo "PASS fadt: kernel reports low-power S0 idle by default"
	else
		_fl=$(u32_at /sys/firmware/acpi/tables/FACP 112)
		if [ -z "$_fl" ]; then echo "WARN fadt: FACP not readable"
		elif [ $((_fl & 0x200000)) -ne 0 ]; then echo "PASS fadt: low-power S0 idle flag set"
		else echo "FAIL fadt: ACPI FADT does not advertise low-power S0 idle"; fi
	fi

	# 24 kernel log still complete
	dmesg | head -n 1 | grep -q 'Linux version' && echo "PASS kernel_log: ring buffer not wrapped" || echo "WARN kernel_log: ring buffer has wrapped, boot-time messages are lost"

	# 25 LPS0
	_l=""
	for _f in /sys/module/acpi/parameters/sleep_no_lps0 /sys/module/acpi_x86/parameters/sleep_no_lps0; do [ -e "$_f" ] && { _l=$(cat "$_f"); break; }; done
	case $_l in Y) echo "FAIL lps0: _DSM disabled (sleep_no_lps0)" ;; '') echo "FAIL lps0: sleep_no_lps0 parameter not found" ;; *) echo "PASS lps0: _DSM enabled" ;; esac
	dmesg | grep -E 'ACPI: \\_SB.*LPS0|LPS0|low-power S0|PEP' | head -n 5 | sed 's/^/INFO lps0_log: /'

	# 28 taint
	_t=$(rd /proc/sys/kernel/tainted)
	[ $((${_t:-0} & ~512)) -eq 0 ] && echo "PASS taint: kernel not tainted" || echo "WARN taint: kernel tainted ($_t)"

	# extras the upstream tool only captures
	echo "INFO acpi_ec_no_wakeup: $(rd /sys/module/acpi/parameters/ec_no_wakeup)"
	echo "INFO pm_debug_messages: $(rd /sys/power/pm_debug_messages)"
	for _f in /sys/module/gpiolib_acpi/parameters/ignore_wake /sys/module/gpiolib_acpi/parameters/ignore_interrupt; do [ -e "$_f" ] && echo "INFO ${_f##*/}: $(cat "$_f")"; done
	echo "SKIP not_applicable: amd_hsmp (<6.10 only), amdxdna, ROG Ally, ISP4 camera, NVIDIA, SATA/AHCI DevSlp, WCN6855 firmware, fwupd device firmware, r8169 wake-on-LAN, logind"
}
