-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- G6 jg86 Registered Integer Multiply Unit
-- VHDL-2008
-- Replaces combinational ALU_MUL/ALU_IMUL with registered multiplier
-- for DSP inference on ECP5.
-- 1-stall-cycle: IDLE -> COMPUTING (result available combinationally).
-- Handles all x86 operand sizes (8/16/32-bit).

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;

entity jg86_mul is
    port (
        clk       : in  std_logic;
        rst       : in  std_logic;
        start     : in  std_logic;

        is_signed : in  std_logic;          -- '1' for IMUL, '0' for MUL
        op_size   : in  std_logic_vector(1 downto 0);  -- 00=8, 01=16, 10=32
        a         : in  word_t;             -- Operand A (pre-masked by caller)
        b         : in  word_t;             -- Operand B (pre-masked by caller)

        result_lo : out word_t;             -- Low 32 bits of product
        result_hi : out word_t;             -- High 32 bits of product
        done      : out std_logic;
        busy      : out std_logic
    );
end entity jg86_mul;

architecture rtl of jg86_mul is

    type state_t is (IDLE, COMPUTING);
    signal state : state_t := IDLE;

    -- Registered operands: 33-bit signed (sign/zero extend based on is_signed)
    signal a_ext_reg : signed(32 downto 0) := (others => '0');
    signal b_ext_reg : signed(32 downto 0) := (others => '0');
    signal op_size_r : std_logic_vector(1 downto 0) := "00";

    -- Product: 33 * 33 = 66 bits
    signal prod : signed(65 downto 0) := (others => '0');

begin

    -- Combinational multiply from registered operands (DSP inference)
    prod <= a_ext_reg * b_ext_reg;

    -- Result output: always full 64-bit product split into lo/hi
    result_lo <= std_logic_vector(prod(31 downto 0));
    result_hi <= std_logic_vector(prod(63 downto 32));

    -- Done: high for 1 cycle when result is available
    done <= '1' when state = COMPUTING else '0';

    -- Busy: 1 cycle during IDLE+start
    busy <= start when state = IDLE else '0';

    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                state <= IDLE;
                a_ext_reg <= (others => '0');
                b_ext_reg <= (others => '0');
                op_size_r <= "00";
            else
                case state is
                    when IDLE =>
                        if start = '1' then
                            op_size_r <= op_size;
                            -- Latch operands with sign conditioning
                            if is_signed = '1' then
                                -- Signed: sign-extend based on op_size
                                case op_size is
                                    when "00" =>  -- 8-bit
                                        a_ext_reg <= resize(signed(a(7 downto 0)), 33);
                                        b_ext_reg <= resize(signed(b(7 downto 0)), 33);
                                    when "01" =>  -- 16-bit
                                        a_ext_reg <= resize(signed(a(15 downto 0)), 33);
                                        b_ext_reg <= resize(signed(b(15 downto 0)), 33);
                                    when others =>  -- 32-bit
                                        a_ext_reg <= resize(signed(a), 33);
                                        b_ext_reg <= resize(signed(b), 33);
                                end case;
                            else
                                -- Unsigned: zero-extend
                                case op_size is
                                    when "00" =>  -- 8-bit
                                        a_ext_reg <= signed('0' & resize(unsigned(a(7 downto 0)), 32));
                                        b_ext_reg <= signed('0' & resize(unsigned(b(7 downto 0)), 32));
                                    when "01" =>  -- 16-bit
                                        a_ext_reg <= signed('0' & resize(unsigned(a(15 downto 0)), 32));
                                        b_ext_reg <= signed('0' & resize(unsigned(b(15 downto 0)), 32));
                                    when others =>  -- 32-bit
                                        a_ext_reg <= signed('0' & unsigned(a));
                                        b_ext_reg <= signed('0' & unsigned(b));
                                end case;
                            end if;
                            state <= COMPUTING;
                        end if;

                    when COMPUTING =>
                        -- Result available combinationally; advance
                        state <= IDLE;
                end case;
            end if;
        end if;
    end process;

end architecture rtl;
