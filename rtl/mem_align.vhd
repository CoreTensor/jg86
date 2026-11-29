-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 Memory Alignment Unit
-- VHDL-2008
--
-- Handles byte lane steering for writes and byte extraction for reads.
-- Supports sub-word (byte/word) memory operations at any address alignment.
--
-- x86 allows unaligned memory access without faulting; this unit implements
-- the byte-lane manipulation required for correct data placement.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

entity mem_align is
    generic (
        G_DATA_WIDTH     : natural := 32;
        G_ENABLE_ASSERTS : boolean := true
    );
    port (
        -- Operand size: "00"=byte, "01"=word, "10"=dword
        op_size         : in  std_logic_vector(1 downto 0);

        -- Address offset within word (bits [1:0] of address)
        addr_offset     : in  std_logic_vector(1 downto 0);

        -- Write path: steer data and generate strobes
        wr_data_in      : in  std_logic_vector(G_DATA_WIDTH-1 downto 0);
        wr_data_out     : out std_logic_vector(G_DATA_WIDTH-1 downto 0);
        wr_strb_out     : out std_logic_vector(G_DATA_WIDTH/8-1 downto 0);

        -- Read path: extract and right-justify data
        rd_data_in      : in  std_logic_vector(G_DATA_WIDTH-1 downto 0);
        rd_data_out     : out std_logic_vector(G_DATA_WIDTH-1 downto 0)
    );
end entity mem_align;

architecture rtl of mem_align is
begin

    ---------------------------------------------------------------------------
    -- Write Steering Logic
    -- Replicate source byte/word to all lanes, generate appropriate strobes
    ---------------------------------------------------------------------------
    process(all)
    begin
        case op_size is
            when "00" =>  -- Byte: replicate low byte to all 4 lanes
                wr_data_out <= wr_data_in(7 downto 0) & wr_data_in(7 downto 0) &
                               wr_data_in(7 downto 0) & wr_data_in(7 downto 0);
                case addr_offset is
                    when "00"   => wr_strb_out <= "0001";
                    when "01"   => wr_strb_out <= "0010";
                    when "10"   => wr_strb_out <= "0100";
                    when others => wr_strb_out <= "1000";
                end case;

            when "01" =>  -- Word: replicate low word to both halves
                wr_data_out <= wr_data_in(15 downto 0) & wr_data_in(15 downto 0);
                case addr_offset(1) is
                    when '0'    => wr_strb_out <= "0011";
                    when others => wr_strb_out <= "1100";
                end case;

            when others =>  -- Dword: pass through
                wr_data_out <= wr_data_in;
                wr_strb_out <= "1111";
        end case;
    end process;

    ---------------------------------------------------------------------------
    -- Read Extraction Logic
    -- Extract and right-justify based on address offset and size
    ---------------------------------------------------------------------------
    process(all)
    begin
        case op_size is
            when "00" =>  -- Byte: extract addressed byte, zero-extend
                case addr_offset is
                    when "00"   => rd_data_out <= x"000000" & rd_data_in(7 downto 0);
                    when "01"   => rd_data_out <= x"000000" & rd_data_in(15 downto 8);
                    when "10"   => rd_data_out <= x"000000" & rd_data_in(23 downto 16);
                    when others => rd_data_out <= x"000000" & rd_data_in(31 downto 24);
                end case;

            when "01" =>  -- Word: extract 2 bytes starting at addr_offset
                case addr_offset is
                    when "00"   => rd_data_out <= x"0000" & rd_data_in(15 downto 0);
                    when "01"   => rd_data_out <= x"0000" & rd_data_in(23 downto 8);
                    when "10"   => rd_data_out <= x"0000" & rd_data_in(31 downto 16);
                    when others => rd_data_out <= x"0000" & rd_data_in(15 downto 0);
                    -- "11" handled by split path: data already right-justified
                end case;

            when others =>  -- Dword: pass through
                rd_data_out <= rd_data_in;
        end case;
    end process;

    ---------------------------------------------------------------------------
    -- Assertions (simulation only)
    ---------------------------------------------------------------------------
    -- synthesis translate_off
    gen_asserts: if G_ENABLE_ASSERTS generate
        -- Word access at odd address (misaligned but allowed in x86)
        process(op_size, addr_offset)
        begin
            if op_size = "01" and addr_offset(0) = '1' then
                report "mem_align: unaligned word access (odd address)"
                    severity warning;
            end if;
            if op_size = "10" and addr_offset /= "00" then
                report "mem_align: unaligned dword access"
                    severity warning;
            end if;
        end process;
    end generate;
    -- synthesis translate_on

end architecture rtl;
