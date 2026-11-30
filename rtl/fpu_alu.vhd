-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 FPU Arithmetic Logic Unit
-- VHDL-2008
--
-- Combinational FPU ALU for trivial single-cycle operations only.
-- ADD/SUB/CMP/FRNDINT are handled by fpu_addsub (3-stage pipelined).
-- MUL/DIV/SQRT are handled by fpu_mul/fpu_div/fpu_sqrt.
--
-- Active operations:
--   FPU_OP_ABS  - |A| (absolute value)
--   FPU_OP_NEG  - -A (change sign)
--   FPU_OP_XEXAM - Examine/classify value
-- All other cases: pass A through unchanged.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;

entity fpu_alu is
    port (
        -- Operation select
        op          : in  fpu_alu_op_t;

        -- Operands (80-bit extended precision)
        a           : in  fpu_reg_t;            -- First operand
        b           : in  fpu_reg_t;            -- Second operand (ignored for unary ops)

        -- Rounding mode (from FPU control word bits 10-11)
        rmode       : in  std_logic_vector(1 downto 0);

        -- Result
        result      : out fpu_alu_result_t
    );
end entity fpu_alu;

architecture rtl of fpu_alu is
begin

    ---------------------------------------------------------------------------
    -- Combinational Process: Dispatch to ext80 functions
    ---------------------------------------------------------------------------
    process(all)
        variable res : fpu_alu_result_t;
    begin
        -- Default outputs: pass-through
        res.value     := a;
        res.flags     := FPU_EXC_NONE;
        res.c3        := '0';
        res.c2        := '0';
        res.c1        := '0';
        res.c0        := '0';
        res.unordered := '0';

        case op is
            when FPU_OP_ABS =>
                res.value := ext80_abs(a);

            when FPU_OP_NEG =>
                res.value := ext80_negate(a);

            when FPU_OP_XEXAM =>
                res.c1 := a(79);
                case ext80_classify(ext80_unpack(a)) is
                    when EXT80_UNSUPPORTED =>
                        res.c3 := '0'; res.c2 := '0'; res.c0 := '0';
                    when EXT80_SNAN | EXT80_QNAN =>
                        res.c3 := '0'; res.c2 := '0'; res.c0 := '1';
                    when EXT80_NORMAL =>
                        res.c3 := '0'; res.c2 := '1'; res.c0 := '0';
                    when EXT80_INFINITY =>
                        res.c3 := '0'; res.c2 := '1'; res.c0 := '1';
                    when EXT80_ZERO =>
                        res.c3 := '1'; res.c2 := '0'; res.c0 := '0';
                    when EXT80_DENORMAL =>
                        res.c3 := '1'; res.c2 := '1'; res.c0 := '0';
                    when others =>
                        res.c3 := '0'; res.c2 := '0'; res.c0 := '0';
                end case;

            when others =>
                -- All other ops (ADD/SUB/CMP/MUL/DIV/SQRT/FRNDINT etc.)
                -- are handled by dedicated pipelined units or sequencer.
                -- Pass-through: res.value := a (already set by default)
                null;

        end case;

        result <= res;
    end process;

end architecture rtl;
