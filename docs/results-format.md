# Results format (schema 1)

Stable contract between the image and `tools/m25-report`. Additions will keep
`schema=1`; anything that changes the meaning of an existing key or path
bumps the number, and the report generator will keep reading schema 1.

All `*.env` files are `key=value`, one per line, UTF-8, value runs to the end
of the line, never quoted. A key may be present with an empty value.

```
results/
  .counter                                  last run number
  run-NNNN_<UTC yyyymmddThhmmssZ>_<uname -r>_<plan>/
    run.env                                 identity of the run and the machine
    plan.list                               parsed plan: "<config>\t<key=value ...>"
    progress.log                            what was shown on screen, with UTC times
    summary.txt                             the on-screen summary table
    sysinfo/
      dmi.txt dmidecode.txt cpuinfo.txt     (serial numbers and UUIDs removed)
      cmdline.txt uname.txt kernel.config
      lspci-nn.txt lspci-vvnn.txt input-devices.txt wifi-bt-ident.txt
      dmesg-boot.txt mem_sleep.txt groups.conf mini2025.conf
      acpi-tables/                          raw DSDT, SSDTs, FACP, IVRS, ...
      pstore/                               only if a previous crash left records
    configs/
      NN_<config name>/
        config.env
        prereq.txt                          amd-s2idle-style checks, PASS/FAIL/WARN/INFO/SKIP
        lspci-k.txt lsusb.txt lsusb-tree.txt   with this configuration's drivers
        health-baseline.txt                 device probes before the first suspend
        cycle-KK/
          cycle.env                         the per-cycle verdict (below)
          before/  after/                   snapshots (below)
          dmesg.txt                         complete kernel log of this cycle
          dmesg_flags.txt                   lines of interest grepped from it
          interrupts_diff.txt               /proc/interrupts rows that grew
          health.txt                        device probes after resume
```

The run counter and the UTC time come from the stick and the RTC; if the RTC
is wrong the counter still orders the runs.

## run.env

`schema`, `harness_version`, `run_name`, `plan`, `kernel` (`uname -r`),
`kparams` (kernel parameters beyond the standard boot line, e.g.
`acpi.ec_no_wakeup=1`), `cmdline`, `started`, `finished`, `exit_reason`
(`completed` or `interrupted`; absent if the machine hung or lost power),
`dmi_sys_vendor`, `dmi_product_name`, `dmi_board_name`, `bios_version`,
`bios_date`, `bios_release`, `ec_firmware_release`, `cpu`,
`cpu_family_model`, `microcode`, `s0i3_min_pct`, `n_configs`.

## config.env

`schema`, `name`, `index`, `settings` (the plan's keys for this
configuration), `status` (`running`, `done`, `skipped`), `skip_reason`,
`groups_loaded` (driver groups actually loaded, in load order),
`hub_requested`, `hub_status` (`active`, `unbound`, `portoff`, `absent`,
`unbind-failed`, `portoff-unsupported`), `fan_requested`, `fan_status`,
`trigger`, `cycles_requested`, `duration_s`, `aborted` (e.g. `overtemp`).

## cycle.env

| key | meaning |
|---|---|
| `config`, `cycle`, `trigger`, `requested_s` | what was asked |
| `trigger_note` | set when a manual step was not performed in time |
| `start_epoch` | wall clock (RTC) before suspend |
| `slept_s` | CLOCK_BOOTTIME seconds spent in the write to `/sys/power/state` |
| `suspend_rc`, `suspend_err` | 0, or the shell's error text (e.g. `Device or resource busy`) |
| `hw_sleep_us` | `/sys/power/suspend_stats/last_hw_sleep` after resume; empty if the kernel does not expose it |
| `residency_pct` | `hw_sleep_us` / `slept_s` |
| `s0i3` | `PASS` (>= threshold), `PARTIAL` (> 0), `FAIL` (0), `ERROR` (suspend aborted), `NOSTAT` (no counter) |
| `ac_before`, `ac_after` | 1 = on AC |
| `energy_before_uwh`, `energy_after_uwh` | battery energy right before suspend and immediately after resume |
| `drain_mw` | average drain over `slept_s`; empty when not valid |
| `drain_note` | why `drain_mw` is empty or doubtful (`on-ac`, `no-battery-reading`, `suspend-failed`, `no-change-in-gauge(...)`) |
| `early_wake` | 1 if a timer-triggered cycle woke before 90 % of the requested time |
| `wake_class` | `rtc`, `lid`, `power-button`, `other`, `rtc(assumed:full-duration)`, `safety-alarm(...)` |
| `wake_irq`, `wake_irq_name` | `/sys/power/pm_wakeup_irq` and its handler names |
| `wake_gpe` | ACPI interrupt counters that grew (`name:delta`) |
| `wake_sources` | wakeup sources whose event count grew |
| `wake` | the three above in one string |
| `blocker` | best single explanation when S0i3 was not reached or suspend aborted |
| `fan_rpm_before`, `fan_rpm_after`, `pwm_enable_before`, `pwm_enable_at_resume` | gpd-fan state; `at_resume` is read before the harness touches the fan |
| `max_temp_mc_after` | hottest sensor after resume, millidegrees C |
| `dmesg_flag_lines` | number of lines in `dmesg_flags.txt` |
| `health_broken` | devices that worked before the suspend and do not after it |
| `health_interactive_failed` | devices the operator was asked to operate that gave no input |

## before/ and after/

`suspend_stats.txt` (every file under `/sys/power/suspend_stats`, as
`name:value`), `amd_pmc_s0ix_stats.txt`, `amd_pmc_smu_fw_info.txt`,
`amd_pmc_amd_pmc_idlemask.txt` (or `amd_pmc_MISSING.txt`),
`power_supply.txt`, `wakeup_sources.txt`, `acpi_interrupts.txt`,
`proc_interrupts.txt`, `fan.txt`, `modules.txt` (`/proc/modules`),
`thermal.txt`, `pci_power.txt`, `usb_devices.txt`, `state.txt` (lid, AC, max
temperature), `epoch`, `boottime`.

## health.txt / health-baseline.txt

`<device>=<status> <detail>` for `display keyboard touchpad gamepad imu fan
wifi hub bluetooth`, status `ok`, `broken` or `absent`. With
`health=interactive`, `health.txt` also has `<device>_interactive=ok|no-response|absent`.
What each probe actually tests is in `docs/plans.md`.
