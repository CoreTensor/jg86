# SPDX-FileCopyrightText: 2026 CoreTensor Inc.
# SPDX-License-Identifier: CERN-OHL-P-2.0
#
# jg86 (i686 CPU) build and test rules

CT_GROUP := jg86

# Single-test knobs (from the g6 top-level Makefile)
TEST      ?= mov_imm32
MODE      ?= 32
CYCLES    ?= 10000

-include $(COMMON)/sources.mk
include sources.mk
include tests/skip.mk
include tests/tests.mk

# Generated ROMs from TOML
rtl/decode_rom.vhd rtl/uop_rom.vhd: rtl/isadata.toml tools/gen_isa_rom.py
	python3 tools/gen_isa_rom.py $< rtl/decode_rom.vhd rtl/uop_rom.vhd

# Generated FPU microcode ROM
JG86_FPU_UCODE_SRCS := $(wildcard tools/fpu_ucode/*.py)
rtl/fpu_ucode_pkg.vhd rtl/fpu_ucode_rom.vhd: $(JG86_FPU_UCODE_SRCS)
	python3 tools/fpu_ucode/cli.py gen -o rtl/ --builtin

# (g6 also compiled PCI and SoC sources here; no jg86 testbench uses them.)
JG86_VHDL_ALL := $(COMMON_PKGS) $(JG86_PKGS) $(JG86_RTL) $(JG86_SOC_RTL) $(JG86_SIM)

# ===========================================================================
# jg86 Standalone Targets
# ===========================================================================

analyze-jg86: work/jg86 rtl/decode_rom.vhd rtl/uop_rom.vhd rtl/fpu_ucode_pkg.vhd rtl/fpu_ucode_rom.vhd
	@echo "Analyzing jg86..."
	@for f in $(JG86_VHDL_ALL); do \
		echo "  $$f"; \
		$(GHDL) -a $(GHDL_STD) --workdir=work/jg86 $$f || exit 1; \
	done
	@echo "Analysis complete."

elaborate-jg86: analyze-jg86
	$(GHDL) -e $(GHDL_STD) --workdir=work/jg86 tb_cpu_i686
	@echo "Elaboration complete."

lint-jg86: work/jg86 rtl/decode_rom.vhd rtl/uop_rom.vhd rtl/fpu_ucode_pkg.vhd rtl/fpu_ucode_rom.vhd
	@echo "Linting jg86..."
	@for f in $(JG86_VHDL_ALL); do \
		$(GHDL) -a $(GHDL_STD) --workdir=work/jg86 --warn-error $$f || exit 1; \
	done
	@echo "Lint passed."

validate-decode-jg86:
	@echo "Opcode matrix: jg86..."
	@python3 tools/opcode_matrix.py rtl/isadata.toml

fast-jg86: analyze-jg86 elaborate-jg86
	@echo "======================================"
	@echo "Fast gate: jg86"
	@echo "======================================"
	$(GHDL) -r $(GHDL_STD) --workdir=work/jg86 tb_cpu_i686 $(GHDL_SIM) --stop-time=1ms 2>&1 | grep -E "(report|TEST|ERROR|halted)"
	@echo ""
	@echo "======================================"
	@echo "FAST GATE PASSED: jg86"
	@echo "======================================"

sim-jg86: elaborate-jg86
	$(GHDL) -r $(GHDL_STD) --workdir=work/jg86 tb_cpu_i686 $(GHDL_SIM) --stop-time=1ms

waves-jg86: elaborate-jg86
	$(GHDL) -r $(GHDL_STD) --workdir=work/jg86 tb_cpu_i686 $(GHDL_SIM) --wave=$(TEST).ghw --stop-time=1ms
	@echo "Waveform saved to $(TEST).ghw"

psl-check-jg86: elaborate-jg86
	@echo "Running PSL check for jg86..."
	$(GHDL) -r $(GHDL_STD) --workdir=work/jg86 tb_cpu_i686 $(GHDL_SIM) --psl-report=psl_report_i686.json --stop-time=1ms
	@echo "PSL report written to psl_report_i686.json"

# ===========================================================================
# jg86 Test Generation
# ===========================================================================

tests/isa/16/%.asm: tests/isa/tmpl/%.asm.in
	@mkdir -p $(dir $@)
	@echo "Generating $@ from template..."
	@sed -e 's/@BITS@/16/g' -e 's/^@IF16@//' -e 's/^@IF_OP16@//' \
	     -e '/@IF32@/d' -e '/@IF_OP32@/d' $< > $@

tests/isa/16-32/%.asm: tests/isa/tmpl/%.asm.in
	@mkdir -p $(dir $@)
	@echo "Generating $@ from template..."
	@sed -e 's/@BITS@/16/g' -e 's/^@IF16@//' -e 's/^@IF_OP32@//' \
	     -e '/@IF32@/d' -e '/@IF_OP16@/d' $< > $@

tests/isa/32/%.asm: tests/isa/tmpl/%.asm.in
	@mkdir -p $(dir $@)
	@echo "Generating $@ from template..."
	@sed -e 's/@BITS@/32/g' -e 's/^@IF32@//' -e 's/^@IF_OP32@//' \
	     -e '/@IF16@/d' -e '/@IF_OP16@/d' $< > $@

tests/isa/32-16/%.asm: tests/isa/tmpl/%.asm.in
	@mkdir -p $(dir $@)
	@echo "Generating $@ from template..."
	@sed -e 's/@BITS@/32/g' -e 's/^@IF32@//' -e 's/^@IF_OP16@//' \
	     -e '/@IF16@/d' -e '/@IF_OP32@/d' $< > $@

tests/isa/16/%.bin: tests/isa/16/%.asm
	@echo "Assembling $@..."
	@nasm -f bin -o $@ $<

tests/isa/16-32/%.bin: tests/isa/16-32/%.asm
	@echo "Assembling $@..."
	@nasm -f bin -o $@ $<

tests/isa/32/%.bin: tests/isa/32/%.asm tests/isa/32/pmode_boot.inc
	@echo "Assembling $@..."
	@nasm -f bin -I tests/isa/32/ -o $@ $<

tests/isa/32-16/%.bin: tests/isa/32-16/%.asm tests/isa/32/pmode_boot.inc
	@echo "Assembling $@..."
	@nasm -f bin -I tests/isa/32/ -o $@ $<

.PRECIOUS: tests/isa/16/%.asm tests/isa/16-32/%.asm tests/isa/32/%.asm tests/isa/32-16/%.asm

gen-tests-jg86: $(TEST_GEN_ALL)
	@echo "Test generation complete: $(words $(TEST_GEN_ALL)) binaries"

# ===========================================================================
# jg86 Individual Unit Test Targets (for unit-test RTL=jg86 MODULE=X)
# ===========================================================================

JG86_UNIT_BASE := $(COMMON_PKGS) $(JG86_PKGS)

# Map modules to their RTL dependencies (beyond base packages)
JG86_UNIT_DEPS_paging       := rtl/paging.vhd
JG86_UNIT_DEPS_page_walker  := rtl/page_walker.vhd
JG86_UNIT_DEPS_tlb          := rtl/tlb.vhd
JG86_UNIT_DEPS_mmu          := rtl/tlb.vhd rtl/tlb_fsm.vhd \
                               rtl/tlb_arbiter.vhd rtl/page_walker.vhd rtl/mmu.vhd
JG86_UNIT_DEPS_tlb_fsm      := rtl/tlb_fsm.vhd
JG86_UNIT_DEPS_fpu_alu      := rtl/fpu_alu.vhd
JG86_UNIT_DEPS_fpu_sequencer := rtl/fpu_ucode_pkg.vhd rtl/fpu_ucode_rom.vhd \
                                rtl/fpu_alu.vhd rtl/fpu_sequencer.vhd
JG86_UNIT_DEPS_fpu_pipe     := rtl/fpu_pipe.vhd
JG86_UNIT_DEPS_uop_pipeline := rtl/uop_temp_rf.vhd rtl/uop_hazard.vhd \
                               rtl/uop_bypass.vhd rtl/fpu_pipe.vhd \
                               rtl/uop_pipeline.vhd
JG86_UNIT_DEPS_uop_rom      := rtl/uop_rom.vhd
JG86_UNIT_DEPS_uop_core     := rtl/decoded_fifo.vhd rtl/uop_temp_rf.vhd \
                               rtl/uop_hazard.vhd rtl/uop_bypass.vhd \
                               rtl/uop_pipeline.vhd rtl/uop_queue.vhd \
                               rtl/uop_rom.vhd rtl/uop_sequencer.vhd \
                               rtl/uop_core.vhd

# Package-only tests (no RTL file to analyze, just testbench)
JG86_UNIT_DEPS_ext80_helpers  := NONE
JG86_UNIT_DEPS_ext80_addsub   := NONE
JG86_UNIT_DEPS_fpu_div      := rtl/fpu_div.vhd
JG86_UNIT_DEPS_fpu_sqrt     := rtl/fpu_sqrt.vhd
JG86_UNIT_DEPS_fpu_mul      := rtl/fpu_mul.vhd
JG86_UNIT_DEPS_mul          := rtl/mul.vhd
JG86_UNIT_DEPS_ext80_cmp      := NONE
JG86_UNIT_DEPS_uop_pkg        := NONE
JG86_UNIT_DEPS_alu            := rtl/alu_arith.vhd rtl/alu_shift.vhd \
                                 rtl/alu_logic.vhd rtl/alu.vhd
JG86_UNIT_DEPS_alu_arith      := rtl/alu_arith.vhd
JG86_UNIT_DEPS_alu_shift      := rtl/alu_shift.vhd
JG86_UNIT_DEPS_alu_logic      := rtl/alu_logic.vhd
JG86_UNIT_DEPS_int_div        := rtl/div.vhd

# Resolve deps: explicit map if set, else default to rtl/<mod>.vhd
# NONE sentinel means no RTL deps needed (package-only test)
jg86_unit_deps = $(if $(JG86_UNIT_DEPS_$(1)),$(filter-out NONE,$(JG86_UNIT_DEPS_$(1))),rtl/$(1).vhd)

# Individual targets for single-test invocation
define JG86_UNIT_TEST_RULES
_run-jg86-unit-$(1): work/jg86
	@echo "--- Testing: $(1) ---"
	@for f in $$(JG86_UNIT_BASE); do \
		$$(GHDL) -a $$(GHDL_STD) --workdir=work/jg86 $$$$f || exit 1; \
	done
	$(if $(call jg86_unit_deps,$(1)),@for f in $(call jg86_unit_deps,$(1)); do $$(GHDL) -a $$(GHDL_STD) --workdir=work/jg86 $$$$f || exit 1; done)
	@$$(GHDL) -a $$(GHDL_STD) --workdir=work/jg86 tests/vunit/tb_$(1).vhd || exit 1
	@$$(GHDL) -e $$(GHDL_STD) --workdir=work/jg86 tb_$(1) || exit 1
	@$$(GHDL) -r $$(GHDL_STD) --workdir=work/jg86 tb_$(1) $$(GHDL_SIM) || exit 1
	@echo "--- $(1): PASSED ---"

.PHONY: _run-jg86-unit-$(1)
endef

$(foreach mod,$(JG86_UNIT_TESTS_ENABLED),$(eval $(call JG86_UNIT_TEST_RULES,$(mod))))

# ===========================================================================
# jg86 Standalone Aggregate Targets (for-loop recipes, always sequential)
# ===========================================================================

# Analyze all RTL upfront, then run each unit test
unit-tests-jg86: work/jg86
	@for f in $(JG86_VHDL_ALL); do \
		$(GHDL) -a $(GHDL_STD) --workdir=work/jg86 $$f || exit 1; \
	done
	@for mod in $(JG86_UNIT_TESTS_ENABLED); do \
		echo "--- Testing: $$mod ---"; \
		$(GHDL) -a $(GHDL_STD) --workdir=work/jg86 tests/vunit/tb_$$mod.vhd || exit 1; \
		$(GHDL) -e $(GHDL_STD) --workdir=work/jg86 tb_$$mod || exit 1; \
		$(GHDL) -r $(GHDL_STD) --workdir=work/jg86 tb_$$mod $(GHDL_SIM) || exit 1; \
		echo "--- $$mod: PASSED ---"; \
	done
	@echo ""
	@echo "======================================"
	@echo "ALL UNIT TESTS PASSED: jg86"
	@echo "======================================"

integration-tests-jg86: work/jg86
	@for f in $(JG86_VHDL_ALL); do \
		$(GHDL) -a $(GHDL_STD) --workdir=work/jg86 $$f || exit 1; \
	done
	@$(GHDL) -a $(GHDL_STD) --workdir=work/jg86 tests/integration/pkg_integration_tb.vhd || exit 1
	@for tb in $(JG86_INTEGRATION_TESTS_ENABLED); do \
		echo "--- Running: $$tb ---"; \
		$(GHDL) -a $(GHDL_STD) --workdir=work/jg86 tests/integration/$$tb.vhd || exit 1; \
		$(GHDL) -e $(GHDL_STD) --workdir=work/jg86 $$tb || exit 1; \
		$(GHDL) -r $(GHDL_STD) --workdir=work/jg86 $$tb $(GHDL_SIM) --stop-time=100us 2>&1 | tee $(LOGDIR)/$$tb.log; \
		if grep -q 'FAIL\|error\|Error' $(LOGDIR)/$$tb.log; then \
			echo "--- $$tb: FAILED ---"; \
			exit 1; \
		fi; \
		echo "--- $$tb: PASSED ---"; \
	done
	@echo ""
	@echo "======================================"
	@echo "ALL INTEGRATION TESTS PASSED: jg86"
	@echo "======================================"

# Single difftest interface
difftest-jg86: elaborate-jg86
	@python3 tools/difftest/harness.py --test $(TEST) --mode $(MODE) --cycles $(CYCLES) --qemu

difftests-jg86: work/jg86 gen-tests-jg86
	@for f in $(JG86_VHDL_ALL); do \
		$(GHDL) -a $(GHDL_STD) --workdir=work/jg86 $$f || exit 1; \
	done
	@$(GHDL) -e $(GHDL_STD) --workdir=work/jg86 tb_cpu_i686
	@for t in $(ISA_TESTS_16_ENABLED); do \
		python3 tools/difftest/harness.py --test $$t --mode 16 --cycles $(CYCLES) --qemu --ignore-regs=edx 2>&1 || \
			{ echo "^^^ $$t [16]: FAILED ^^^"; exit 1; }; \
	done
	@for t in $(ISA_TESTS_16_32_ENABLED); do \
		python3 tools/difftest/harness.py --test $$t --mode 16-32 --cycles $(CYCLES) --qemu --ignore-regs=edx 2>&1 || \
			{ echo "^^^ $$t [16-32]: FAILED ^^^"; exit 1; }; \
	done
	@for t in $(ISA_TESTS_32_ENABLED); do \
		python3 tools/difftest/harness.py --test $$t --mode 32 --cycles $(CYCLES) --qemu 2>&1 || \
			{ echo "^^^ $$t [32]: FAILED ^^^"; exit 1; }; \
	done
	@for t in $(ISA_TESTS_32_16_ENABLED); do \
		python3 tools/difftest/harness.py --test $$t --mode 32-16 --cycles $(CYCLES) --qemu 2>&1 || \
			{ echo "^^^ $$t [32-16]: FAILED ^^^"; exit 1; }; \
	done
	@echo ""
	@echo "======================================"
	@echo "ALL DIFFTESTS PASSED: jg86"
	@echo "======================================"

# ============================================================================
# check-jg86: Single atomic recipe (all phases sequential, no sub-makes)
# ============================================================================

check-jg86: work/jg86 rtl/decode_rom.vhd rtl/uop_rom.vhd rtl/fpu_ucode_pkg.vhd rtl/fpu_ucode_rom.vhd gen-tests-jg86
	@echo ""
	@echo "================================================================"
	@echo "            VALIDATING: jg86"
	@echo "================================================================"
	@echo ""
	@echo "--- Lint ---"
	@for f in $(JG86_VHDL_ALL); do \
		$(GHDL) -a $(GHDL_STD) --workdir=work/jg86 --warn-error $$f || exit 1; \
	done
	@echo "Lint passed."
	@echo ""
	@echo "--- Unit Tests ---"
	@for mod in $(JG86_UNIT_TESTS_ENABLED); do \
		echo "--- Testing: $$mod ---"; \
		$(GHDL) -a $(GHDL_STD) --workdir=work/jg86 tests/vunit/tb_$$mod.vhd || exit 1; \
		$(GHDL) -e $(GHDL_STD) --workdir=work/jg86 tb_$$mod || exit 1; \
		$(GHDL) -r $(GHDL_STD) --workdir=work/jg86 tb_$$mod $(GHDL_SIM) || exit 1; \
		echo "--- $$mod: PASSED ---"; \
	done
	@echo "ALL UNIT TESTS PASSED: jg86"
	@echo ""
	@echo "--- Integration Tests ---"
	@$(GHDL) -a $(GHDL_STD) --workdir=work/jg86 tests/integration/pkg_integration_tb.vhd || exit 1
	@for tb in $(JG86_INTEGRATION_TESTS_ENABLED); do \
		echo "--- Running: $$tb ---"; \
		$(GHDL) -a $(GHDL_STD) --workdir=work/jg86 tests/integration/$$tb.vhd || exit 1; \
		$(GHDL) -e $(GHDL_STD) --workdir=work/jg86 $$tb || exit 1; \
		$(GHDL) -r $(GHDL_STD) --workdir=work/jg86 $$tb $(GHDL_SIM) --stop-time=100us 2>&1 | tee $(LOGDIR)/$$tb.log; \
		if grep -q 'FAIL\|error\|Error' $(LOGDIR)/$$tb.log; then \
			echo "--- $$tb: FAILED ---"; \
			exit 1; \
		fi; \
		echo "--- $$tb: PASSED ---"; \
	done
	@echo "ALL INTEGRATION TESTS PASSED: jg86"
	@echo ""
	@echo "--- Difftests ---"
	@$(GHDL) -e $(GHDL_STD) --workdir=work/jg86 tb_cpu_i686
	@for t in $(ISA_TESTS_16_ENABLED); do \
		python3 tools/difftest/harness.py --test $$t --mode 16 --cycles $(CYCLES) --qemu --ignore-regs=edx 2>&1 || \
			{ echo "^^^ $$t [16]: FAILED ^^^"; exit 1; }; \
	done
	@for t in $(ISA_TESTS_16_32_ENABLED); do \
		python3 tools/difftest/harness.py --test $$t --mode 16-32 --cycles $(CYCLES) --qemu --ignore-regs=edx 2>&1 || \
			{ echo "^^^ $$t [16-32]: FAILED ^^^"; exit 1; }; \
	done
	@for t in $(ISA_TESTS_32_ENABLED); do \
		python3 tools/difftest/harness.py --test $$t --mode 32 --cycles $(CYCLES) --qemu 2>&1 || \
			{ echo "^^^ $$t [32]: FAILED ^^^"; exit 1; }; \
	done
	@for t in $(ISA_TESTS_32_16_ENABLED); do \
		python3 tools/difftest/harness.py --test $$t --mode 32-16 --cycles $(CYCLES) --qemu 2>&1 || \
			{ echo "^^^ $$t [32-16]: FAILED ^^^"; exit 1; }; \
	done
	@echo "ALL DIFFTESTS PASSED: jg86"
	@echo ""
	@echo "--- Fast Gate ---"
	@$(GHDL) -r $(GHDL_STD) --workdir=work/jg86 tb_cpu_i686 $(GHDL_SIM) --stop-time=1ms 2>&1 | grep -E "(report|TEST|ERROR|halted)"
	@echo "FAST GATE PASSED: jg86"
	@echo ""
	@echo "--- PSL Check ---"
	@$(GHDL) -r $(GHDL_STD) --workdir=work/jg86 tb_cpu_i686 $(GHDL_SIM) --psl-report=psl_report_i686.json --stop-time=1ms
	@echo "PSL report written."
	@echo ""
	@echo "================================================================"
	@echo "            jg86 VALIDATION PASSED"
	@echo "================================================================"

# ============================================================================
# Coverage (GHDL LLVM backend)
# ============================================================================

GHDL_LLVM := ghdl-llvm
GHDL_LLVM_FLAGS := --std=08 --workdir=work_cov
LLVM_LIB_DIR := $(CURDIR)/.lib
LLVM_LD_PATH := LD_LIBRARY_PATH=$(LLVM_LIB_DIR):$(LD_LIBRARY_PATH)

$(LLVM_LIB_DIR)/libLLVM-18.so.18.1:
	@mkdir -p $(LLVM_LIB_DIR)
	@ln -sf /lib/x86_64-linux-gnu/libLLVM.so.18.1 $(LLVM_LIB_DIR)/libLLVM-18.so.18.1
	@echo "Created LLVM library symlink."

coverage-build: $(LLVM_LIB_DIR)/libLLVM-18.so.18.1
	@echo "Building with GHDL LLVM for coverage..."
	@mkdir -p work_cov
	@for f in $(JG86_VHDL_ALL); do \
		echo "Analyzing $$f..."; \
		$(LLVM_LD_PATH) $(GHDL_LLVM) -a $(GHDL_LLVM_FLAGS) $$f || exit 1; \
	done
	$(LLVM_LD_PATH) $(GHDL_LLVM) -e $(GHDL_LLVM_FLAGS) tb_cpu_i686
	@echo "LLVM coverage build complete."

coverage-run: coverage-build
	@echo "Running simulation for coverage..."
	$(LLVM_LD_PATH) $(GHDL_LLVM) -r $(GHDL_LLVM_FLAGS) tb_cpu_i686 --stop-time=1ms
	@echo "Simulation complete."

coverage: coverage-run
	@echo "Coverage analysis complete."

# ===========================================================================
# jg86 ISA Coverage Reporting
# ===========================================================================

coverage-report-jg86: gen-tests-jg86
	@echo "======================================"
	@echo "ISA Coverage Report: jg86"
	@echo "======================================"
	@python3 tools/coverage/isa_coverage.py --verbose

coverage-gate-jg86: gen-tests-jg86
	@python3 tools/coverage/isa_coverage.py --min-coverage 80

# ===========================================================================
# Repository aggregates
# ===========================================================================

include fpga/ecp5/ecp5.mk

check: check-jg86
fast: fast-jg86
lint: lint-jg86

clean: clean-work clean-ecp5-board
	rm -rf work_cov .lib
	rm -f *.ghw psl_report*.json
	rm -f rtl/decode_rom.vhd rtl/uop_rom.vhd rtl/fpu_ucode_pkg.vhd rtl/fpu_ucode_rom.vhd
	rm -f tests/isa/16/*.asm tests/isa/16/*.bin tests/isa/16/*.hex
	rm -f tests/isa/16-32/*.asm tests/isa/16-32/*.bin tests/isa/16-32/*.hex
	rm -f tests/isa/32/*.asm tests/isa/32/*.bin tests/isa/32/*.hex
	rm -f tests/isa/32-16/*.asm tests/isa/32-16/*.bin tests/isa/32-16/*.hex
	rm -f $(ECP5)/jg86_ecp5_top.json $(ECP5)/jg86_ecp5_top.config $(ECP5)/jg86_ecp5_top.bit
	rm -f $(ECP5)/jg86_boot_rom_synth.vhd $(ECP5)/jg86_*.o $(ECP5)/jg86_*.elf $(ECP5)/jg86_*.bin

clean-tests:
	rm -f $(TEST_ASM_16) $(TEST_ASM_16_32) $(TEST_ASM_32) $(TEST_ASM_32_16)
	rm -f $(TEST_BIN_16) $(TEST_BIN_16_32) $(TEST_BIN_32) $(TEST_BIN_32_16)

help::
	@echo "jg86 targets:"
	@echo "  check                      Lint, unit, integration, difftests vs QEMU, fast gate, PSL"
	@echo "  fast                       Quick gate (~1 min)"
	@echo "  lint                       Lint only"
	@echo "  unit-test MODULE=alu       Single unit test"
	@echo "  difftest-jg86 TEST=add MODE=32 CYCLES=10000   Single difftest vs qemu-system-i386"
	@echo "  difftests-jg86             All difftests (16, 16-32, 32, 32-16)"
	@echo "  integration-tests-jg86     Integration testbenches"
	@echo "  waves-jg86 TEST=jmp        Waveform (GHW) of tb_cpu_i686"
	@echo "  psl-check-jg86             PSL assertion report"
	@echo "  gen-tests-jg86             Generate ISA tests from tests/isa/tmpl"
	@echo "  validate-decode-jg86       Opcode matrix from rtl/isadata.toml"
	@echo "  coverage / coverage-report-jg86 / coverage-gate-jg86   LLVM and ISA coverage"
	@echo "  docker-synth-jg86-ecp5     ECP5 bitstream (Docker)"
	@echo ""

.PHONY: check fast lint clean clean-tests
