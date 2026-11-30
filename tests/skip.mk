# SPDX-FileCopyrightText: 2026 CoreTensor Inc.
# SPDX-License-Identifier: CERN-OHL-P-2.0
#
# ============================================================================
# BROKEN Lists - Tests temporarily disabled due to RTL bugs
# ============================================================================
#
# BROKEN = Test is ISA-valid but RTL implementation doesn't pass yet.
#          Re-enable when RTL bug is fixed.
#
# These are NOT tests that don't apply to a mode architecturally.
# If a test shouldn't run in a mode per i686 ISA (e.g., SYSENTER in real mode),
# fix the template to self-skip gracefully (see sysenter.asm.in, sldt_lldt.asm.in).
#
# USAGE:
#   - Add test name to appropriate BROKEN_* variable
#   - Tests listed here will be excluded from `make difftests`, `make unit_tests`
#   - Re-enable by removing from the list when RTL is fixed
#
# CATEGORIES:
#   BROKEN_TMPL_*      - Template-generated ISA tests with RTL bugs
#   BROKEN_STANDALONE_* - Hand-written mode-specific tests with RTL bugs
#   BROKEN_UNIT        - Unit tests with incomplete testbenches
#   BROKEN_INTEGRATION - Integration tests with RTL bugs
#
# ============================================================================

# --- 16-bit real mode tests with RTL bugs ---
# These tests are ISA-valid in 16-bit real mode but fail due to RTL issues
BROKEN_TMPL_16 :=

# --- 16-bit mode with 32-bit operands (opsize override) ---
BROKEN_TMPL_16_32 :=

# --- 32-bit protected mode tests with RTL bugs ---
BROKEN_TMPL_32 :=

# --- 32-bit mode with 16-bit operands (opsize override) ---
BROKEN_TMPL_32_16 :=

# --- Standalone 16-bit tests with RTL bugs ---
# Hand-written tests in tests/isa/16/ not from templates
BROKEN_STANDALONE_16 :=

# --- Standalone 32-bit tests with RTL bugs ---
# Hand-written tests in tests/isa/32/ not from templates
BROKEN_STANDALONE_32 :=

# --- Unit tests with incomplete testbenches ---
# NOTE: Unit test skips are for testbench issues, not RTL bugs.
# If RTL has a bug, fix the RTL, don't skip the test.
# fpu_pipe, fpu_sequencer, uop_sequencer: fail 'severity error' assertions;
# see BUGS.md.  Remove each when fixed.
BROKEN_UNIT := fpu_pipe fpu_sequencer uop_sequencer

# --- Integration tests with RTL bugs ---
BROKEN_INTEGRATION :=

# ============================================================================
# QUIRKS Lists - Tests skipped due to behavioral/compatibility issues
# ============================================================================
#
# QUIRKS = Test is correct but skipped due to:
#   - QEMU behavioral differences from Intel manual
#   - Testbench limitations (memory range, timing)
#   - Reference implementation quirks
#
# Unlike BROKEN, these are NOT RTL bugs to fix.
# Each entry must have a detailed comment explaining why.
#
# ============================================================================

# --- 16-bit mode quirks ---
QUIRKS_TMPL_16 := \
    fence_ops     \
    fpu_advanced  \
    fpu_transcend \
    verr_verw
# fence_ops: LFENCE/MFENCE/SFENCE are valid in all modes per Intel SDM (only #UD
#            conditions are missing CPUID SSE2 bit or LOCK prefix). QEMU incorrectly
#            raises #UD for these instructions in real mode. RTL correctly executes
#            them. Can't difftest divergent exception behavior.
# fpu_advanced: FPREM/FPREM1/FSCALE/FXTRACT/FRNDINT/FCMOVcc test has precision
#               differences. Basic FPU arithmetic works; advanced ops need tuning.
# fpu_transcend: Transcendental FPU ops (FSIN/FCOS/FPTAN/FPATAN/F2XM1/FYL2X/FYL2XP1)
#                have precision differences with QEMU. CORDIC implementation may
#                need more iterations for full IEEE-754 accuracy.
# verr_verw: VERR/VERW in real mode — RTL raises #UD (correct per Intel SDM),
#            QEMU silently executes. Test doesn't self-skip, so CPU hangs on #UD.

# --- 16-bit mode with 32-bit operands quirks ---
QUIRKS_TMPL_16_32 :=

# --- 32-bit mode quirks ---
QUIRKS_TMPL_32 := \
    fpu_advanced   \
    fpu_transcend
# fpu_advanced: See QUIRKS_TMPL_16 comment.
# fpu_transcend: See QUIRKS_TMPL_16 comment.

# --- 32-bit mode with 16-bit operands quirks ---
QUIRKS_TMPL_32_16 :=
