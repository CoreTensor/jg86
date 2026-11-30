#!/usr/bin/env python3
# SPDX-FileCopyrightText: 2026 CoreTensor Inc.
# SPDX-License-Identifier: CERN-OHL-P-2.0
#
"""Generate a synthesis-friendly boot ROM VHDL file with embedded data.

Generates a boot_rom entity with ROM content embedded as VHDL signal
initializations.  Uses 8 separate 16-bit ROM arrays to force Yosys to
map each to a single x18 DP16KD BRAM.  This avoids a nextpnr-ecp5 0.6
bug where x36 BRAMs lose their INITVAL data in .bram_init sections.

Uses unconditional synchronous reads (standard BRAM inference pattern)
separated from the AXI protocol FSM.

Supports AXI burst reads (arlen >= 0) required by the I-cache line fill
path (arlen=1, 2 x 128-bit beats = 256-bit cache line).

Usage: gen_boot_rom_synth.py <input.bin> <output.vhd> [size_bytes]
  size_bytes defaults to 4096 (4KB = 256 x 128-bit words)
"""

import sys

NUM_SLICES = 8
SLICE_WIDTH = 16


def main():
    if len(sys.argv) < 3:
        print(f"Usage: {sys.argv[0]} <input.bin> <output.vhd> [size_bytes]",
              file=sys.stderr)
        sys.exit(1)

    in_path = sys.argv[1]
    out_path = sys.argv[2]
    size_bytes = int(sys.argv[3]) if len(sys.argv) > 3 else 4096

    with open(in_path, 'rb') as f:
        data = f.read()

    # Pad data to multiple of 16 bytes
    if len(data) % 16 != 0:
        data += b'\x00' * (16 - len(data) % 16)

    rom_words = size_bytes // 16
    addr_bits = (rom_words - 1).bit_length()

    with open(out_path, 'w') as f:
        w = f.write
        w("-- Auto-generated boot ROM with embedded data — DO NOT EDIT\n")
        w(f"-- Source: {in_path}, {len(data)} bytes from binary\n")
        w(f"-- ROM size: {size_bytes} bytes = {rom_words} x 128-bit words\n")
        w(f"-- Internal: {NUM_SLICES} x {SLICE_WIDTH}-bit arrays "
          f"(x18 BRAM inference)\n")
        w("--\n")
        w("-- Same entity interface as soc/rtl/boot_rom.vhd but with\n")
        w("-- hardcoded ROM data for synthesis (no file_open).\n")
        w("--\n")
        w("-- Architecture: unconditional synchronous BRAM reads (standard\n")
        w("-- inference pattern) + separate AXI protocol FSM with burst "
          "support.\n")
        w("\n")
        w("library ieee;\n")
        w("use ieee.std_logic_1164.all;\n")
        w("use ieee.numeric_std.all;\n")
        w("\nuse work.axi4_pkg.all;\n\n")
        w("entity boot_rom is\n")
        w("    generic (\n")
        w(f"        G_SIZE_BYTES : natural := {size_bytes};\n")
        w("        G_HEX_FILE   : string := \"\"  -- Ignored (data embedded)\n")
        w("    );\n")
        w("    port (\n")
        w("        clk   : in  std_logic;\n")
        w("        rst_n : in  std_logic;\n")
        w("        axi_in  : in  axi4_m2s_t;\n")
        w("        axi_out : out axi4_s2m_t\n")
        w("    );\n")
        w("end entity boot_rom;\n\n")
        w("architecture rtl of boot_rom is\n\n")
        w(f"    constant ROM_WORDS : natural := {rom_words};\n")
        w(f"    constant ADDR_BITS : natural := {addr_bits};\n\n")

        # Shared type for all slices
        w(f"    type rom_slice_t is array (0 to ROM_WORDS-1) of "
          f"std_logic_vector({SLICE_WIDTH - 1} downto 0);\n\n")

        # Generate 8 ROM slice signals with initialization data
        for s in range(NUM_SLICES):
            w(f"    signal rom_{s} : rom_slice_t := (\n")
            for i in range(rom_words):
                offset = i * 16 + s * 2  # 2 bytes per 16-bit slice
                if offset + 1 < len(data):
                    b0 = data[offset]      # LSB
                    b1 = data[offset + 1]  # MSB
                elif offset < len(data):
                    b0 = data[offset]
                    b1 = 0
                else:
                    b0 = 0
                    b1 = 0
                hex_str = f"{b1:02X}{b0:02X}"
                comma = ',' if i < rom_words - 1 else ' '
                w(f'        {i} => x"{hex_str}"{comma}\n')
            w("    );\n\n")

        # BRAM read registers
        w("    -- BRAM read port: unconditional synchronous read every "
          "cycle\n")
        w("    signal bram_addr : unsigned(ADDR_BITS-1 downto 0) := "
          "(others => '0');\n")
        w("    signal bram_rdata : std_logic_vector(127 downto 0) := "
          "(others => '0');\n")
        for s in range(NUM_SLICES):
            w(f"    signal bram_rd_{s} : std_logic_vector("
              f"{SLICE_WIDTH - 1} downto 0) := (others => '0');\n")
        w("\n")

        # AXI state machine signals
        w("    type rd_state_t is (RD_ST_IDLE, RD_ST_BRAM, RD_ST_RESP, "
          "RD_ST_WAIT);\n")
        w("    type wr_state_t is (WR_ST_IDLE, WR_ST_DATA, WR_ST_RESP);\n")
        w("    signal rd_state : rd_state_t := RD_ST_IDLE;\n")
        w("    signal wr_state : wr_state_t := WR_ST_IDLE;\n\n")
        w("    signal rd_id   : std_logic_vector(3 downto 0) := "
          "(others => '0');\n")
        w("    signal rd_len  : unsigned(7 downto 0) := (others => '0');\n")
        w("    signal rd_beat : unsigned(7 downto 0) := (others => '0');\n")
        w("    signal wr_id   : std_logic_vector(3 downto 0) := "
          "(others => '0');\n\n")
        w("begin\n\n")

        # 8 separate BRAM read processes for clean x18 inference
        w("    -----------------------------------------------"
          "-----------------------------\n")
        w("    -- BRAM: 8 x 16-bit unconditional synchronous reads\n")
        w("    -----------------------------------------------"
          "-----------------------------\n")
        for s in range(NUM_SLICES):
            w(f"    process(clk)\n")
            w(f"    begin\n")
            w(f"        if rising_edge(clk) then\n")
            w(f"            bram_rd_{s} <= rom_{s}"
              f"(to_integer(bram_addr));\n")
            w(f"        end if;\n")
            w(f"    end process;\n\n")

        # Concatenate slices into 128-bit read data
        w("    bram_rdata <= ")
        parts = [f"bram_rd_{s}" for s in range(NUM_SLICES - 1, -1, -1)]
        w(" & ".join(parts))
        w(";\n\n")

        # Read FSM with burst support (unchanged from original)
        w("    -----------------------------------------------"
          "-----------------------------\n")
        w("    -- AXI Read Channel FSM (with burst support for "
          "I-cache line fills)\n")
        w("    -----------------------------------------------"
          "-----------------------------\n")
        w("    process(clk)\n")
        w("    begin\n")
        w("        if rising_edge(clk) then\n")
        w("            if rst_n = '0' then\n")
        w("                rd_state <= RD_ST_IDLE;\n")
        w("                axi_out.arready <= '0';\n")
        w("                axi_out.rvalid <= '0';\n")
        w("                axi_out.rdata <= (others => '0');\n")
        w("                axi_out.rresp <= AXI_RESP_OKAY;\n")
        w("                axi_out.rlast <= '0';\n")
        w("                axi_out.rid <= (others => '0');\n")
        w("                bram_addr <= (others => '0');\n")
        w("                rd_len <= (others => '0');\n")
        w("                rd_beat <= (others => '0');\n")
        w("            else\n")
        w("                case rd_state is\n")
        w("                    when RD_ST_IDLE =>\n")
        w("                        axi_out.arready <= '1';\n")
        w("                        axi_out.rvalid <= '0';\n")
        w("                        if axi_in.arvalid = '1' and "
          "axi_out.arready = '1' then\n")
        w(f"                            bram_addr <= unsigned("
          f"axi_in.araddr(ADDR_BITS+3 downto 4));\n")
        w("                            rd_id <= axi_in.arid;\n")
        w("                            rd_len <= unsigned(axi_in.arlen);\n")
        w("                            rd_beat <= (others => '0');\n")
        w("                            axi_out.arready <= '0';\n")
        w("                            rd_state <= RD_ST_BRAM;\n")
        w("                        end if;\n\n")
        w("                    when RD_ST_BRAM =>\n")
        w("                        -- Wait 1 cycle: BRAM sync read in "
          "progress\n")
        w("                        rd_state <= RD_ST_RESP;\n\n")
        w("                    when RD_ST_RESP =>\n")
        w("                        -- bram_rdata now valid (2 cycles after "
          "bram_addr set)\n")
        w("                        axi_out.rdata <= bram_rdata;\n")
        w("                        axi_out.rid <= rd_id;\n")
        w("                        axi_out.rresp <= AXI_RESP_OKAY;\n")
        w("                        if rd_beat = rd_len then\n")
        w("                            axi_out.rlast <= '1';\n")
        w("                        else\n")
        w("                            axi_out.rlast <= '0';\n")
        w("                        end if;\n")
        w("                        axi_out.rvalid <= '1';\n")
        w("                        rd_state <= RD_ST_WAIT;\n\n")
        w("                    when RD_ST_WAIT =>\n")
        w("                        if axi_in.rready = '1' then\n")
        w("                            axi_out.rvalid <= '0';\n")
        w("                            if rd_beat = rd_len then\n")
        w("                                -- Burst complete\n")
        w("                                rd_state <= RD_ST_IDLE;\n")
        w("                            else\n")
        w("                                -- More beats: increment "
          "address, next BRAM read\n")
        w("                                bram_addr <= bram_addr + 1;\n")
        w("                                rd_beat <= rd_beat + 1;\n")
        w("                                rd_state <= RD_ST_BRAM;\n")
        w("                            end if;\n")
        w("                        end if;\n")
        w("                end case;\n")
        w("            end if;\n")
        w("        end if;\n")
        w("    end process;\n\n")

        # Write FSM (ROM is read-only, return SLVERR)
        w("    -----------------------------------------------"
          "-----------------------------\n")
        w("    -- AXI Write Channel FSM (ROM is read-only, return "
          "SLVERR)\n")
        w("    -----------------------------------------------"
          "-----------------------------\n")
        w("    process(clk)\n")
        w("    begin\n")
        w("        if rising_edge(clk) then\n")
        w("            if rst_n = '0' then\n")
        w("                wr_state <= WR_ST_IDLE;\n")
        w("                axi_out.awready <= '0';\n")
        w("                axi_out.wready <= '0';\n")
        w("                axi_out.bvalid <= '0';\n")
        w("                axi_out.bresp <= AXI_RESP_OKAY;\n")
        w("                axi_out.bid <= (others => '0');\n")
        w("            else\n")
        w("                case wr_state is\n")
        w("                    when WR_ST_IDLE =>\n")
        w("                        axi_out.awready <= '1';\n")
        w("                        axi_out.wready <= '0';\n")
        w("                        axi_out.bvalid <= '0';\n")
        w("                        if axi_in.awvalid = '1' and "
          "axi_out.awready = '1' then\n")
        w("                            wr_id <= axi_in.awid;\n")
        w("                            axi_out.awready <= '0';\n")
        w("                            axi_out.wready <= '1';\n")
        w("                            wr_state <= WR_ST_DATA;\n")
        w("                        end if;\n\n")
        w("                    when WR_ST_DATA =>\n")
        w("                        if axi_in.wvalid = '1' and "
          "axi_out.wready = '1' then\n")
        w("                            axi_out.wready <= '0';\n")
        w("                            wr_state <= WR_ST_RESP;\n")
        w("                        end if;\n\n")
        w("                    when WR_ST_RESP =>\n")
        w("                        axi_out.bid <= wr_id;\n")
        w("                        axi_out.bresp <= AXI_RESP_SLVERR;\n")
        w("                        axi_out.bvalid <= '1';\n")
        w("                        if axi_out.bvalid = '1' and "
          "axi_in.bready = '1' then\n")
        w("                            axi_out.bvalid <= '0';\n")
        w("                            wr_state <= WR_ST_IDLE;\n")
        w("                        end if;\n")
        w("                end case;\n")
        w("            end if;\n")
        w("        end if;\n")
        w("    end process;\n\n")

        w("end architecture rtl;\n")

    print(f"Generated {out_path}: {rom_words} x 128-bit words "
          f"({size_bytes} bytes ROM, {len(data)} bytes from binary, "
          f"{NUM_SLICES} x {SLICE_WIDTH}-bit BRAM slices)")


if __name__ == '__main__':
    main()
