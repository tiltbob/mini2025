#!/usr/bin/env python3
"""Report-generator test against synthetic results (no hardware needed)."""
import csv
import os
import subprocess
import sys
import tempfile

HERE = os.path.dirname(os.path.abspath(__file__))
TOP = os.path.dirname(HERE)


def main():
    with tempfile.TemporaryDirectory() as tmp:
        results = os.path.join(tmp, "results")
        out = os.path.join(tmp, "report")
        subprocess.run([sys.executable, os.path.join(HERE, "make_synthetic.py"), results], check=True)
        proc = subprocess.run([sys.executable, os.path.join(TOP, "tools", "m25-report"), results, "-o", out],
                              check=True, capture_output=True, text=True)
        rows = list(csv.DictReader(open(os.path.join(out, "report.csv"), encoding="utf-8")))
        cycles = list(csv.DictReader(open(os.path.join(out, "cycles.csv"), encoding="utf-8")))
        md = open(os.path.join(out, "report.md"), encoding="utf-8").read()

        def row(kernel, config, kparams=""):
            found = [r for r in rows if r["kernel"] == kernel and r["config"] == config and r["kparams"] == kparams]
            assert len(found) == 1, (kernel, config, kparams, found)
            return found[0]

        assert len(rows) == 9, len(rows)
        assert len(cycles) == 20, len(cycles)
        # kernels are ordered by version, rc before its release, older first
        assert [r["kernel"] for r in rows][0] == "7.2.5-m25" and rows[-1]["kernel"] == "7.4.0-rc6-m25"

        r = row("7.2.5-m25", "a00-usb")
        assert r["s0i3_verdict"] == "FAIL" and r["reached_s0i3"] == "no"
        assert r["residency_pct_median"] == "0.0"
        assert abs(float(r["drain_mw"]) - 4200) < 5, r["drain_mw"]
        assert r["drain_confidence"].startswith("low")
        assert "0000:c5:00.0" in r["blocker"]

        r = row("7.2.5-m25", "a01-gpu")
        assert r["s0i3_verdict"] == "PASS" and r["reached_s0i3"] == "yes"
        assert r["residency_pct_median"] == "98.0"
        assert abs(float(r["drain_mw"]) - 310) < 2
        assert r["wake_source"] == "rtc x3"

        r = row("7.2.5-m25", "a07-hid")
        assert r["s0i3_verdict"] == "FLAKY (2/3 pass)" and r["reached_s0i3"] == "sometimes"
        assert r["broken_after_resume"] == "imu 1/3"
        assert "1 early wake" in r["notes"]
        # energy-weighted drain, not a mean of per-cycle figures
        expected = (320 * 60 + 900 * 22 + 330 * 60) / (60 + 22 + 60)
        assert abs(float(r["drain_mw"]) - expected) < 2, (r["drain_mw"], expected)

        r = row("7.2.5-m25", "s-no-gpu")
        assert r["s0i3_verdict"] == "SKIPPED" and "rebooting" in r["blocker"]

        r = row("7.3.8-m25", "a01-gpu")
        assert r["s0i3_verdict"] == "ERROR (suspend aborted)"
        assert "errno=-16" in r["blocker"] and r["drain_mw"] == ""

        r = row("7.3.8-m25", "a07-hid")
        assert r["s0i3_verdict"] == "PASS" and r["drain_mw"] == "" and "on-ac" in r["drain_confidence"]

        r = row("7.3.8-m25", "soak-90min", "acpi.ec_no_wakeup=1")
        assert r["s0i3_verdict"] == "PASS" and r["drain_confidence"] == "ok"
        assert abs(float(r["drain_mw"]) - 287) < 1

        r = row("7.4.0-rc6-m25", "full")
        assert r["s0i3_verdict"] == "NO HW-SLEEP COUNTER"

        assert "run did not finish" in proc.stderr
        assert "no cycle.env" in proc.stderr
        for needle in ("## Summary", "## Where hardware sleep changes", "## Kernel comparison",
                       "## Failing prerequisite checks", "FAIL amdgpu", "added gpu",
                       "G1617-02", "NOT FINISHED", "acpi.ec_no_wakeup=1"):
            assert needle in md, needle
    print("test_report: OK")


if __name__ == "__main__":
    main()
