# Kernel source notes relevant to this device

What the kernel source says about the code paths this harness exercises,
read for this project from **Linux 7.3.8** (the `stable` variant). Each item
is marked `OBS` (observation: what the code literally does, with file, line
and a quote) or `INF` (inference: reasoning about the consequence on a GPD
Win Mini 2025, not confirmed on hardware).

Checked across all four kernel variants (6.18.67, 7.2.5, 7.3.8, 7.4-rc6):
`gpd-fan` lists `G1617-02` and has no PM callbacks in any of them, and none
has a panel-orientation quirk for `G1617-02`. Everything else was read in
7.3.8 only; line numbers are for that version.

The findings that shaped the harness are summarised in the README section
"What the kernel source says".

---

## 1. drivers/platform/x86/amd/pmc/

### Binding
- OBS `pmc.c:966-977` ACPI match table: `{"AMDI0005"} {"AMDI0006"} {"AMDI0007"} {"AMDI0008"} {"AMDI0009"} {"AMDI000A"} {"AMDI000B"} {"AMDI000C"} {"AMD0004"} {"AMD0005"}`. Platform driver name `"amd_pmc"` (`pmc.c:983`).
- OBS `pmc.c:190-203` root-complex PCI IDs (device 00:00.0, fetched with `pci_get_domain_bus_and_slot(0, 0, PCI_DEVFN(0, 0))`, `pmc.c:879`):
  `CPU_ID_PCO 0x15D0, CZN 0x1630, VG 0x1645, YC 0x14B5, CB 0x14D8, PS 0x14E8, SP 0x14A4, SHP 0x153A, 1AH_M20H_ROOT 0x1507, 1AH_M60H_ROOT 0x1122, 1AH_M80H_ROOT 0x115b` (values at `pmc.h:175-196`).
- OBS `pmc.c:241-249`: `/* Special case: 1Ah M20H/M60H needs x86_model detection */ ... if (boot_cpu_data.x86_model == 0x70) dev->cpu_info = &amd_1ah_m70_cpu_info; else dev->cpu_info = &amd_1ah_cpu_info;`
- OBS `pmc.c:161-169` `amd_1ah_cpu_info`: `.smu_msg = AMD_PMC_REGISTER_MSG_1AH_20H`, `.num_ips = ARRAY_SIZE(soc15_ip_blk)`, `.scratch_reg = AMD_PMC_SCRATCH_REG_1AH`, `.os_hint = MSG_OS_HINT_RN`.
- OBS `pmc.c:250-256`: SP/SHP -> `"S0i3 is not supported on this hardware\n"`, -ENODEV; unknown root ID -> `dev_err "Unknown CPU ID: 0x%x\n"`, -ENODEV.
- INF Strix Point (family 1Ah, model 2xh) is covered through the `1AH_M20H_ROOT` (0x1507) entry and gets `amd_1ah_cpu_info` (idlemask scratch register available, IP names from `soc15_ip_blk`). The 8840U (Hawk Point, family 19h) would be covered via `CPU_ID_PS` 0x14E8 -> `amd_ps_cpu_info`. The source does not say which AMDI00xx _HID a given SoC uses; verify with `cat /sys/bus/platform/drivers/amd_pmc/*/modalias` or `ls /sys/bus/acpi/devices | grep AMDI` and `lspci -n -s 00:00.0`.

### debugfs (directory `/sys/kernel/debug/amd_pmc/`)
- OBS `pmc.c:515-521`: `debugfs_create_dir("amd_pmc", NULL)`; files `"smu_fw_info"`, `"s0ix_stats"`, `"amd_pmc_idlemask"`, all mode 0644.
- OBS `smu_fw_info` (`pmc.c:406-433`), format strings:
  - `"\n=== SMU Statistics ===\n"`
  - `"Table Version: %d\n"`, `"Hint Count: %d\n"`
  - `"Last S0i3 Status: %s\n"` with `"Success"` or `"Unknown/Fail"`
  - `"Time (in us) to S0i3: %lld\n"`, `"Time (in us) in S0i3: %lld\n"`, `"Time (in us) to resume from S0i3: %lld\n"`
  - `"\n=== Active time (in us) ===\n"` then per active IP block `"%-8s : %lld\n"` (name, `timecondition_notmet_lastcapture[idx]`), only for bits set in `dev->active_ips`.
  - Returns -EINVAL if `get_metrics_table()` fails.
  - IP names for 1Ah M20h come from `soc15_ip_blk` (`pmc.c:87-110`): DISPLAY CPU GFX VDD ACP VCN ISP NBIO DF USB3_0 USB3_1 LAPIC USB3_2 USB3_3 USB3_4 USB4_0 USB4_1 MPM JPEG IPU UMSCH VPE.
- OBS `s0ix_stats` (`pmc.c:436-468`): reads FCH registers; `"=== S0ix statistics ===\n"`, `"S0ix Entry Time: %lld\n"`, `"S0ix Exit Time: %lld\n"`, `"Residency Time: %lld\n"`. Comment `/* It's in 48MHz. We need to convert it */`, `residency = exit_time - entry_time; do_div(residency, 48);` (so Residency is microseconds; entry/exit are raw 48 MHz ticks).
- OBS `amd_pmc_idlemask` (`pmc.c:471-506`): `"SMU idlemask : 0x%x\n"`; returns -EINVAL `if (!pdev->cpu_info->scratch_reg)`. Same value is logged at each s2idle check as `pm_pr_dbg("SMU idlemask s0i3: 0x%x\n", val)` (`pmc.c:494`).
- OBS STB files: `"stb_read"` (`mp1_stb.c:303`, `:352`) only if `enable_stb`; `"stb_read_previous_boot"` (`mp2_stb.c:201`, needs CONFIG_AMD_MP2_STB).
- OBS sysfs (not debugfs) on the platform device: `smu_fw_version` (`"%u.%u.%u\n"`, `pmc.c:360`) and `smu_program` (`"%u\n"`, `pmc.c:374`).
- INF `smu_fw_info` "Active time" rows are the most direct evidence of which IP block blocked S0i3 in the last cycle; `s0ix_stats` is cumulative-free (last entry/exit only).

### last_hw_sleep
- OBS `pmc.c:313-324`:
  ```
  if (!table.s0i3_last_entry_status)
      dev_warn(pdev->dev, "Last suspend didn't reach deepest state\n");
  pm_report_hw_sleep_time(table.s0i3_last_entry_status ?
              table.timein_s0i3_lastcapture : 0);
  ```
  Called from `amd_pmc_s2idle_restore()` (`pmc.c:833-834`, comment `/* Notify on failed entry */`).
- OBS `kernel/power/main.c:442-446`: `suspend_stats.last_hw_sleep = t; suspend_stats.total_hw_sleep += t;`
- OBS `pmc.c:942`: `pm_report_max_hw_sleep(U64_MAX);` at probe.
- OBS `kernel/power/main.c:561-573`: the three hw_sleep files are visible only `if (acpi_gbl_FADT.flags & ACPI_FADT_LOW_POWER_S0)`.
- INF Exact warning to grep: `amd_pmc AMDI000x:00: Last suspend didn't reach deepest state`. `last_hw_sleep` is microseconds of S0i3 in the last cycle and is forced to 0 when the SMU says the last entry failed. If amd_pmc is not bound, `last_hw_sleep` stays at its old value (nothing else writes it on AMD).

### Module parameters (prefix `amd_pmc.`)
- OBS `pmc.c:206` `module_param(disable_workarounds, bool, 0644)` — `"Disable workarounds for platform bugs"`.
- OBS `pmc.c:210-212` `module_param(delay_suspend, int, 0644)` default -1 — `"Delays s2idle by 2.5 seconds to work around buggy ECs ... 0: don't delay, 1: do delay, -1 (default): let amd_pmc decide."`
- OBS `mp1_stb.c:45` `module_param(enable_stb, bool, 0644)` — `"Enable the STB debug mechanism"`.
- OBS `mp1_stb.c:49` `module_param(dump_custom_stb, bool, 0644)` — `"Enable to dump full STB buffer"`.
- OBS `disable_workarounds` at probe skips `amd_pmc_quirks_init()` entirely (`pmc.c:924-925`).

### Suspend/resume flow
- OBS `pmc.c:839-843`: LPS0 ops `.prepare = amd_pmc_s2idle_prepare, .check = amd_pmc_s2idle_check, .restore = amd_pmc_s2idle_restore`, registered with `acpi_register_lps0_dev()` (`pmc.c:921`); failure -> `"failed to register LPS0 sleep handler, expect increased power consumption\n"`.
- OBS prepare (`pmc.c:757-787`): sets `is_first_check_after_suspend = true`; `amd_pmc_setup_smu_logging()` (SMU_MSG_LOG_RESET + LOG_START); CZN-only RTC workaround; then `amd_pmc_send_cmd(pdev, arg, NULL, pdev->cpu_info->os_hint, false)` with `arg = 1` (failure -> `"suspend failed: %d\n"`); then `amd_stb_write(pdev, AMD_PMC_STB_S2IDLE_PREPARE)`.
- OBS RTC-timer workaround is Cezanne-only: `pmc.c:770` `if (pdev->cpu_id == AMD_CPU_ID_CZN && !disable_workarounds)` -> `amd_pmc_verify_czn_rtc()` (`pmc.c:649-702`), which puts the alarm delta in the upper 16 bits of the OS hint and prints `pm_pr_dbg("wakeup timer programmed for %lld seconds\n", duration)`.
- OBS check (`pmc.c:789-807`):
  ```
  if (!pdev->is_first_check_after_suspend ||
      amd_pmc_want_suspend_delay(pdev))
      msleep(2500);
  /* Dump the IdleMask before we add to the STB */
  amd_pmc_idlemask_read(pdev, pdev->dev, NULL);
  ```
  i.e. every s2idle-loop iteration after the first (an "intermediate wakeup") sleeps 2.5 s before re-entering; the first iteration sleeps only if the DMI `need_suspend_delay` quirk or `delay_suspend=1` applies. Messages: `"Delaying suspend by 2.5s to avoid platform bug\n"` (`pmc.c:739`), `"Delaying suspend by 2.5s because delay_suspend=1. ..."` (`pmc.c:746`).
- OBS restore (`pmc.c:817-837`): OS hint with arg 0 (failure `"resume failed: %d\n"`), `amd_pmc_dump_data()` (SMU_MSG_LOG_DUMP_DATA), STB write, `amd_pmc_validate_deepest()`, `amd_pmc_process_restore_quirks()`.
- OBS `.suspend` dev_pm_op (`pmc.c:845-863`): only the IRQ1/8042 workaround: `if (pdev->disable_8042_wakeup && !disable_workarounds) amd_pmc_wa_irq1(pdev)`, which prints `"Disabling IRQ1 wakeup source to avoid platform firmware bug\n"` and does `disable_irq_wake(1); device_set_wakeup_enable(d, false);` on `serio0`.
- OBS In this tree `amd_stb_write()` is called unconditionally from prepare/check/restore (`pmc.c:784, 801, 829`) and is not gated on `enable_stb` (`mp1_stb.c:65-76`).
- INF On G1617-02 no RTC workaround and no first-iteration delay apply. A wake reason that does not end the s2idle loop (EC GPE handled in-band, see Q3) costs 2.5 s awake per occurrence; count `SMU idlemask s0i3:` lines in dmesg (needs pm_debug_messages) to count s2idle loop iterations in one suspend.
- INF `amd_pmc_idlemask`/`SMU idlemask s0i3` is available on Strix (scratch_reg set in `amd_1ah_cpu_info`).

### DMI quirks (`pmc-quirks.c`)
- OBS `pmc-quirks.c:18-22`: `struct quirk_entry { u32 s2idle_bug_mmio; bool spurious_8042; bool need_suspend_delay; };`
- OBS quirk kinds (`:24-39`): `quirk_s2idle_bug` (`.s2idle_bug_mmio = FCH_PM_BASE + FCH_PM_SCRATCH`), `quirk_spurious_8042`, `quirk_s2idle_spurious_8042`, `quirk_s2idle_need_suspend_delay`.
- OBS `fwbug_list` (`:41-365`) contains Lenovo (ThinkPad/IdeaPad/V14/V15/Yoga/Legion Go 2), "ROG Xbox Ally RC73YA", HP 15s-eq2xxx, Framework 13 (Phoenix), MECHREVO, PCSpecialist, TUXEDO. `grep -n "GPD\|G1617"` on the file returns nothing: no GPD entry.
- OBS s2idle_bug_mmio effect (`pmc-quirks.c:375-393`, `amd_pmc_skip_nvme_smi_handler`, called from `amd_pmc_process_restore_quirks` at `:395-399`): at restore, `val = ioread8(addr); iowrite8(val & ~BIT(0), addr);` to skip an SMI handler on NVMe D3->D0.
- OBS `amd_pmc_quirks_init` (`pmc-quirks.c:406-431`): `if (dev->cpu_id == AMD_CPU_ID_CZN) dev->disable_8042_wakeup = true;` then `dmi_first_match(fwbug_list)`; on match prints `"Using s2idle quirk to avoid %s platform firmware bug\n"` (only if s2idle_bug_mmio) and `dev->disable_8042_wakeup = dev->quirks->spurious_8042;`.
- INF None of the quirks apply to G1617-02: IRQ1 wake stays as firmware/serio set it, no NVMe SMI skip, no forced delay.

### Kconfig
- OBS `drivers/platform/x86/amd/pmc/Kconfig:6-10`:
  ```
  config AMD_PMC
      tristate "AMD SoC PMC driver"
      depends on ACPI && PCI && RTC_CLASS && AMD_NODE
      depends on SUSPEND
      select SERIO
  ```
  `AMD_MP2_STB`: `bool`, `depends on AMD_PMC`, `default AMD_PMC`.
- OBS `arch/x86/Kconfig:3077-3079`: `config AMD_NODE def_bool y depends on CPU_SUP_AMD && PCI`.
- OBS Makefile: `obj-$(CONFIG_AMD_PMC) += amd-pmc.o`, `amd-pmc-y := pmc.o pmc-quirks.o mp1_stb.o` (`Makefile:7-8`).
- INF tristate, so `=y` is allowed; selecting it forces SERIO on (=y if AMD_PMC=y). Module name `amd-pmc` / param prefix `amd_pmc.`.

---

## 2. drivers/hwmon/gpd-fan.c

- OBS DMI table (`gpd-fan.c:121-244`), all `DMI_MATCH(DMI_SYS_VENDOR, "GPD")` plus product name:
  - `"G1617-01"` (comment `// GPD Win Mini with AMD Ryzen 8840U`) -> `gpd_win_mini_drvdata`
  - `"G1617-02"` (comment `// GPD Win Mini with AMD Ryzen HX370`) -> `gpd_win_mini_drvdata` (`:131-139`)
  - `"G1617-02-L"` -> `gpd_win_mini_drvdata`
  - `"G1618-04"` + board version "Default string" -> win4; + "Ver. 1.0"/"Ver.1.0" -> wm2
  - `"G1619-04"`, `"G1619-05"` -> wm2; `"G1622-01"`, `"G1622-01-L"`, `"G1618-05"` -> duo; `"G1628-04"`, `"G1628-04-L"` -> win_mini; `"G1688-08"` -> mpc2.
- OBS win_mini board data (`:61-71`): `.addr_port = 0x4E, .data_port = 0x4F, .manual_control_enable = 0x047A, .rpm_read = 0x0478, .pwm_write = 0x047A, .pwm_max = 244`.
- OBS module param (`:26-27`): `static char *gpd_fan_board = ""; module_param(gpd_fan_board, charp, 0444);` matched against `board_name` values `win_mini`, `win4`, `wm2`, `mpc2` (`gpd_module_drvdata`, `:246-248`; `duo` is not in that array) before DMI is consulted (`:692-705`). No DMI/param match -> `-ENODEV` from module init.
- OBS sysfs attributes (`:583-587`): `HWMON_CHANNEL_INFO(fan, HWMON_F_INPUT)`, `HWMON_CHANNEL_INFO(pwm, HWMON_PWM_INPUT | HWMON_PWM_ENABLE)` -> `fan1_input` (0444), `pwm1` (0644), `pwm1_enable` (0644) (`:494-510`). hwmon name is `DRIVER_NAME "gpdfan"` (`:23`, `:669`).
- OBS pwm1_enable semantics (`:37-41`): `DISABLE = 0, MANUAL = 1, AUTOMATIC = 2`. Write accepts `in_range(val, 0, 3)` else -EINVAL (`:557`). For win_mini (`:421-434`):
  - 0: `gpd_generic_write_pwm(data, 255);` (full speed)
  - 1: `gpd_generic_write_pwm(data, data->pwm_value);` and `gpd_set_pwm_enable` first forces `data->pwm_value = 255` (`:474-477`, comment "Set pwm_value to max firstly when switching to manual mode, in consideration of device safety.")
  - 2: `gpd_ecram_write(data->drvdata, data->drvdata->pwm_write, 0);` (EC register 0x047A = 0 means automatic)
- OBS pwm1 write (`:401-404`): `if (data->pwm_enable != MANUAL) return -EPERM;` value scaled `DIV_ROUND_CLOSEST(val * (drvdata->pwm_max - 1), 255) + 1` (`:378`). pwm1 read on win_mini (`:360-367`): DISABLE -> 255, MANUAL -> cached `data->pwm_value`, AUTOMATIC -> `-EOPNOTSUPP`.
- OBS fan1_input (`:293-302`): two EC bytes at 0x0478/0x0479, `(u16)high << 8 | low`.
- OBS probe (`:627-677`): `devm_request_region(dev, res->start, resource_size(res), DRIVER_NAME)` on I/O 0x4E-0x4F (failure -> `"Failed to request region\n"`, -EBUSY); sets `data->pwm_enable = AUTOMATIC; data->pwm_value = 255;` in software only; `gpd_init_ec()` does something only for `win4_6800u` (`:613`); registers `devm_add_action_or_reset(dev, gpd_fan_reset_hardware, data)`. No EC write at probe on win_mini.
- OBS remove/unbind: no `.remove`; the devm action `gpd_fan_reset_hardware` (`:617-625`) runs: `data->pwm_enable = AUTOMATIC; gpd_set_pwm_enable(data, AUTOMATIC);` i.e. writes 0 to EC 0x047A. Module exit unregisters device and driver (`:732-736`).
- OBS PM: the `platform_driver` (`:679-684`) has only `.probe` and `.driver.name`; there is no `.pm`, no suspend/resume/shutdown callback anywhere in the file.
- OBS EC access (`:251-291`): raw `outb`/`inb` index/data sequence on addr_port/data_port (`outb(0x2E, addr_port); outb(0x11, data_port); outb(0x2F, addr_port); outb(high, data_port); ... 0x10 = low ... 0x12 = data`). No lock in the driver itself and no ACPI EC mutex.
- OBS Kconfig (`drivers/hwmon/Kconfig:767-775`): `config SENSORS_GPD`, `tristate "GPD handhelds"`, `depends on X86 && DMI && HAS_IOPORT`, module `gpd-fan`.
- INF G1617-02 binds as board type `win_mini`. After load `pwm1_enable` reads 2 regardless of the EC's real state (software default, EC not touched). The driver does not re-apply manual mode after resume and does not restore auto before suspend: if the harness leaves `pwm1_enable=1` across s2idle, what the fan does during/after sleep depends purely on the EC keeping or dropping register 0x047A. Safest harness practice: write 2 before suspend, and after resume re-write the desired mode rather than trusting the cached value. A crash/kill -9 of the harness leaves manual PWM in the EC until the module is unloaded or 2 is written; a hard reboot path does not run the devm action (no shutdown hook).
- INF Port 0x4E/0x4F is a shared Super-I/O style index port; another driver claiming it first makes probe fail with -EBUSY.

---

## 3. drivers/acpi/x86/s2idle.c, drivers/acpi/sleep.c, drivers/acpi/ec.c

### LPS0 flow on AMD
- OBS UUIDs/functions (`x86/s2idle.c:40-59`): Microsoft `"11e00d56-ce64-47ce-837b-1f898f9aa461"` (SCREEN_OFF 3, SCREEN_ON 4, ENTRY 5, EXIT 6, MS_ENTRY 7, MS_EXIT 8, TURN_ON_DISPLAY 9); AMD `"e3f32452-febc-43ce-9039-932122d37721"` (`ACPI_LPS0_ENTRY_AMD 2, EXIT_AMD 3, SCREEN_OFF_AMD 4, SCREEN_ON_AMD 5`); function 1 = get device constraints. LPS0 device _HID `"PNP0D80"` (`:36`).
- OBS attach (`:441-511`): both UUIDs are probed on AMD; the AMD mask gets the off-by-one fix only for HIDs AMD0004/AMD0005/AMDI0005 (`amd_picasso`), everything else is treated as `amd_cezanne`. Prints `"Low-power S0 idle used by default for system suspend\n"` (pr_fmt "ACPI: PM: " is in sleep.c; this file's prefix may differ) when FADT LOW_POWER_S0 is set and no mem_sleep default was forced. Then `acpi_ec_mark_gpe_for_wake();`.
- OBS prepare_late order (`:538-582`): [optional `lpi_check_constraints()`] -> AMD SCREEN_OFF (4) -> MS SCREEN_OFF (3) -> AMD ENTRY (2) -> MS MS_ENTRY (7) -> MS ENTRY (5) -> then every registered `handler->prepare()` (amd_pmc OS hint is sent here, i.e. after all _DSMs).
- OBS check (`:584-595`): calls each `handler->check()` (amd_pmc 2.5 s delay / idlemask; pinctrl-amd pending GPIO dump). Called from `s2idle_loop()` each iteration.
- OBS restore_early order (`:597-635`): every `handler->restore()` first (amd_pmc) -> AMD EXIT (3) -> MS EXIT (6) -> MS TURN_ON_DISPLAY (9) -> MS MS_EXIT (8) -> MS SCREEN_ON (4) -> AMD SCREEN_ON (5).
- OBS each _DSM call logs, only when pm_debug_messages is on (`:389-394`): `acpi_handle_info(lps0_device_handle, "%s transitioned to state %s\n", out_obj ? "Successfully" : "Failed to", ...)` with state strings `"screen off" "screen on" "lps0 entry" "lps0 exit" "lps0 ms entry" "lps0 ms exit" "lps0 ms turn on display"`.
- OBS ops table (`:637-646`): `.begin = acpi_s2idle_begin_lps0, .prepare = acpi_s2idle_prepare, .prepare_late = acpi_s2idle_prepare_late_lps0, .check = acpi_s2idle_check_lps0, .wake = acpi_s2idle_wake, .restore_early = acpi_s2idle_restore_early_lps0, .restore = acpi_s2idle_restore, .end = acpi_s2idle_end`.

### Module parameters in s2idle.c
- OBS `:27-29` `module_param(sleep_no_lps0, bool, 0644)` — `"Do not use the special LPS0 device interface"`. Effect: prepare_late/check/restore_early return immediately (`if (!lps0_device_handle || sleep_no_lps0) return`), and `acpi_register_lps0_dev()` returns -ENODEV if it is set at registration time (`:658-659`).
- OBS `:31-33` `module_param(check_lps0_constraints, bool, 0644)` — `"Check LPS0 device constraints"`. When set: constraints fetched once in begin (`:518-533`), and prepare_late logs `acpi_handle_info(..., "LPI: Constraint not met; min power state:%s current power state:%s\n", ...)` (`:329-333`) and `"LPI: Device not power manageable\n"`.
- OBS `drivers/acpi/x86/Makefile`: `obj-$(CONFIG_ACPI) += acpi-x86.o` / `acpi-x86-y += s2idle.o`; no MODULE_PARAM_PREFIX override found in drivers/acpi/x86 or internal.h/sleep.h.
- INF By kbuild's rule (`scripts/Makefile.lib:5-10`, modname = composite object name) these two parameters should appear as `acpi_x86.sleep_no_lps0` / `acpi_x86.check_lps0_constraints` (i.e. `/sys/module/acpi_x86/parameters/`), not `acpi.`. I did not build to confirm; check both `/sys/module/acpi_x86/parameters/` and `/sys/module/acpi/parameters/` at runtime. Both are 0644 so they can be flipped at runtime without a reboot.
- INF With `sleep_no_lps0=1` set before amd_pmc loads, amd_pmc fails LPS0 registration and prints `"failed to register LPS0 sleep handler, expect increased power consumption"`: no OS hint is sent, so S0i3 cannot be reached. Setting it at runtime after registration also skips the hint (handlers are not called).
- INF `check_lps0_constraints=1` is a cheap, read-only way for the harness to get per-device "Constraint not met" lines (info level, no pm_debug_messages needed).

### acpi.ec_no_wakeup
- OBS defined `drivers/acpi/ec.c:139-141`: `static bool ec_no_wakeup __read_mostly; module_param(ec_no_wakeup, bool, 0644); MODULE_PARM_DESC(ec_no_wakeup, "Do not wake up from suspend-to-idle");` (ec.o is part of the built-in `acpi` object, `drivers/acpi/Makefile:48`, so the name is `acpi.ec_no_wakeup`).
- OBS it changes exactly four things:
  1. `ec.c:2122-2124` suspend_noirq: `if (ec_no_wakeup && test_bit(EC_FLAGS_STARTED, &ec->flags) && ec->gpe >= 0 && ec->reference_count >= 1) acpi_set_gpe(NULL, ec->gpe, ACPI_GPE_DISABLE);`
  2. `ec.c:2137-2139` resume_noirq: same condition, `ACPI_GPE_ENABLE`.
  3. `ec.c:2154-2155`: `if (first_ec && !ec_no_wakeup) acpi_mark_gpe_for_wake(NULL, first_ec->gpe);`
  4. `ec.c:2161-2162`: `if (pm_suspend_no_platform() && first_ec && !ec_no_wakeup) acpi_set_gpe_wake_mask(NULL, first_ec->gpe, action);`
- OBS also auto-enabled by DMI (`ec.c:2313-2367`, `2381-2384`): ThinkPad X1 Carbon 6th, X1 Yoga 3rd, HP ZHAN 66 Pro, Lenovo Legion Go S (83L3/83N6/83Q2/83Q3; comment "touchscreen blocks HW sleep when woken up from EC"), TUXEDO GXxHRXx. No GPD entry. Message is `pr_debug("Disabling EC wakeup on suspend-to-idle\n")`.
- INF With `acpi.ec_no_wakeup=1` the EC GPE is disabled for the whole noirq window of s2idle, so nothing the EC signals via its GPE/_Qxx can wake the machine. If the lid switch and/or power button on this device are reported by EC query -> `Notify()` (common on handhelds), they stop working as wake sources. Wake sources that do not go through the EC GPE are unaffected: ACPI fixed power button (checked via `acpi_any_fixed_event_status_set()`), GPIO-routed buttons (pinctrl-amd `amd_gpio_check_wake`), RTC, USB/xHCI PME. Whether G1617-02's lid/power button are EC-routed cannot be determined from kernel source; it needs the DSDT. Because the parameter is 0644 and is tested at each suspend_noirq, it can be toggled at runtime for A/B runs (points 1/2 and 4 take effect immediately; point 3 is only evaluated at LPS0 attach, during boot).
- OBS other EC params (`ec.c:109-136`): `ec_delay`, `ec_max_queries`, `ec_busy_polling`, `ec_polling_guard`, `ec_storm_threshold`, `ec_freeze_events`, plus `ec_event_clearing` (`:2271`).

### acpi_s2idle_prepare / wake / restore (`drivers/acpi/sleep.c`, pr_fmt `"ACPI: PM: "`, `:11`)
- OBS prepare (`:735-756`): `enable_irq_wake(acpi_sci_irq)` (failure `"Warning: Failed to enable wakeup from IRQ %d: %d\n"`), `acpi_ec_set_gpe_wake_mask(ACPI_GPE_ENABLE)`, `acpi_enable_wakeup_devices(ACPI_STATE_S0)`, `acpi_enable_all_wakeup_gpes()`.
- OBS wake (`:758-819`), loop `while (pm_wakeup_pending())`:
  - SCI still armed -> `pm_pr_dbg("Wakeup unrelated to ACPI SCI\n"); return true;`
  - `acpi_any_fixed_event_status_set()` -> `"ACPI fixed event wakeup\n"`, true
  - `acpi_check_wakeup_handlers()` -> `"ACPI custom handler wakeup\n"`, true (this is where pinctrl-amd's `amd_gpio_check_wake` is consulted)
  - `acpi_ec_dispatch_gpe()` true -> `"ACPI non-EC GPE wakeup\n"`, true
  - after draining EC work, `pm_wakeup_pending()` -> `"Wakeup after ACPI Notify sync\n"`, true
  - else `pm_pr_dbg("Rearming ACPI SCI for wakeup\n"); pm_wakeup_clear(acpi_sci_irq); rearm_wake_irq(acpi_sci_irq);` and loop; falls out returning false (go back to sleep).
- OBS `acpi_ec_dispatch_gpe()` (`ec.c:2170-2228`): returns true if any enabled non-EC GPE status is set; otherwise `pm_system_cancel_wakeup()`, and messages `pm_pr_dbg("ACPI EC GPE status set\n")`, `"ACPI EC GPE dispatched\n"`, `"ACPI EC work flushed\n"`; always returns false for EC-only events.
- OBS restore (`:821-841`): drains events, `acpi_enable_all_runtime_gpes()`, `acpi_disable_wakeup_devices(ACPI_STATE_S0)`, clears EC wake mask, `disable_irq_wake(acpi_sci_irq)`.
- INF Full dmesg strings (with prefixes) to grep: `ACPI: PM: Wakeup unrelated to ACPI SCI`, `ACPI: PM: ACPI fixed event wakeup`, `ACPI: PM: ACPI custom handler wakeup`, `ACPI: PM: ACPI non-EC GPE wakeup`, `ACPI: PM: Wakeup after ACPI Notify sync`, `ACPI: PM: Rearming ACPI SCI for wakeup`, `ACPI: EC: ACPI EC GPE status set`, `ACPI: EC: ACPI EC GPE dispatched`, `ACPI: EC: ACPI EC work flushed`. A cycle with repeated `EC GPE dispatched` + `Rearming ACPI SCI` pairs and no final wake is the signature of EC chatter that keeps bouncing the SoC out of S0i3 (each bounce then costs amd_pmc's 2.5 s msleep).
- OBS pm_pr_dbg semantics (`include/linux/suspend.h:540-546`, `kernel/power/main.c:696-699`): printed at KERN_DEBUG when `pm_debug_messages_on && pm_sleep_transition_in_progress()`; otherwise falls back to dynamic debug `pr_debug` if CONFIG_DYNAMIC_DEBUG.
- OBS `acpi_sleep=` options live in `arch/x86/kernel/acpi/sleep.c:153-171` (s3_bios, s3_mode, s3_beep, s4_hwsig, s4_nohwsig, nonvs, nonvs_s3, old_ordering, nobl); none are s2idle-specific. No `module_param` exists in drivers/acpi/sleep.c itself.

---

## 4. kernel/power/*, drivers/base/power/wakeup.c

- OBS `/sys/power/suspend_stats/` (`kernel/power/main.c:541-558`, group `.name = "suspend_stats"` at `:576`): `success`, `fail`, `failed_freeze`, `failed_prepare`, `failed_suspend`, `failed_suspend_late`, `failed_suspend_noirq`, `failed_resume`, `failed_resume_early`, `failed_resume_noirq`, `last_failed_dev`, `last_failed_errno`, `last_failed_step`, `last_hw_sleep`, `total_hw_sleep`, `max_hw_sleep`. Formats: counters `"%u\n"`, hw_sleep `"%llu\n"`, dev/step `"%s\n"`, errno `"%d\n"`. Step names (`:455-462`): `"freeze" "prepare" "suspend" "suspend_late" "suspend_noirq" "resume_noirq"` etc.
- OBS debugfs twin: `debugfs_create_file("suspend_stats", ...)` (`main.c:630`), which also lists the last REC_FAILED_NUM failed devs/errnos/steps (`:582-625`).
- OBS `/sys/power/pm_wakeup_irq` (`main.c:682-692`): read-only; `if (!pm_wakeup_irq()) return -ENODATA; return sysfs_emit(buf, "%u\n", pm_wakeup_irq());`
- OBS `/sys/power/pm_print_times` (`main.c:653-675`): 0/1; default `pm_print_times_enabled = initcall_debug` (`:679`). Effect in `drivers/base/power/main.c:230,245`: `dev_info(dev, "calling %ps @ %i, parent: %s\n", ...)` and `dev_info(dev, "%ps returned %d after %Ld usecs\n", ...)`.
- OBS `/sys/power/pm_debug_messages` (`main.c:702-724`): 0/1; also boot param `__setup("pm_debug_messages", ...)` (`:731`).
- OBS `pm_test`, `pm_print_times`, `pm_wakeup_irq`, `pm_debug_messages` are inside `#ifdef CONFIG_PM_SLEEP_DEBUG` (`main.c:644`, `1096-1100`); `PM_SLEEP_DEBUG` is `def_bool y depends on PM_DEBUG && PM_SLEEP` (`kernel/power/Kconfig:257-259`).
- OBS wake IRQ message (`drivers/base/power/wakeup.c:924-943`, pr_fmt `"PM: "` at `:7`):
  ```
  if (wakeup_irq[0] == 0) wakeup_irq[0] = irq_number;
  else if (wakeup_irq[1] == 0) wakeup_irq[1] = irq_number;
  else irq_number = 0;
  pm_pr_dbg("Triggering wakeup from IRQ %d\n", irq_number);
  ...
  if (irq_number) pm_system_wakeup();
  ```
  Caller: `kernel/irq/pm.c:16-23` `irq_pm_handle_wakeup()` (when an IRQ with IRQD_WAKEUP_ARMED fires, `kernel/irq/chip.c:498-499`). `pm_wakeup_irq()` returns `wakeup_irq[0]` (`wakeup.c:945-948`).
- OBS `pm_wakeup_clear()` (`wakeup.c:907-922`): with a non-zero irq (ACPI rearm path) it drops that IRQ and promotes `wakeup_irq[1]`; with 0 it zeroes both and `atomic_set(&pm_abort_suspend, 0)`. Called with 0 at `kernel/power/main.c:127` (`pm_sleep_fs_sync`) and `kernel/power/process.c:135`.
- OBS other wakeup messages (`wakeup.c:846,857,887`): `"active wakeup source: %s\n"`, `"last active wakeup source: %s\n"`, `"Wakeup pending, aborting suspend\n"`.
- OBS `s2idle_loop()` (`kernel/power/suspend.c:133-161`):
  ```
  pm_pr_dbg("suspend-to-idle\n");
  for (;;) {
      if (s2idle_ops && s2idle_ops->wake) {
          if (s2idle_ops->wake()) break;
      } else if (pm_wakeup_pending()) break;
      if (s2idle_ops && s2idle_ops->check) s2idle_ops->check();
      s2idle_enter();
  }
  pm_pr_dbg("resume from suspend-to-idle\n");
  ```
  `s2idle_enter()` (`:91-131`) sets `S2IDLE_STATE_ENTER`, `wake_up_all_idle_cpus()`, sleeps on `s2idle_wait_head` until `S2IDLE_STATE_WAKE` (set by `s2idle_wake()` from `pm_system_wakeup()`).
- OBS other suspend.c messages: `"suspend entry (%s)\n"` (`:647`), `"suspend exit\n"` (`:650`), `"Some devices failed to suspend, or early wake event detected\n"` (`:529`), `"late suspend of devices failed\n"` (`:433`), `"noirq suspend of devices failed\n"` (`:442`). Device failures: `dev_err(dev, "failed to %s%s: error %d\n", ...)` (`drivers/base/power/main.c:476`).
- OBS `kernel/power/suspend.c:518-519`: `if (state == PM_SUSPEND_TO_IDLE) pm_set_suspend_no_platform();`
- INF `pm_wakeup_irq` holds the first IRQ that fired while armed in the last cycle and is reset at the start of the next suspend; on AMD it is usually the SCI (IRQ 9) or the pinctrl-amd GPIO IRQ (typically 7), so it must be combined with the ACPI/GPIO debug lines to identify the real source. An IRQ-less resume returns -ENODATA (handle that in the harness). `"PM: Triggering wakeup from IRQ 0"` means a third+ IRQ arrived and was not recorded.

---

## 5. drivers/pci/pci-driver.c — devices with no driver / no pm ops

- OBS `pci_pm_suspend()` (`:835-854`):
  ```
  const struct dev_pm_ops *pm = dev->driver ? dev->driver->pm : NULL;
  ...
  if (pci_has_legacy_pm_support(pci_dev))
      return pci_legacy_suspend(dev, PMSG_SUSPEND);
  if (!pm) {
      pci_pm_default_suspend(pci_dev);
      return 0;
  }
  ```
  `pci_pm_default_suspend()` (`:737-742`): `/* Disable non-bridge devices without PM support */ if (!pci_has_subordinate(pci_dev)) pci_disable_enabled_device(pci_dev);`
- OBS `pci_pm_suspend_noirq()` (`:906-920`, `:971-972`):
  ```
  if (!pm) {
      pci_save_state(pci_dev);
      goto set_unknown;
  }
  ...
  set_unknown:
      pci_pm_set_unknown_state(pci_dev);
  ```
  and `pci_pm_set_unknown_state()` (`:651-659`): `if (pci_dev->current_state == PCI_D0) pci_dev->current_state = PCI_UNKNOWN;`
  The D-state transition is only on the `pm != NULL` path (`:940-950`): `if (!pci_dev->state_saved) { pci_save_state(pci_dev); ... if (!pci_dev->skip_bus_pm && pci_power_manageable(pci_dev)) pci_prepare_to_sleep(pci_dev); }`
- OBS The same `pm == NULL` test covers both "no driver bound" (`dev->driver` NULL) and "driver bound but `driver->pm` NULL" (unless the driver has legacy `drv->suspend/resume`, `:744-758`).
- OBS The `!pm` path jumps past the block that sets `skip_bus_pm` on the device and its parent bridge (`:955-964`: `if (pci_dev->current_state == PCI_D0) { pci_dev->skip_bus_pm = true; ... if (pci_dev->bus->self) pci_dev->bus->self->skip_bus_pm = true; }`).
- INF A driverless PCI function (or one whose driver has no dev_pm_ops) is NOT put into D3hot by system suspend: bus mastering is disabled, config space is saved, and it stays in whatever state it was in (D0 unless something else changed it). On AMD S0i3 a function left in D0 can block the SoC's deepest state, so the harness should enumerate PCI functions without a driver (`/sys/bus/pci/devices/*/driver` missing) and check `power_state`. Because the `!pm` path does not set `skip_bus_pm` on the parent, the upstream bridge may still be put into D3hot above a D0 child. (Note: in this tree the `!pm` branch goes to `set_unknown`; quote above is exact.)

---

## 6. xHCI / hcd-pci: where -EBUSY (-16) and friends come from

- OBS `drivers/usb/core/hcd-pci.c:400-416` `check_root_hub_suspended()`: `if (HCD_RH_RUNNING(hcd)) { dev_warn(dev, "Root hub is not suspended\n"); return -EBUSY; }` and for the shared HCD `"Secondary root hub is not suspended\n"`, -EBUSY. Called from `suspend_common()` (`:437`) and from `hcd_pci_suspend_noirq()` (`:540`).
- OBS `suspend_common()` (`:441-462`):
  ```
  if (do_wakeup && HCD_WAKEUP_PENDING(hcd)) return -EBUSY;
  if (do_wakeup && hcd->shared_hcd && HCD_WAKEUP_PENDING(hcd->shared_hcd)) return -EBUSY;
  retval = hcd->driver->pci_suspend(hcd, do_wakeup);
  ...
  /* Check again in case wakeup raced with pci_suspend */
  if ((retval == 0 && do_wakeup && HCD_WAKEUP_PENDING(hcd)) || ...) {
      if (hcd->driver->pci_resume) hcd->driver->pci_resume(hcd, msg);
      retval = -EBUSY;
  }
  ```
  `do_wakeup = device_may_wakeup(dev)` for system sleep (`:430`).
- OBS HCD_FLAG_WAKEUP_PENDING is set in `usb_hcd_resume_root_hub()` (`drivers/usb/core/hcd.c:2398-2409`): `pm_wakeup_event(&hcd->self.root_hub->dev, 0); set_bit(HCD_FLAG_WAKEUP_PENDING, &hcd->flags); queue_work(system_freezable_wq, &hcd->wakeup_work);` and cleared at `hcd.c:2338` in bus resume.
- OBS `xhci_suspend()` (`drivers/usb/host/xhci.c:952-1070`) itself never returns -EBUSY: it returns `-EINVAL` `if (hcd->state != HC_STATE_SUSPENDED || (xhci->shared_hcd && xhci->shared_hcd->state != HC_STATE_SUSPENDED))` (`:963-965`) and `-ETIMEDOUT` at `handshake_error` after `"Clearing Run/Stop bit failed %d\n"` / `"Controller Save State failed %d\n"`. `grep EBUSY xhci.c xhci-pci.c` finds nothing.
- OBS root-hub level -EBUSY in `xhci_bus_suspend()` (`drivers/usb/host/xhci-hub.c:1712-1762`), all `xhci_dbg`:
  - `if (wake_enabled) { if (bus_state->resuming_ports || bus_state->port_remote_wakeup) { ... "usb%d bus suspend to fail because a port is resuming\n" ... return -EBUSY; } }`
  - `if (t1 & PORT_OC) { ... "Bus suspend bailout, port over-current detected\n" return -EBUSY; }`
  - `if ((t1 & PORT_PE) && (t1 & PORT_PLS_MASK) == XDEV_U0) { if ((t1 & PORT_CSC) && wake_enabled) { ... "Bus suspend bailout, port connect change\n" return -EBUSY; }`
- OBS `hcd_bus_suspend()` (`hcd.c:2287-2306`): after a successful bus_suspend, `if (rhdev->do_remote_wakeup) { status = hcd->driver->hub_status_data(hcd, buffer); if (status != 0) { dev_dbg(&rhdev->dev, "suspend raced with wakeup event\n"); hcd_bus_resume(rhdev, PMSG_AUTO_RESUME); status = -EBUSY; } }`; on failure `dev_dbg(&rhdev->dev, "bus %s fail, err %d\n", "suspend", status)` and the root hub is left RH_RUNNING.
- INF Mapping a "-16" in dmesg to a cause:
  - `usbN: PM: failed to suspend ... error -16` on a root hub device (usb1/usb2...) = `xhci_bus_suspend` bailout or the hub_status_data race; the detail is only visible with xhci dynamic debug (`xhci_hcd` dyndbg) or usbcore dyndbg.
  - `xhci_hcd 0000:xx:00.x: PM: failed to suspend async: error -16` on the PCI device = HCD_WAKEUP_PENDING before/after `pci_suspend` (a port signalled remote wake between root hub suspend and controller suspend) or `"Root hub is not suspended"` (dev_warn, visible without debug).
  - Either way the whole suspend aborts with `PM: Some devices failed to suspend, or early wake event detected` and `fail`/`failed_suspend` increment; `last_failed_dev` names the device.
- OBS AMD-specific quirks in `xhci-pci.c`: `XHCI_LIMIT_ENDPOINT_INTERVAL_9` for Ariel/Starship/Fireflight/Raven IDs (`:294-303`); `XHCI_AMD_0x96_HOST` when `hci_version == 0x96` (`:309-310`); `XHCI_AMD_PLL_FIX` if `usb_amd_quirk_pll_check()` (`:313-314`); `XHCI_SUSPEND_DELAY` for 0x145c/0x15e0/0x15e1/0x43bb (`:316-321`); `XHCI_SNPS_BROKEN_SUSPEND` for 0x15e0/0x15e1 (`:323-325`); 0x15e5 -> `XHCI_DISABLE_SPARSE | XHCI_RESET_ON_RESUME` (`:327-330`); 0x43f7 -> `XHCI_DEFAULT_PM_RUNTIME_ALLOW` (`:332-333`); Promontory A -> `XHCI_U2_DISABLE_WAKE` (`:335-340`) and `XHCI_NO_SOFT_RETRY` (`:490-493`); `XHCI_BROKEN_D3COLD_S2I` only for `PCI_DEVICE_ID_AMD_RENOIR_XHCI` 0x1639 (`:342-344`), used at `:832-834` (`pci_d3cold_disable` when target is s2idle).
- OBS `XHCI_RESET_TO_DEFAULT` is set only for Intel Tiger Lake / Alder Lake PCH IDs (`:399-403`).
- OBS drivers/thunderbolt/quirks.c:114 has only a comment-level AMD item: `CLx is not supported on AMD USB4 Yellow Carp and Pink Sardine platforms.`
- INF I found no xhci-pci quirk keyed on a Strix Point / family 1Ah xHCI or USB4 device ID; the Strix controllers run with generic AMD handling (possibly `XHCI_AMD_PLL_FIX` depending on `usb_amd_quirk_pll_check()`, which keys off old SB/Hudson southbridge revisions, `pci-quirks.c:170-176`). I did not enumerate Strix xHCI PCI IDs from the source (none are named there).

---

## 7. "can't set config #%d, error %d" and suspend interaction

- OBS message sources:
  - `drivers/usb/core/generic.c:248-256` (normal enumeration, `usb_generic_driver_probe`): `c = usb_choose_configuration(udev); if (c >= 0) { err = usb_set_configuration(udev, c); if (err && err != -ENODEV) { dev_err(&udev->dev, "can't set config #%d, error %d\n", c, err); /* This need not be fatal.  The user can try to set other configurations. */ } }`
  - `drivers/usb/core/hub.c:2804-2812` (`usb_authorize_device`, sysfs `authorized` path): same string.
- OBS where -110 comes from: `drivers/usb/core/message.c:2216-2218` `ret = usb_control_msg_send(dev, 0, USB_REQ_SET_CONFIGURATION, 0, configuration, 0, NULL, 0, USB_CTRL_SET_TIMEOUT, GFP_NOIO);` with `#define USB_CTRL_SET_TIMEOUT 5000` (`include/linux/usb.h:1937`). On failure (`:2219-2241`) the interfaces are torn down, `usb_set_device_state(dev, USB_STATE_ADDRESS)`, and the error is returned; the device stays registered but unconfigured.
- OBS there is no retry of SET_CONFIGURATION in the probe path (the comment says it is not fatal and the probe continues). Enumeration retries exist only for the earlier steps: `#define PORT_INIT_TRIES 4` (`hub.c:2907/2914`), loop at `hub.c:5476`, `"attempt power cycle\n"` (`:5624`), `"unable to enumerate USB device\n"` (`:5636`).
- INF Therefore a "can't set config #1, error -110" that repeats every few seconds means the device is being enumerated again each time: each occurrence = one new connect event (port status change on the parent) + descriptor reads that succeed + a 5 s SET_CONFIGURATION timeout. Expect interleaved `USB disconnect, device number N` / `new ... USB device number N+1` lines with an incrementing device number. Possible triggers consistent with the code: the device (hub 05e3:0606 or the gamepad behind it) dropping off the bus/resetting itself while unconfigured, the parent port bouncing (power/over-current), or userspace toggling `authorized`/`bConfigurationValue`. The source cannot tell which; the device number sequence and whether the failing dev path is the hub or its child will.
- OBS suspend-relevant checks:
  - Hub work runs on a freezable workqueue: `hub_wq = alloc_workqueue("usb_hub_wq", WQ_FREEZABLE | WQ_PERCPU, 0);` (`hub.c:6099`). The freezer waits for busy freezable workqueues: `kernel/power/process.c:62-63` `wq_busy = freeze_workqueues_busy(); todo += wq_busy;` with `freeze_timeout_msecs = 20 * MSEC_PER_SEC` (`:26`); failure message (`:89-93`): `"Freezing %s %s after %d.%03d seconds (%d tasks refusing to freeze, wq_busy=%d):\n"` with `"aborted"`/`"failed"`.
  - `hub_suspend()` (`hub.c:3976-4028`) returns -EBUSY only for autosuspend: `if (udev && udev->can_submit) { dev_warn(&port_dev->dev, "device %s not suspended yet\n", ...); if (PMSG_IS_AUTO(msg)) return -EBUSY; }` and `if (check_ports_changed(hub)) { if (PMSG_IS_AUTO(msg)) return -EBUSY; pm_wakeup_event(&hdev->dev, 2000); }` (the latter only `if (hdev->do_remote_wakeup && hub->quirk_check_port_auto_suspend)`).
  - `usb_suspend_both()` (`drivers/usb/core/driver.c:1451-1469`): `/* Ignore errors during system sleep transitions */ if (!PMSG_IS_AUTO(msg)) status = 0;` for interfaces, and `if (udev->parent && !PMSG_IS_AUTO(msg)) status = 0;` with the comment "Ignore errors from non-root-hub devices during system sleep transitions."
  - `usb_port_suspend()` (`hub.c:3599`, `3611-3613`): `dev_dbg(&port_dev->dev, "can't suspend, status %d\n", status); ... /* System sleep transitions should never fail */ if (!PMSG_IS_AUTO(msg)) status = 0;`
  - Wakeup events that do abort: `pm_wakeup_event(&port_dev->child->dev, 0)` in `usb_wakeup_notification()` (`hub.c:769`), `pm_wakeup_event(&udev->dev, 0)` on `USB_PORT_STAT_C_SUSPEND` during port resume (`hub.c:3834`), `pm_wakeup_event(&hdev->dev, 2000)` (`hub.c:4007`), and `usb_hcd_resume_root_hub()` (`hcd.c:2404`). Root hub errors are NOT ignored (no `udev->parent`), see Q6.
- INF Net effect of a hub stuck in that re-enumeration loop on system suspend:
  1. It does not fail via `hub_suspend()` or `usb_dev_suspend()` of the external hub/child: those errors are swallowed during system sleep.
  2. It can delay the freeze phase: if `hub_event` is inside the 5 s SET_CONFIGURATION wait when the freezer runs, freezing waits for it (up to 20 s; beyond that `Freezing ... failed ... wq_busy=1` and `failed_freeze` increments). One 5 s timeout fits inside 20 s, so normally this shows up as a slow "Freezing remaining freezable tasks" rather than a failure.
  3. It can abort suspend at the root hub/controller: a connect change on an enabled U0 root port with wake enabled gives `"Bus suspend bailout, port connect change"` -> -EBUSY on usbN, and a port event after the root hub is suspended sets HCD_WAKEUP_PENDING + `pm_wakeup_event`, giving -EBUSY in `suspend_common()` or "Wakeup pending, aborting suspend".
  4. Once suspended, a reconnect on a wake-enabled root port (`PORT_WKOC_E | PORT_WKDISC_E` are set for connected ports when wake_enabled, `xhci-hub.c:1773-1775`) wakes the system via xHCI PME, so the loop can also show up as immediate/spurious resumes. Disabling wakeup on the xHCI PCI device (`power/wakeup`) removes paths 3-4's `do_wakeup` conditions (`wake_enabled` follows `hcd->self.root_hub->do_remote_wakeup`).
- OBS The exact string "suspend failed because port %d is resuming" asked about does not exist in drivers/usb/core/hub.c in this tree; the closest is the xhci-hub.c message quoted in Q6.

---

## 8. drivers/iio/imu/bmi270/

- OBS ACPI table (`bmi270_i2c.c:41-47`):
  ```
  /* GPD Win Mini, Aya Neo AIR Pro, OXP Mini Pro, etc. */
  { "BMI0160",  (kernel_ulong_t)&bmi260_chip_info },
  /* GPD Win Max 2 2023(sincice BIOS v0.40), etc. */
  { "BMI0260",  (kernel_ulong_t)&bmi260_chip_info },
  ```
- OBS the bmi160 driver also claims `"BMI0160"` (`drivers/iio/imu/bmi160/bmi160_i2c.c:57`). Arbitration is by chip ID in bmi270 (`bmi270_core.c:1467-1473`): `/* Some manufacturers use "BMI0160" for both the BMI160 and BMI260. If the device is actually a BMI160, the bmi160 driver should handle it and this driver should not. */ if (chip_id == BMI160_CHIP_ID_VAL) return -ENODEV;`
- OBS probe needs firmware: `request_firmware(&init_data, data->chip_info->fw_name, dev)` (`bmi270_core.c:1513`), names `"bmi260-init-data.fw"` / `"bmi270-init-data.fw"` (`:145-146`).
- OBS PM (`bmi270_core.c:1643-1660`): only runtime PM ops: `const struct dev_pm_ops bmi270_core_pm_ops = { RUNTIME_PM_OPS(bmi270_core_runtime_suspend, bmi270_core_runtime_resume, NULL) };` whose bodies are `iio_device_suspend_triggering()` / `iio_device_resume_triggering()`. Hooked as `.pm = pm_ptr(&bmi270_core_pm_ops)` (`bmi270_i2c.c:60`). `grep pm_runtime drivers/iio/imu/bmi270/*` returns nothing (no `pm_runtime_enable`, no get/put). No SYSTEM_SLEEP ops.
- OBS probe leaves the chip powered and sampling: accel ODR 100 Hz, gyro ODR 200 Hz (`:1560-1571`), then `/* Enable FIFO_WKUP, Disable ADV_PWR_SAVE and FUP_EN */ regmap_write(regmap, BMI270_PWR_CONF_REG, BMI270_PWR_CONF_FIFO_WKUP_MSK);` (`:1575-1577`).
- OBS Kconfig (`drivers/iio/imu/bmi270/Kconfig`): `config BMI270` (hidden tristate, `select IIO_BUFFER`, `select IIO_TRIGGERED_BUFFER`); `config BMI270_I2C` (`tristate "Bosch BMI270 I2C driver"`, `depends on I2C`, `select BMI270`, `select REGMAP_I2C`), module `bmi270_i2c`.
- INF On s2idle the driver does nothing to the IMU: no system-sleep callbacks, and the runtime callbacks are never invoked because runtime PM is never enabled. The sensor keeps running (accel+gyro, advanced power save off) through suspend; that is a small constant draw on its own rail but is not a PCI/SoC device, so it should not by itself block S0i3. If its interrupt line is wired and wake-capable it is a potential wake source only if something enables it as such; the driver does not call `enable_irq_wake`/`device_init_wakeup` (no "wake" matches in my grep of PM symbols; not exhaustively audited). If both bmi160_i2c and bmi270_i2c are enabled, whichever probes first sees the device; bmi270 defers to bmi160 only for chip ID 0xD1. Missing `bmi260-init-data.fw` makes the probe fail (IMU absent, no PM impact).

---

## 9. Panel orientation quirks

- OBS `drivers/gpu/drm/drm_panel_orientation_quirks.c:361-366`:
  ```
  }, {	/* GPD Win Mini */
      .matches = {
        DMI_EXACT_MATCH(DMI_SYS_VENDOR, "GPD"),
        DMI_EXACT_MATCH(DMI_PRODUCT_NAME, "G1617-01")
      },
      .driver_data = (void *)&lcd1080x1920_rightside_up,
  ```
  `lcd1080x1920_rightside_up` (`:127-131`): `.width = 1080, .height = 1920, .orientation = DRM_MODE_PANEL_ORIENTATION_RIGHT_UP`.
- OBS GPD product names present in the table: `MicroPC`, `G1619-01`, `WIN2`, `G1618-03`, `G1617-01` (plus other GPD entries matched differently). There is no `G1617-02` entry; the match is `DMI_EXACT_MATCH`.
- OBS lookup also requires the framebuffer size to match (`:570-572`): `if (data->width != width || data->height != height) continue;`
- OBS efifb uses it (`drivers/video/fbdev/efifb.c:549-564`): `orientation = drm_get_panel_orientation_quirk(efifb_defined.xres, efifb_defined.yres);` -> `info->fbcon_rotate_hint = FB_ROTATE_CW` for RIGHT_UP, `FB_ROTATE_CCW` for LEFT_UP, `FB_ROTATE_UD` for BOTTOM_UP, default `FB_ROTATE_UR`.
- OBS drivers/firmware/sysfb*.c do not reference panel orientation (grep empty). The DRM sysfb drivers do: `drivers/gpu/drm/sysfb/simpledrm.c:872`, `efidrm.c:341-343`, `vesadrm.c:586`, `ofdrm.c:1070`, `corebootdrm.c:260` all call `drm_connector_set_panel_orientation_with_quirk(connector, ..., width, height)`, which applies the DMI quirk (`drivers/gpu/drm/drm_connector.c:3230-3243`). fbcon rotation for DRM fbdev emulation is derived in `drm_fb_helper.c:1682-1702` (`info->fbcon_rotate_hint = FB_ROTATE_CW` for `DRM_MODE_ROTATE_270`, etc.). amdgpu also applies the quirk (`amdgpu_dm_connector.c:2918`).
- INF On G1617-02 no orientation quirk matches, so efifb, simpledrm/efidrm and amdgpu all leave the console unrotated (orientation UNKNOWN -> FB_ROTATE_UR). If the 2025 panel is natively landscape this is correct; if it were a portrait 1080x1920 panel the console would be sideways and a quirk entry would be needed. The source cannot tell which panel G1617-02 has. For G1617-01 the console is rotated CW under efifb, simpledrm/efidrm and amdgpu alike.

---

## 10. drivers/pinctrl/pinctrl-amd.c

- OBS wake-related messages (all `pm_pr_dbg`, so they need pm_debug_messages or dyndbg):
  - `:641-642` in the IRQ handler / wake check: `if (regval & PIN_IRQ_PENDING) pm_pr_dbg("GPIO %d is active: 0x%x", irqnr + i, regval);` (no trailing newline in the format).
  - `:931` from the LPS0 `.check` hook `amd_gpio_check_pending()` (runs every s2idle loop iteration, only `if (!pm_debug_messages_on) return;` otherwise): `pm_pr_dbg("%s: GPIO %d is active: 0x%x.\n", __func__, pin, tmp);` -> `amd_gpio_check_pending: GPIO N is active: 0x...`
  - `:454` `pm_pr_dbg("Setting wake for GPIO %lu to %s\n", ...)` when a consumer arms/disarms wake.
  - `:993-994` at suspend: `pm_pr_dbg("Disabling GPIO #%d interrupt for %s.\n", pin, is_suspend ? "suspend" : "hibernate");` for pins without the suspend wake bit; `:1004-1005` `"Clearing debounce for GPIO #%d during %s.\n"`.
  - `:664-666` `dev_dbg(..., "Disabling spurious GPIO IRQ %d\n", irqnr + i)`.
- OBS wake attribution to ACPI: `acpi_register_wakeup_handler(gpio_dev->irq, amd_gpio_check_wake, gpio_dev);` (`:1257`); `amd_gpio_check_wake` -> `do_amd_gpio_irq_handler(-1, dev_id)` returns true `if (irq < 0 && (regval & BIT(WAKE_STS_OFF)))` (`:645-646`), which produces `ACPI: PM: ACPI custom handler wakeup` in `acpi_s2idle_wake()`.
- OBS debugfs: the driver sets `gpio_dev->gc.dbg_show = amd_gpio_dbg_show;` (`:1207`), rendered by gpiolib into `/sys/kernel/debug/gpio` (`drivers/gpio/gpiolib.c:5587` `debugfs_create_file("gpio", 0444, NULL, NULL, &gpiolib_fops)`). Output (`:219`, `:245-246`): `"WAKE_INT_MASTER_REG: 0x%08x\n"`, then per bank `"GPIO bank%d\n"` and header `"gpio\t  int|active|trigger|S0i3| S3|S4/S5| Z|wake|pull|  orient|       debounce|reg\n"`, one row per pin starting `"#%d\t"` and ending with the raw register `"0x%x\n"` (the table uses UTF-8 symbols).
- OBS ACPI IDs (`:1281-1285`): `AMD0030`, `AMDI0030`, `AMDI0031`, `AMDI0033`. Kconfig `PINCTRL_AMD` is `bool` (`drivers/pinctrl/Kconfig:40-48`), so built-in only.
- INF For wake attribution on this device: with pm_debug_messages=1, the last `GPIO N is active: 0x...` line(s) before `resume from suspend-to-idle` name the GPIO pin; map N to a device with the `S0i3` and `wake` columns of `/sys/kernel/debug/gpio` and the DSDT `_AEI`/GpioInt resources (touchpad I2C-HID interrupt, power button, lid, etc.). A snapshot of `/sys/kernel/debug/gpio` before/after suspend is a cheap harness artefact.

---

## 11. drivers/nvme/host/pci.c — simple suspend vs host-managed

- OBS decision point in `nvme_suspend()` (`:3979-3982`):
  ```
  if (!pci_suspend_retains_context(pdev) || !ctrl->npss ||
      !pcie_aspm_enabled(pdev) ||
      (ndev->ctrl.quirks & NVME_QUIRK_SIMPLE_SUSPEND))
      return nvme_disable_prepare_reset(ndev, true);
  ```
  Otherwise host-managed: freeze queues, disable HMB, `nvme_get_power_state(ctrl, &ndev->last_ps)`, `pci_save_state(pdev)` (comment: "A saved state prevents pci pm from generically controlling the device's power"), `nvme_set_power_state(ctrl, ctrl->npss)` (`:3984-4013`).
- OBS `pci_suspend_retains_context()` (`drivers/pci/pci.c:2966-2988`): false `if (pm_suspend_via_firmware())` or `if (bridge && bridge->broken_l1ss_resume)`; else true.
- OBS quirk set at probe (`pci.c:3715-3726`):
  ```
  if (!noacpi &&
      !(quirks & NVME_QUIRK_FORCE_NO_SIMPLE_SUSPEND) &&
      acpi_storage_d3(&pdev->dev)) {
      dev_info(&pdev->dev, "platform quirk: setting simple suspend\n");
      quirks |= NVME_QUIRK_SIMPLE_SUSPEND;
  }
  ```
- OBS `acpi_storage_d3()` (`drivers/acpi/device_pm.c:1530-1544`): `if (force_storage_d3()) return true;` else reads the `"StorageD3Enable"` _DSD property (`return val == 1`).
- OBS `force_storage_d3()` (`drivers/acpi/x86/utils.c:248-253`): `if (!cpu_feature_enabled(X86_FEATURE_ZEN)) return false; return acpi_gbl_FADT.flags & ACPI_FADT_LOW_POWER_S0;`
- OBS module param `noacpi` (`pci.c:276-278`, 0444, `"disable acpi bios quirks"`) i.e. `nvme.noacpi=1` at load. `NVME_QUIRK_FORCE_NO_SIMPLE_SUSPEND` is applied only for specific SSD + DMI board combos (`:3638-3662`, Kingston NV1/A2000 and Samsung 990 Evo on TUXEDO/other boards); no GPD boards.
- INF On this device (Zen CPU, FADT low-power-S0) `force_storage_d3()` is true, so every NVMe gets `NVME_QUIRK_SIMPLE_SUSPEND`: the controller is shut down in `.suspend` and, because no PCI state is saved by the driver, the PCI core then puts the function into D3 (`pci_prepare_to_sleep`, Q5). Expect `nvme 0000:xx:00.0: platform quirk: setting simple suspend` once at boot; its absence (or `nvme.noacpi=1`) means host-managed PS (NVMe stays in PCI D0 with ASPM), which is the configuration AMD's firmware does not expect for S0i3. Resume cost: a full controller reset (`nvme_try_sched_reset`).

---

## 12. drivers/firmware/efi/efi-pstore.c

- OBS registration (`:247-256`): `.flags = PSTORE_FLAGS_DMESG` only (no CONSOLE/FTRACE/PMSG), `.name = KBUILD_MODNAME`, ops open/close/read/write/erase.
- OBS writes: `efi_pstore_write()` (`:204-233`) creates a variable named `"dump-type%u-%u-%d-%lld-%c"` under `LINUX_EFI_CRASH_GUID` with attributes `EFI_VARIABLE_NON_VOLATILE | EFI_VARIABLE_BOOTSERVICE_ACCESS | EFI_VARIABLE_RUNTIME_ACCESS` (`:17-20`), via `efivar_trylock()` (returns -EBUSY if contended). `efi_pstore_erase()` (`:235-245`) deletes a variable when the pstore file is unlinked (`fs/pstore/inode.c:184-204`).
- OBS when writes happen: with only `PSTORE_FLAGS_DMESG`, pstore registers just the kmsg dumper (`fs/pstore/platform.c:514-517`: `pstore_dumper.max_reason = psinfo->max_reason; pstore_register_kmsg();`). efi-pstore does not set `max_reason`, and `kernel/printk/printk.c:4895-4902` says: `If client has not provided a specific max_reason, default to KMSG_DUMP_OOPS, unless always_kmsg_dump was set.` (`max_reason = always_kmsg_dump ? KMSG_DUMP_MAX : KMSG_DUMP_OOPS; if (reason > max_reason) continue`).
- OBS init (`:258-288`): returns without registering `if (!efivar_supports_writes())` or `if (pstore_disable)`; `record_size` is clamped to >= 1024; on registration pstore reads existing records (`pstore_get_records(0)`, `platform.c:512`) — a read of EFI variables, not a write.
- OBS module params: `record_size` (`:13-15`, uint 0444, `"size of each pstore UEFI var (in bytes, min/default=1024)"`); `pstore_disable` (`:51`, `module_param_cb(..., 0644)`, bool; default `IS_ENABLED(CONFIG_EFI_VARS_PSTORE_DEFAULT_DISABLE)`), and flipping it at runtime calls `efivars_pstore_exit()` / `efivars_pstore_init()` (`:27-44`).
- OBS Kconfig (`drivers/firmware/efi/Kconfig:10-27`): `config EFI_VARS_PSTORE`, `tristate "Register efivars backend for pstore"`, `depends on PSTORE`, `select UCS2_STRING`, `default y`; `config EFI_VARS_PSTORE_DEFAULT_DISABLE` (`bool`, `default n`). Makefile: `obj-$(CONFIG_EFI_VARS_PSTORE) += efi-pstore.o`. `PSTORE` itself is tristate (`fs/pstore/Kconfig:2-3`). `MODULE_ALIAS("platform:efivars")` (`:306`).
- INF Loading efi-pstore does not write NVRAM by itself. It writes only on kmsg dumps of reason panic or oops by default (also emergency/shutdown reasons if `printk.always_kmsg_dump=1`), and deletes variables only when userspace removes files from the pstore filesystem (note systemd-pstore does this on boot if enabled). It can be a module (`efi-pstore`, parameters under `/sys/module/efi_pstore/parameters/`; the Kconfig help text's mention of "efivars module's pstore_disable parameter" is stale naming). For a harness that wants crash traces from failed resumes without NVRAM churn: leave it enabled; each oops consumes `kmsg_bytes`-worth of ~1 KiB variables until the files are deleted.

---

## Things I could not establish from the source
- Which AMDI00xx _HID the GPD firmware exposes for the PMC, and the PCI IDs of the Strix xHCI/USB4 controllers (not named in the tree).
- Whether lid / power button / touchpad wake on G1617-02 go via the EC GPE, a GPIO, or a fixed event (needs DSDT).
- Whether the G1617-02 panel is native landscape or portrait.
- The built `/sys/module` name for `sleep_no_lps0` / `check_lps0_constraints` (inferred `acpi_x86`, not verified by building).
- Why a device would re-enumerate every few seconds (the kernel side only shows that each message is one enumeration ending in a 5 s SET_CONFIGURATION timeout).
