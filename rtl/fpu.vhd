-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 x87 FPU (Minimal for Linux)
-- VHDL-2008
--
-- Implements minimal x87 FPU state for Linux context switching:
--   - 8×80-bit register stack (ST0-ST7)
--   - 3-bit TOP pointer
--   - Control Word (CW), Status Word (SW), Tag Word (TW)
--   - FNINIT, FNSAVE/FRSTOR support
--
-- Full x87 FPU: arithmetic, transcendentals (CORDIC), BCD, all addressing modes.
-- This module handles FPU state management (register stack, control/status words).
--
-- Interface uses fpu_cmd_t and fpu_resp_t record types for clean modularity.

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;

entity fpu is
    port (
        clk  : in  std_logic;
        rst  : in  std_logic;

        -- Command interface (from executor)
        cmd  : in  fpu_cmd_t;

        -- Response interface (to executor)
        resp : out fpu_resp_t
    );
end entity fpu;

architecture rtl of fpu is

    ---------------------------------------------------------------------------
    -- Local Types
    ---------------------------------------------------------------------------
    type fpu_regfile_t is array(0 to 7) of fpu_reg_t;

    ---------------------------------------------------------------------------
    -- FPU State Registers
    ---------------------------------------------------------------------------
    signal regs_r   : fpu_regfile_t := (others => FPU_REG_RESET);
    signal cw_r     : fpu_cw_t := FPU_CW_RESET;
    signal sw_r     : fpu_sw_t := FPU_SW_RESET;
    signal tw_r     : fpu_tw_t := FPU_TW_RESET;
    signal top_r    : unsigned(2 downto 0) := "000";

    ---------------------------------------------------------------------------
    -- Internal Signals
    ---------------------------------------------------------------------------
    signal accessed_r : std_logic := '0';  -- Track if FPU was accessed this cycle

begin

    ---------------------------------------------------------------------------
    -- Synchronous Process
    ---------------------------------------------------------------------------
    process(clk)
    begin
        if rising_edge(clk) then
            -- Clear accessed flag each cycle (set below if any write occurs)
            accessed_r <= '0';

            if rst = '1' then
                -- Hardware reset
                regs_r <= (others => FPU_REG_RESET);
                cw_r   <= FPU_CW_RESET;
                sw_r   <= FPU_SW_RESET;
                tw_r   <= FPU_TW_RESET;
                top_r  <= "000";

            elsif cmd.init = '1' then
                -- FNINIT: Reset FPU to initial state
                -- Note: Does not affect data registers, only control state
                cw_r  <= FPU_CW_RESET;
                sw_r  <= FPU_SW_RESET;
                tw_r  <= FPU_TW_RESET;
                top_r <= "000";
                accessed_r <= '1';

            else
                -- Normal operation updates

                -- Direct register write (for FLD, FRSTOR)
                if cmd.reg_wr_en = '1' then
                    regs_r(safe_to_nat(unsigned(cmd.reg_wr_idx))) <= cmd.reg_wr_data;
                    accessed_r <= '1';
                    -- synthesis translate_off
                    report "FPU: reg[" & integer'image(safe_to_nat(unsigned(cmd.reg_wr_idx))) &
                           "] write data=" & to_hstring(cmd.reg_wr_data);
                    -- synthesis translate_on
                end if;

                -- Control word write (for FLDCW or FRSTOR)
                if cmd.cw_wr_en = '1' then
                    cw_r <= cmd.cw_wr_data;
                    accessed_r <= '1';
                    -- synthesis translate_off
                    report "FPU: CW write data=" & to_hstring(cmd.cw_wr_data);
                    -- synthesis translate_on
                end if;

                -- Status word write (for FRSTOR)
                if cmd.sw_wr_en = '1' then
                    sw_r <= cmd.sw_wr_data;
                    accessed_r <= '1';
                end if;

                -- Tag word write (for FRSTOR)
                if cmd.tw_wr_en = '1' then
                    tw_r <= cmd.tw_wr_data;
                    accessed_r <= '1';
                end if;

                -- Direct TOP write (for FRSTOR, FLD push, FSTP pop)
                if cmd.top_wr_en = '1' then
                    top_r <= unsigned(cmd.top_wr_data);
                    accessed_r <= '1';
                end if;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Read Outputs (asynchronous/combinational)
    ---------------------------------------------------------------------------
    -- Dedicated ST(0) and ST(1) outputs - always available
    resp.st0_data <= regs_r(safe_to_nat(top_r));
    resp.st1_data <= regs_r(safe_to_nat(top_r + 1));

    -- Indexed register read (for ST(i) access via modrm)
    resp.reg_rd_data <= regs_r(safe_to_nat(unsigned(cmd.reg_rd_idx)));

    -- TOP pointer
    resp.top <= std_logic_vector(top_r);

    -- Control/Status/Tag word outputs
    resp.cw <= cw_r;
    resp.sw <= sw_r(FPU_SW_B downto FPU_SW_TOP_HI + 1) &
               std_logic_vector(top_r) &
               sw_r(FPU_SW_TOP_LO - 1 downto 0);
    resp.tw <= tw_r;

    ---------------------------------------------------------------------------
    -- FPU Error Detection
    ---------------------------------------------------------------------------
    -- Error summary: any unmasked exception flag is set
    -- ES = (IE AND NOT IM) OR (DE AND NOT DM) OR ... etc.
    resp.error <= (sw_r(FPU_SW_IE) and not cw_r(FPU_CW_IM)) or
                  (sw_r(FPU_SW_DE) and not cw_r(FPU_CW_DM)) or
                  (sw_r(FPU_SW_ZE) and not cw_r(FPU_CW_ZM)) or
                  (sw_r(FPU_SW_OE) and not cw_r(FPU_CW_OM)) or
                  (sw_r(FPU_SW_UE) and not cw_r(FPU_CW_UM)) or
                  (sw_r(FPU_SW_PE) and not cw_r(FPU_CW_PM));

    -- FPU accessed signal (for CR0.TS clearing)
    resp.accessed <= accessed_r;

end architecture rtl;
