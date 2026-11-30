-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 Debug Registers (DR0-DR3, DR6, DR7)
-- VHDL-2008
--
-- Implements the x86 debug registers for hardware breakpoints.
-- DR0-DR3: Linear breakpoint addresses
-- DR6: Debug status register (read-only bits set by CPU on #DB)
-- DR7: Debug control register (enables and conditions)
-- DR4/DR5: Aliases to DR6/DR7 (or #UD if CR4.DE=1, handled in executor)

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;

entity debug_regs is
    port (
        clk         : in  std_logic;
        rst         : in  std_logic;

        -- Read port (asynchronous)
        rd_addr     : in  dr_addr_t;
        rd_data     : out word_t;

        -- Write port (synchronous)
        wr_en       : in  std_logic;
        wr_addr     : in  dr_addr_t;
        wr_data     : in  word_t;

        -- Direct outputs for breakpoint logic
        dr0_out     : out word_t;
        dr1_out     : out word_t;
        dr2_out     : out word_t;
        dr3_out     : out word_t;
        dr6_out     : out word_t;
        dr7_out     : out word_t;

        -- Breakpoint enable signals (decoded from DR7)
        bp0_en      : out std_logic;  -- L0 or G0
        bp1_en      : out std_logic;
        bp2_en      : out std_logic;
        bp3_en      : out std_logic;

        -- R/W and LEN fields for each BP (for address comparators)
        bp0_rw      : out std_logic_vector(1 downto 0);
        bp1_rw      : out std_logic_vector(1 downto 0);
        bp2_rw      : out std_logic_vector(1 downto 0);
        bp3_rw      : out std_logic_vector(1 downto 0);
        bp0_len     : out std_logic_vector(1 downto 0);
        bp1_len     : out std_logic_vector(1 downto 0);
        bp2_len     : out std_logic_vector(1 downto 0);
        bp3_len     : out std_logic_vector(1 downto 0);

        -- DR6 update port (from breakpoint checker on #DB)
        dr6_set_en   : in  std_logic;
        dr6_set_mask : in  std_logic_vector(3 downto 0);  -- B0-B3 bits to set
        dr6_set_bs   : in  std_logic := '0';              -- Set DR6.BS (single-step)

        -- Breakpoint comparison inputs
        check_eip       : in  word_t := (others => '0');  -- Current EIP for instruction BP
        check_eip_valid : in  std_logic := '0';           -- EIP check active
        check_addr      : in  word_t := (others => '0');  -- Memory address for data BP
        check_addr_rw   : in  std_logic := '0';           -- '0'=read, '1'=write
        check_addr_valid: in  std_logic := '0';           -- Address check active

        -- Breakpoint match outputs (directly used by exception logic)
        bp_instr_match  : out std_logic;                  -- Instruction BP hit
        bp_data_match   : out std_logic;                  -- Data BP hit
        bp_match_mask   : out std_logic_vector(3 downto 0) -- Which BP(s) matched
    );
end entity debug_regs;

architecture rtl of debug_regs is

    -- Debug registers
    signal dr0_r : word_t := (others => '0');
    signal dr1_r : word_t := (others => '0');
    signal dr2_r : word_t := (others => '0');
    signal dr3_r : word_t := (others => '0');
    signal dr6_r : word_t := DR6_RESET;
    signal dr7_r : word_t := DR7_RESET;

begin

    ---------------------------------------------------------------------------
    -- Synchronous Write Process
    ---------------------------------------------------------------------------
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                dr0_r <= (others => '0');
                dr1_r <= (others => '0');
                dr2_r <= (others => '0');
                dr3_r <= (others => '0');
                dr6_r <= DR6_RESET;
                dr7_r <= DR7_RESET;
            else
                -- DR6 update from breakpoint checker (set B0-B3 bits)
                if dr6_set_en = '1' then
                    dr6_r(DR6_B0) <= dr6_r(DR6_B0) or dr6_set_mask(0);
                    dr6_r(DR6_B1) <= dr6_r(DR6_B1) or dr6_set_mask(1);
                    dr6_r(DR6_B2) <= dr6_r(DR6_B2) or dr6_set_mask(2);
                    dr6_r(DR6_B3) <= dr6_r(DR6_B3) or dr6_set_mask(3);
                end if;

                -- DR6.BS (single-step) set from executor on TF trap
                if dr6_set_bs = '1' then
                    dr6_r(DR6_BS) <= '1';
                end if;

                -- Software write
                if wr_en = '1' then
                    case wr_addr is
                        when DR_0 =>
                            dr0_r <= wr_data;

                        when DR_1 =>
                            dr1_r <= wr_data;

                        when DR_2 =>
                            dr2_r <= wr_data;

                        when DR_3 =>
                            dr3_r <= wr_data;

                        when DR_6 | "100" =>  -- DR6 or DR4 (alias)
                            -- DR6: Store source value, force reserved bits
                            dr6_r <= wr_data;
                            dr6_r(31 downto 16) <= (others => '1');  -- Reserved, must be 1
                            dr6_r(11 downto 4) <= (others => '1');   -- Reserved, must be 1
                            dr6_r(12) <= '0';                        -- Reserved, must be 0

                        when DR_7 | "101" =>  -- DR7 or DR5 (alias)
                            -- DR7: Some bits are reserved (bit 10 must be 1)
                            dr7_r <= wr_data;
                            dr7_r(10) <= '1';  -- Reserved, must be 1

                        when others =>
                            null;
                    end case;
                end if;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Asynchronous Read Port
    ---------------------------------------------------------------------------
    process(all)
    begin
        case rd_addr is
            when DR_0         => rd_data <= dr0_r;
            when DR_1         => rd_data <= dr1_r;
            when DR_2         => rd_data <= dr2_r;
            when DR_3         => rd_data <= dr3_r;
            when DR_6 | "100" => rd_data <= dr6_r;  -- DR6 or DR4 alias
            when DR_7 | "101" => rd_data <= dr7_r;  -- DR7 or DR5 alias
            when others       => rd_data <= (others => '0');
        end case;
    end process;

    ---------------------------------------------------------------------------
    -- Direct Outputs
    ---------------------------------------------------------------------------
    dr0_out <= dr0_r;
    dr1_out <= dr1_r;
    dr2_out <= dr2_r;
    dr3_out <= dr3_r;
    dr6_out <= dr6_r;
    dr7_out <= dr7_r;

    -- Decode breakpoint enables from DR7
    bp0_en <= dr7_r(DR7_L0) or dr7_r(DR7_G0);
    bp1_en <= dr7_r(DR7_L1) or dr7_r(DR7_G1);
    bp2_en <= dr7_r(DR7_L2) or dr7_r(DR7_G2);
    bp3_en <= dr7_r(DR7_L3) or dr7_r(DR7_G3);

    -- Decode R/W and LEN fields
    -- DR7 layout: bits 16-17 = R/W0, 18-19 = LEN0, 20-21 = R/W1, etc.
    bp0_rw  <= dr7_r(17 downto 16);
    bp0_len <= dr7_r(19 downto 18);
    bp1_rw  <= dr7_r(21 downto 20);
    bp1_len <= dr7_r(23 downto 22);
    bp2_rw  <= dr7_r(25 downto 24);
    bp2_len <= dr7_r(27 downto 26);
    bp3_rw  <= dr7_r(29 downto 28);
    bp3_len <= dr7_r(31 downto 30);

    ---------------------------------------------------------------------------
    -- Breakpoint Comparison Logic (Combinational)
    ---------------------------------------------------------------------------
    -- Instruction breakpoints: R/W=00 (execution)
    -- Data breakpoints: R/W=01 (write only), R/W=11 (read/write)
    -- Note: R/W=10 is I/O breakpoint (not implemented, treated as disabled)
    ---------------------------------------------------------------------------
    bp_compare: process(all)
        variable bp0_en_v, bp1_en_v, bp2_en_v, bp3_en_v : std_logic;
        variable bp0_rw_v, bp1_rw_v, bp2_rw_v, bp3_rw_v : std_logic_vector(1 downto 0);
        variable bp0_len_v, bp1_len_v, bp2_len_v, bp3_len_v : std_logic_vector(1 downto 0);
        variable bp0_instr, bp1_instr, bp2_instr, bp3_instr : std_logic;
        variable bp0_data, bp1_data, bp2_data, bp3_data : std_logic;
        variable len0, len1, len2, len3 : unsigned(3 downto 0);
        variable end0, end1, end2, end3 : unsigned(31 downto 0);
        variable addr_u : unsigned(31 downto 0);
    begin
        -- Decode enables
        bp0_en_v := dr7_r(DR7_L0) or dr7_r(DR7_G0);
        bp1_en_v := dr7_r(DR7_L1) or dr7_r(DR7_G1);
        bp2_en_v := dr7_r(DR7_L2) or dr7_r(DR7_G2);
        bp3_en_v := dr7_r(DR7_L3) or dr7_r(DR7_G3);

        -- Decode R/W fields
        bp0_rw_v := dr7_r(17 downto 16);
        bp1_rw_v := dr7_r(21 downto 20);
        bp2_rw_v := dr7_r(25 downto 24);
        bp3_rw_v := dr7_r(29 downto 28);
        bp0_len_v := dr7_r(19 downto 18);
        bp1_len_v := dr7_r(23 downto 22);
        bp2_len_v := dr7_r(27 downto 26);
        bp3_len_v := dr7_r(31 downto 30);

        -- Decode LEN to byte count (Intel encoding): 00=1, 01=2, 10=8, 11=4
        case bp0_len_v is
            when "00" => len0 := "0001";
            when "01" => len0 := "0010";
            when "10" => len0 := "1000";
            when others => len0 := "0100";
        end case;
        case bp1_len_v is
            when "00" => len1 := "0001";
            when "01" => len1 := "0010";
            when "10" => len1 := "1000";
            when others => len1 := "0100";
        end case;
        case bp2_len_v is
            when "00" => len2 := "0001";
            when "01" => len2 := "0010";
            when "10" => len2 := "1000";
            when others => len2 := "0100";
        end case;
        case bp3_len_v is
            when "00" => len3 := "0001";
            when "01" => len3 := "0010";
            when "10" => len3 := "1000";
            when others => len3 := "0100";
        end case;

        addr_u := unsigned(check_addr);
        end0 := unsigned(dr0_r) + resize(len0, 32) - 1;
        end1 := unsigned(dr1_r) + resize(len1, 32) - 1;
        end2 := unsigned(dr2_r) + resize(len2, 32) - 1;
        end3 := unsigned(dr3_r) + resize(len3, 32) - 1;

        -- Instruction breakpoint matches (R/W=00 execution, exact address match)
        bp0_instr := '1' when bp0_en_v = '1' and bp0_rw_v = "00" and
                              check_eip = dr0_r and check_eip_valid = '1' else '0';
        bp1_instr := '1' when bp1_en_v = '1' and bp1_rw_v = "00" and
                              check_eip = dr1_r and check_eip_valid = '1' else '0';
        bp2_instr := '1' when bp2_en_v = '1' and bp2_rw_v = "00" and
                              check_eip = dr2_r and check_eip_valid = '1' else '0';
        bp3_instr := '1' when bp3_en_v = '1' and bp3_rw_v = "00" and
                              check_eip = dr3_r and check_eip_valid = '1' else '0';

        -- Data breakpoint matches (R/W=01 write, R/W=11 read/write)
        -- LEN field determines address range (simplified: exact match for now)
        bp0_data := '1' when bp0_en_v = '1' and check_addr_valid = '1' and
                             (addr_u >= unsigned(dr0_r) and addr_u <= end0) and
                             ((bp0_rw_v = "01" and check_addr_rw = '1') or
                              (bp0_rw_v = "11")) else '0';
        bp1_data := '1' when bp1_en_v = '1' and check_addr_valid = '1' and
                             (addr_u >= unsigned(dr1_r) and addr_u <= end1) and
                             ((bp1_rw_v = "01" and check_addr_rw = '1') or
                              (bp1_rw_v = "11")) else '0';
        bp2_data := '1' when bp2_en_v = '1' and check_addr_valid = '1' and
                             (addr_u >= unsigned(dr2_r) and addr_u <= end2) and
                             ((bp2_rw_v = "01" and check_addr_rw = '1') or
                              (bp2_rw_v = "11")) else '0';
        bp3_data := '1' when bp3_en_v = '1' and check_addr_valid = '1' and
                             (addr_u >= unsigned(dr3_r) and addr_u <= end3) and
                             ((bp3_rw_v = "01" and check_addr_rw = '1') or
                              (bp3_rw_v = "11")) else '0';

        -- Output match signals
        bp_instr_match <= bp0_instr or bp1_instr or bp2_instr or bp3_instr;
        bp_data_match  <= bp0_data or bp1_data or bp2_data or bp3_data;

        -- Output mask (which breakpoints matched)
        if bp0_instr = '1' or bp1_instr = '1' or bp2_instr = '1' or bp3_instr = '1' then
            bp_match_mask <= bp3_instr & bp2_instr & bp1_instr & bp0_instr;
        else
            bp_match_mask <= bp3_data & bp2_data & bp1_data & bp0_data;
        end if;
    end process bp_compare;

end architecture rtl;
