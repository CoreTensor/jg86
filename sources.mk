# SPDX-FileCopyrightText: 2026 CoreTensor Inc.
# SPDX-License-Identifier: CERN-OHL-P-2.0
#
# jg86 CPU sources
ifndef JG86_SOURCES_MK
JG86_SOURCES_MK := 1
# Self-locating: paths below are relative to this file's directory,
# so an integration repo can include it from a submodule.
JG86_DIR := $(patsubst %/,%,$(dir $(lastword $(MAKEFILE_LIST))))

JG86_PKGS := $(JG86_DIR)/rtl/jg86_axi4_pkg.vhd \
             $(JG86_DIR)/rtl/pkg_types.vhd \
             $(JG86_DIR)/rtl/decode_pkg.vhd \
             $(JG86_DIR)/rtl/paging.vhd \
             $(JG86_DIR)/rtl/frontend_pkg.vhd \
             $(JG86_DIR)/rtl/cache_pkg.vhd \
             $(JG86_DIR)/rtl/fpu_ucode_pkg.vhd \
             $(JG86_DIR)/rtl/uop_pkg.vhd \
             $(JG86_DIR)/rtl/uop_rom_pkg.vhd

JG86_RTL := $(JG86_DIR)/rtl/regfile.vhd \
            $(JG86_DIR)/rtl/alu_arith.vhd \
            $(JG86_DIR)/rtl/alu_shift.vhd \
            $(JG86_DIR)/rtl/alu_logic.vhd \
            $(JG86_DIR)/rtl/alu.vhd \
            $(JG86_DIR)/rtl/microcode.vhd \
            $(JG86_DIR)/rtl/segfile.vhd \
            $(JG86_DIR)/rtl/control_regs.vhd \
            $(JG86_DIR)/rtl/debug_regs.vhd \
            $(JG86_DIR)/rtl/descriptor_regs.vhd \
            $(JG86_DIR)/rtl/decode_rom.vhd \
            $(JG86_DIR)/rtl/tlb.vhd \
            $(JG86_DIR)/rtl/tlb_fsm.vhd \
            $(JG86_DIR)/rtl/tlb_arbiter.vhd \
            $(JG86_DIR)/rtl/page_walker.vhd \
            $(JG86_DIR)/rtl/mmu.vhd \
            $(JG86_DIR)/rtl/exception_ctrl.vhd \
            $(JG86_DIR)/rtl/fpu.vhd \
            $(JG86_DIR)/rtl/fpu_alu.vhd \
            $(JG86_DIR)/rtl/fpu_addsub.vhd \
            $(JG86_DIR)/rtl/fpu_div.vhd \
            $(JG86_DIR)/rtl/fpu_sqrt.vhd \
            $(JG86_DIR)/rtl/fpu_mul.vhd \
            $(JG86_DIR)/rtl/mul.vhd \
            $(JG86_DIR)/rtl/div.vhd \
            $(JG86_DIR)/rtl/fpu_ucode_rom.vhd \
            $(JG86_DIR)/rtl/fpu_sequencer.vhd \
            $(JG86_DIR)/rtl/icache.vhd \
            $(JG86_DIR)/rtl/dcache.vhd \
            $(JG86_DIR)/rtl/write_buffer.vhd \
            $(JG86_DIR)/rtl/dcache_ctrl.vhd \
            $(JG86_DIR)/rtl/cache_arbiter.vhd \
            $(JG86_DIR)/rtl/ifetch_buffer.vhd \
            $(JG86_DIR)/rtl/fetch_ctrl.vhd \
            $(JG86_DIR)/rtl/decoded_fifo.vhd \
            $(JG86_DIR)/rtl/decoder.vhd \
            $(JG86_DIR)/rtl/mem_align.vhd \
            $(JG86_DIR)/rtl/mem_align_ctrl.vhd \
            $(JG86_DIR)/rtl/smc_detector.vhd \
            $(JG86_DIR)/rtl/uop_temp_rf.vhd \
            $(JG86_DIR)/rtl/uop_hazard.vhd \
            $(JG86_DIR)/rtl/uop_bypass.vhd \
            $(JG86_DIR)/rtl/fpu_pipe.vhd \
            $(JG86_DIR)/rtl/uop_mem_iface.vhd \
            $(JG86_DIR)/rtl/uop_pipeline.vhd \
            $(JG86_DIR)/rtl/uop_queue.vhd \
            $(JG86_DIR)/rtl/uop_rom.vhd \
            $(JG86_DIR)/rtl/uop_sequencer.vhd \
            $(JG86_DIR)/rtl/uop_core.vhd \
            $(JG86_DIR)/rtl/executor.vhd \
            $(JG86_DIR)/rtl/itlb_refill_ctrl.vhd \
            $(JG86_DIR)/rtl/cpu_core.vhd

JG86_SIM := $(JG86_DIR)/sim/tb_cpu.vhd

# 32-bit AXI (jg86_axi4_pkg) to 128-bit AXI (axi4_pkg) width converter used
# by the i686 SoC and the ECP5 top.  Formerly rtl/soc/axi4_width_32to128.vhd.
JG86_SOC_RTL := $(JG86_DIR)/rtl/axi4_width_32to128.vhd
endif
