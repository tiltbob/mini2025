# Convenience wrapper. The real logic is in scripts/.
VARIANTS := $(shell grep -v '^[[:space:]]*\(\#\|$$\)' kernels.conf | awk '{print $$1}')

.PHONY: help all test test-report test-plans lint qemu-test $(VARIANTS) clean
help:
	@echo "make <variant>          build one image: $(VARIANTS)"
	@echo "make all                build every variant"
	@echo "make qemu-test IMG=...  boot an image in QEMU/OVMF and check the results"
	@echo "make test               report-generator and plan-parser tests (no build needed)"
	@echo "make lint               shellcheck"

$(VARIANTS):
	scripts/build.sh $@
all: $(VARIANTS)

test: test-report test-plans
test-report:
	python3 tests/test_report.py
test-plans:
	tests/test_plans.sh
lint:
	scripts/lint.sh
qemu-test:
	scripts/qemu-test.sh $(IMG)
clean:
	rm -rf output dist
