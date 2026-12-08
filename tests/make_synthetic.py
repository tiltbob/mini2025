#!/usr/bin/env python3
"""Write a synthetic results tree in the on-device format (schema 1).

    tests/make_synthetic.py OUTDIR

Used by tests/test_report.py, and handy for looking at what the report
generator produces before any real hardware run. The numbers are invented.
"""
import os
import sys


def put(path, mapping):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8") as fh:
        for key, value in mapping.items():
            fh.write(f"{key}={value}\n")


def cycle(cfg_dir, n, name, *, slept=60.0, hw_us=58_800_000, rc=0, verdict=None, e0=40_000_000, drain_mw=350,
          ac=0, wake="rtc", early=0, blocker="", broken="", requested=60, trigger="rtc", noresp=""):
    residency = "" if hw_us is None else f"{hw_us / 1e6 / slept * 100:.1f}"
    if verdict is None:
        verdict = "ERROR" if rc else "NOSTAT" if hw_us is None else "FAIL" if hw_us == 0 else "PASS" if float(residency) >= 90 else "PARTIAL"
    e1 = int(e0 - drain_mw * 1000 * slept / 3600)
    valid = not ac and not rc
    put(os.path.join(cfg_dir, f"cycle-{n:02d}", "cycle.env"), {
        "schema": 1, "config": name, "cycle": n, "trigger": trigger, "trigger_note": "", "requested_s": requested,
        "start_epoch": 1796000000 + n * 100, "slept_s": slept, "suspend_rc": rc,
        "suspend_err": "sh: write error: Device or resource busy" if rc else "",
        "hw_sleep_us": "" if hw_us is None else hw_us, "residency_pct": "" if rc else residency, "s0i3": verdict,
        "ac_before": ac, "ac_after": ac, "energy_before_uwh": e0, "energy_after_uwh": e1,
        "drain_mw": drain_mw if valid else "", "drain_note": "" if valid else ("on-ac" if ac else "suspend-failed"),
        "early_wake": early, "wake_class": wake, "wake_irq": 9, "wake_irq_name": "acpi",
        "wake_gpe": "ff_rt_clk:1 sci:1" if wake == "rtc" else "gpe0B:3 sci:3", "wake_sources": "",
        "wake": f"{wake} irq=9(acpi)", "blocker": blocker, "fan_rpm_before": 0, "fan_rpm_after": 0,
        "pwm_enable_before": 2, "pwm_enable_at_resume": 2, "max_temp_mc_after": 41000, "dmesg_flag_lines": 3,
        "health_broken": broken, "health_interactive_failed": noresp,
    })


def config(run_dir, idx, name, groups, **extra):
    cfg_dir = os.path.join(run_dir, "configs", f"{idx:02d}_{name}")
    env = {"schema": 1, "name": name, "index": idx, "settings": "cycles=3 duration=60 trigger=rtc",
           "hub_requested": "active", "hub_status": "active", "fan_requested": "keep", "fan_status": "keep",
           "groups_loaded": groups, "trigger": "rtc", "cycles_requested": 3, "duration_s": 60, "status": "done"}
    env.update(extra)
    put(os.path.join(cfg_dir, "config.env"), env)
    return cfg_dir


def run(root, number, kernel, kparams, plan, finished=True):
    name = f"run-{number:04d}_20261210T10{number:02d}00Z_{kernel}_{plan}"
    run_dir = os.path.join(root, name)
    env = {"schema": 1, "harness_version": "synthetic", "run_name": name, "plan": plan, "kernel": kernel,
           "kparams": kparams, "cmdline": f"console=tty0 {kparams}", "started": "20261210T100000Z",
           "dmi_sys_vendor": "GPD", "dmi_product_name": "G1617-02", "dmi_board_name": "G1617-02",
           "bios_version": "1.07", "bios_date": "03/14/2025", "bios_release": "1.7", "ec_firmware_release": "1.3",
           "cpu": "AMD Ryzen AI 9 HX 370 w/ Radeon 890M", "cpu_family_model": "26/36", "microcode": "0xb204011",
           "s0i3_min_pct": 90, "n_configs": 4}
    if finished:
        env.update(finished="20261210T110000Z", exit_reason="completed")
    put(os.path.join(run_dir, "run.env"), env)
    return run_dir


def main(root):
    # Kernel A: additive run where S0i3 appears once the GPU driver is loaded,
    # then becomes flaky with the HID group, plus one skipped configuration.
    r = run(root, 1, "7.2.5-m25", "", "additive")
    c = config(r, 1, "a00-usb", "usb")
    with open(os.path.join(c, "prereq.txt"), "w") as fh:
        fh.write("PASS amd_pmc: bound\nFAIL amdgpu: 0000:c5:00.0 not bound to amdgpu (driver: none)\n")
    for n in (1, 2, 3):
        cycle(c, n, "a00-usb", hw_us=0, drain_mw=4200, blocker="no/low hardware sleep; PCI devices without driver (stay in D0): 0000:c5:00.0")
    c = config(r, 2, "a01-gpu", "usb gpu")
    for n in (1, 2, 3):
        cycle(c, n, "a01-gpu", drain_mw=310)
    c = config(r, 3, "a07-hid", "usb gpu hid")
    cycle(c, 1, "a07-hid", drain_mw=320)
    cycle(c, 2, "a07-hid", slept=22.0, hw_us=9_000_000, drain_mw=900, wake="other", early=1, blocker="woke early (other)")
    cycle(c, 3, "a07-hid", drain_mw=330, broken="imu")
    config(r, 4, "s-no-gpu", "", status="skipped", skip_reason="needs group 'gpu' unloaded, which is only possible by rebooting")

    # Kernel B: the same configurations, xHCI refuses to suspend; one on AC.
    r = run(root, 2, "7.3.8-m25", "", "additive")
    c = config(r, 1, "a00-usb", "usb")
    for n in (1, 2, 3):
        cycle(c, n, "a00-usb", hw_us=0, drain_mw=4300, blocker="no/low hardware sleep")
    c = config(r, 2, "a01-gpu", "usb gpu")
    for n in (1, 2, 3):
        cycle(c, n, "a01-gpu", slept=1.2, rc=1, hw_us=0, blocker="suspend aborted: Device or resource busy dev=0000:c4:00.4, errno=-16, step=suspend_noirq,")
    c = config(r, 3, "a07-hid", "usb gpu hid")
    for n in (1, 2, 3):
        cycle(c, n, "a07-hid", ac=1)

    # Kernel B with a kernel parameter, long soak, and an unfinished run.
    r = run(root, 3, "7.3.8-m25", "acpi.ec_no_wakeup=1", "soak")
    c = config(r, 1, "soak-90min", "usb gpu nvme", duration_s=5400)
    cycle(c, 1, "soak-90min", slept=5400.0, hw_us=5_380_000_000, drain_mw=287, requested=5400)
    r = run(root, 4, "7.4.0-rc6-m25", "", "full", finished=False)
    c = config(r, 1, "full", "usb gpu nvme", status="running")
    cycle(c, 1, "full", hw_us=None)
    os.makedirs(os.path.join(c, "cycle-02", "before"))  # hung: no cycle.env


if __name__ == "__main__":
    main(sys.argv[1])
