# SPDX-FileCopyrightText: 2026 CoreTensor Inc.
# SPDX-License-Identifier: CERN-OHL-S-2.0
#
# ============================================================================
# Test Discovery (auto-detect from filesystem)
# ============================================================================
#
# PURPOSE: Automatically discover tests from filesystem, eliminating manual lists.
# Tests are enabled by default; use skip.mk to disable tests with RTL bugs.
#
# HOW IT WORKS:
#
# 1. TEMPLATE TESTS (tests/isa/tmpl/*.asm.in)
#    - Templates generate tests for multiple modes via sed substitution
#    - OPSIZE-VARIANT templates (contain @IF_OP16@/@IF_OP32@):
#      -> Generate 3 outputs: 16/, 16-32/, 32/
#    - OPSIZE-INVARIANT templates (no @IF_OP directives):
#      -> Generate 2 outputs: 16/, 32/ only
#    - Detection: grep for @IF_OP in template files
#
# 2. STANDALONE TESTS (hand-written .asm in 16/ or 32/)
#    - Tests not generated from templates
#    - Discovery: find .asm files without matching .asm.in
#    - Many are WIP; broken ones listed in skip.mk
#
# 3. UNIT TESTS (tests/vunit/tb_*.vhd)
#    - One testbench per RTL module
#    - Discovery: wildcard tests/vunit/tb_*.vhd
#
# 4. INTEGRATION TESTS (tests/integration/tb_*.vhd)
#    - Multi-module instruction tests
#    - Discovery: wildcard tests/integration/tb_*.vhd
#
# ADDING NEW TESTS:
#   - Template: create tests/isa/tmpl/foo.asm.in, run `make gen-tests`
#   - Standalone: create tests/isa/{16,32}/foo.asm directly
#   - Unit: create tests/vunit/tb_foo.vhd
#   - Integration: create tests/integration/tb_foo.vhd
#
# DISABLING BROKEN TESTS:
#   - Add to appropriate BROKEN_* list in tests/skip.mk with reason
#
# ============================================================================

# --- Templates ---
TEMPLATES := $(wildcard tests/isa/tmpl/*.asm.in)
TEMPLATE_NAMES := $(patsubst tests/isa/tmpl/%.asm.in,%,$(TEMPLATES))

# Opsize-variant: use @IF_OP16@ or @IF_OP32@ -> generate 16/, 16-32/, 32/
# Auto-detect by grepping for @IF_OP directives
OPSIZE_VARIANT_TEMPLATES := $(shell grep -l '@IF_OP' tests/isa/tmpl/*.asm.in 2>/dev/null | xargs -I{} basename {} .asm.in)

# Opsize-invariant: no @IF_OP directives -> generate 16/, 32/ only
OPSIZE_INVARIANT_TEMPLATES := $(filter-out $(OPSIZE_VARIANT_TEMPLATES),$(TEMPLATE_NAMES))

# --- Generated test outputs (from templates) ---
TEST_ASM_16    := $(patsubst %,tests/isa/16/%.asm,$(TEMPLATE_NAMES))
TEST_ASM_16_32 := $(patsubst %,tests/isa/16-32/%.asm,$(OPSIZE_VARIANT_TEMPLATES))
TEST_ASM_32    := $(patsubst %,tests/isa/32/%.asm,$(TEMPLATE_NAMES))
TEST_ASM_32_16 := $(patsubst %,tests/isa/32-16/%.asm,$(OPSIZE_VARIANT_TEMPLATES))
TEST_BIN_16    := $(TEST_ASM_16:.asm=.bin)
TEST_BIN_16_32 := $(TEST_ASM_16_32:.asm=.bin)
TEST_BIN_32    := $(TEST_ASM_32:.asm=.bin)
TEST_BIN_32_16 := $(TEST_ASM_32_16:.asm=.bin)
TEST_GEN_ALL   := $(TEST_BIN_16) $(TEST_BIN_16_32) $(TEST_BIN_32) $(TEST_BIN_32_16)

# --- Standalone tests (hand-written, not from templates) ---
# Find .asm files that don't have a corresponding .asm.in template
STANDALONE_16 := $(filter-out $(TEMPLATE_NAMES),\
    $(patsubst tests/isa/16/%.asm,%,$(wildcard tests/isa/16/*.asm)))
STANDALONE_32 := $(filter-out $(TEMPLATE_NAMES),\
    $(patsubst tests/isa/32/%.asm,%,$(wildcard tests/isa/32/*.asm)))

# --- Unit tests (auto-discover from tests/vunit/) ---
JG86_UNIT_TESTS_ALL := $(patsubst tests/vunit/tb_%.vhd,%,$(wildcard tests/vunit/tb_*.vhd))

# --- Integration tests (auto-discover from tests/integration/) ---
JG86_INTEGRATION_TESTS_ALL := $(patsubst tests/integration/%.vhd,%,$(wildcard tests/integration/tb_*.vhd))

# --- Enabled ISA tests (all discovered minus broken/quirks) ---
ISA_TESTS_16_ENABLED := $(filter-out $(BROKEN_TMPL_16) $(BROKEN_STANDALONE_16) $(QUIRKS_TMPL_16),\
                        $(TEMPLATE_NAMES) $(STANDALONE_16))
ISA_TESTS_16_32_ENABLED := $(filter-out $(BROKEN_TMPL_16_32) $(QUIRKS_TMPL_16_32),$(OPSIZE_VARIANT_TEMPLATES))
ISA_TESTS_32_ENABLED := $(filter-out $(BROKEN_TMPL_32) $(BROKEN_STANDALONE_32) $(QUIRKS_TMPL_32),\
                        $(TEMPLATE_NAMES) $(STANDALONE_32))
ISA_TESTS_32_16_ENABLED := $(filter-out $(BROKEN_TMPL_32_16) $(QUIRKS_TMPL_32_16),$(OPSIZE_VARIANT_TEMPLATES))

# --- Enabled unit/integration tests ---
JG86_UNIT_TESTS_ENABLED := $(filter-out $(BROKEN_UNIT),$(JG86_UNIT_TESTS_ALL))
JG86_INTEGRATION_TESTS_ENABLED := $(filter-out $(BROKEN_INTEGRATION),$(JG86_INTEGRATION_TESTS_ALL))
