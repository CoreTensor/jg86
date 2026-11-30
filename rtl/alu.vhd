-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 CPU Arithmetic Logic Unit (wrapper)
-- VHDL-2008
-- Instantiates alu_arith, alu_shift, alu_logic sub-entities
-- Performs output mux + ZF/SF/PF computation

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;

entity alu is
    port (
        op          : in  alu_op_t;
        a           : in  word_t;          -- Operand A (or low dividend for DIV)
        b           : in  word_t;          -- Operand B (or divisor for DIV)
        dividend_hi : in  word_t;          -- High 32 bits of dividend for DIV/IDIV
        cf_in       : in  std_logic;       -- Carry flag input (for ADC, SBB, RCL, RCR)
        op_size     : in  std_logic_vector(1 downto 0);  -- 00=8-bit, 01=16-bit, 10=32-bit

        result      : out word_t;          -- Result (or quotient for DIV)
        result_hi   : out word_t;          -- High result (MUL) or remainder (DIV)
        cf_out      : out std_logic;       -- Carry flag
        zf_out      : out std_logic;       -- Zero flag
        sf_out      : out std_logic;       -- Sign flag
        of_out      : out std_logic;       -- Overflow flag
        pf_out      : out std_logic;       -- Parity flag (low byte)
        af_out      : out std_logic        -- Auxiliary flag (carry from bit 3)
    );
end entity alu;

architecture rtl of alu is

    -- Sub-entity output signals
    signal arith_result : word_t := (others => '0');
    signal arith_cf     : std_logic := '0';
    signal arith_of     : std_logic := '0';
    signal arith_af     : std_logic := '0';

    signal shift_result : word_t := (others => '0');
    signal shift_cf     : std_logic := '0';
    signal shift_of     : std_logic := '0';

    signal logic_result        : word_t := (others => '0');
    signal logic_result_hi     : word_t := (others => '0');
    signal logic_cf            : std_logic := '0';
    signal logic_of            : std_logic := '0';
    signal logic_zf_override   : std_logic := '0';
    signal logic_zf_override_en : std_logic := '0';

    -- Category classification
    signal is_arith : std_logic := '0';
    signal is_shift : std_logic := '0';

    -- Muxed outputs
    signal res     : word_t := (others => '0');
    signal cf      : std_logic := '0';
    signal of_flag : std_logic := '0';

begin

    ---------------------------------------------------------------------------
    -- Sub-entity Instantiations
    ---------------------------------------------------------------------------
    u_arith : entity work.alu_arith
        port map (
            op      => op,
            a       => a,
            b       => b,
            cf_in   => cf_in,
            op_size => op_size,
            result  => arith_result,
            cf_out  => arith_cf,
            of_out  => arith_of,
            af_out  => arith_af
        );

    u_shift : entity work.alu_shift
        port map (
            op          => op,
            a           => a,
            b           => b,
            dividend_hi => dividend_hi,
            cf_in       => cf_in,
            op_size     => op_size,
            result      => shift_result,
            cf_out      => shift_cf,
            of_out      => shift_of
        );

    u_logic : entity work.alu_logic
        port map (
            op             => op,
            a              => a,
            b              => b,
            cf_in          => cf_in,
            op_size        => op_size,
            result         => logic_result,
            result_hi      => logic_result_hi,
            cf_out         => logic_cf,
            of_out         => logic_of,
            zf_override    => logic_zf_override,
            zf_override_en => logic_zf_override_en
        );

    ---------------------------------------------------------------------------
    -- Category Classification
    ---------------------------------------------------------------------------
    is_arith <= '1' when op = ALU_NOP or op = ALU_ADD or op = ALU_ADC or
                         op = ALU_SUB or op = ALU_SBB or op = ALU_CMP or
                         op = ALU_NEG or op = ALU_INC or op = ALU_DEC
                    else '0';

    is_shift <= '1' when op = ALU_SHL or op = ALU_SHR or op = ALU_SAR or
                         op = ALU_ROL or op = ALU_ROR or op = ALU_RCL or
                         op = ALU_RCR or op = ALU_SHLD or op = ALU_SHRD
                    else '0';

    ---------------------------------------------------------------------------
    -- Output Mux
    ---------------------------------------------------------------------------
    res <= arith_result when is_arith = '1' else
           shift_result when is_shift = '1' else
           logic_result;

    cf <= arith_cf when is_arith = '1' else
          shift_cf when is_shift = '1' else
          logic_cf;

    of_flag <= arith_of when is_arith = '1' else
               shift_of when is_shift = '1' else
               logic_of;

    ---------------------------------------------------------------------------
    -- Flag Computation
    ---------------------------------------------------------------------------

    -- ZF: Zero flag (with BSF/BSR override from logic sub-entity)
    zf_out <= logic_zf_override when logic_zf_override_en = '1' else
              '1' when op_size = "00" and res(7 downto 0) = x"00" else
              '1' when op_size = "01" and res(15 downto 0) = x"0000" else
              '1' when (op_size = "10" or op_size = "11") and res = x"00000000" else
              '0';

    -- SF: Sign flag (MSB of result based on operand size)
    sf_out <= res(7)  when op_size = "00" else
              res(15) when op_size = "01" else
              res(31);

    -- PF: Parity flag (always from low byte per x86 spec)
    pf_out <= parity(res(7 downto 0));

    -- AF: Only from arith sub-entity (undefined for shift/logic ops)
    af_out <= arith_af when is_arith = '1' else '0';

    ---------------------------------------------------------------------------
    -- Output Assignments
    ---------------------------------------------------------------------------
    result    <= res;
    result_hi <= logic_result_hi;
    cf_out    <= cf;
    of_out    <= of_flag;

end architecture rtl;
