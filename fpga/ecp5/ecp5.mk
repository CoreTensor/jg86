# SPDX-FileCopyrightText: 2026 CoreTensor Inc.
# SPDX-License-Identifier: CERN-OHL-S-2.0
#
# jg86 FPGA targets for the Lattice ECP5-5G Evaluation Board.
# Extracted from g6 boards/ecp5/Makefile.inc.  Shared board files
# (constraints, common PLL wrappers, scripts) come from
# $(ECP5_BOARD) = rtl-build/boards/ecp5; this core's tops,
# firmware and PLLs live in $(ECP5) = fpga/ecp5.

ECP5 := fpga/ecp5
include $(RTL_BUILD_DIR)/mk/ecp5.mk

# jg86 (i686) CPU — BRAM boot, no SPI flash
# ---------------------------------------------------------------------------
# Source list: jg86 CPU + width converter + boot ROM only.
# Minimal: no crossbar, no soc_infra, no DRAM, no PCI.
JG86_ECP5_SRCS := $(COMMON_DIR)/rtl/safe_numeric_pkg.vhd $(COMMON_DIR)/rtl/axi4_pkg.vhd \
    $(JG86_PKGS) $(JG86_RTL) \
    rtl/axi4_width_32to128.vhd \
    $(ECP5)/jg86_boot_rom_synth.vhd \
    $(ECP5)/jg86_ecp5_top.vhd

JG86_ECP5_ABS := $(abspath $(JG86_ECP5_SRCS))

# Firmware to embed in jg86 boot ROM
JG86_BOOT_PROG ?= jg86_fpga_test_minimal

jg86-ecp5: $(ECP5)/jg86_ecp5_top.bit

# Build jg86 firmware binary (i686, 16-bit real mode)
# Pattern rule: jg86_%.bin matches jg86-prefixed assembly files
$(ECP5)/jg86_%.bin: $(ECP5)/jg86_%.S $(ECP5)/jg86_boot.ld
	cd $(ECP5) && ./gen_jg86_bin.sh jg86_$*.S jg86_$*.bin

# Generate jg86 boot ROM VHDL with embedded firmware binary
$(ECP5)/jg86_boot_rom_synth.vhd: $(ECP5)/$(JG86_BOOT_PROG).bin $(ECP5)/gen_boot_rom_synth.py
	python3 $(ECP5)/gen_boot_rom_synth.py $< $@ 4096

$(ECP5)/jg86_ecp5_top.json: $(JG86_ECP5_SRCS) $(ECP5)/jg86_pll_top.v
	cd $(ECP5) && $(ECP5_GHDL_PFX) yosys -m ghdl -p \
	  "ghdl --std=08 $(JG86_ECP5_ABS) -e jg86_ecp5_top; \
	   rename jg86_ecp5_top jg86_ecp5_core; \
	   read_verilog jg86_pll_top.v; \
	   hierarchy -top jg86_ecp5_top; \
	   $(call ECP5_DSP_FLOW,jg86_ecp5_top,,share -aggressive,) \
	   write_json jg86_ecp5_top.json"

$(ECP5)/jg86_ecp5_top.config: $(ECP5)/jg86_ecp5_top.json $(ECP5_BOARD)/ecp5_evn.lpf
	nextpnr-ecp5 $(ECP5_DEV) --package $(ECP5_PKG) \
	  --freq 15 \
	  --json $< --lpf $(ECP5_BOARD)/ecp5_evn.lpf --textcfg $@

$(ECP5)/jg86_ecp5_top.bit: $(ECP5)/jg86_ecp5_top.config
	ecppack $< $@

program-jg86-ecp5: $(ECP5)/jg86_ecp5_top.bit
	openFPGALoader -b $(ECP5_BRD) $<

docker-synth-jg86-ecp5:
	$(ECP5_DOCKER_RUN) make jg86-ecp5 $(ECP5_DOCKER_VARS) JG86_BOOT_PROG=$(JG86_BOOT_PROG)

# Convenience: build + program jg86 FPGA test
# Usage: make jg86-fpga-test JG86_BOOT_PROG=jg86_fpga_test_minimal
jg86-fpga-test:
	$(MAKE) docker-synth-jg86-ecp5 JG86_BOOT_PROG=$(JG86_BOOT_PROG)
	$(MAKE) program-jg86-ecp5
