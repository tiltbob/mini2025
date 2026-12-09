mini2025 sleep harness - data partition (M25DATA)

  mini2025.conf    choose the test plan and options (plain text)
  boot-extra.cfg   optional extra kernel parameters / console rotation
  plans/           your own plans (see plans/README.txt)
  authorized_keys  optional, for ssh=1
  results/         one directory per run: run-NNNN_<UTC time>_<kernel>_<plan>

Bring the whole results/ directory back for analysis:
    tools/m25-report results/ -o report/
Full documentation: README.md in the repository.
