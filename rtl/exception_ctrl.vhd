-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 Exception Controller
-- VHDL-2008
-- Priority encoder + latch for exception delivery

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;

entity exception_ctrl is
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        ---------------------------------------------------------------------------
        -- Exception Source Inputs (directly from execution units)
        ---------------------------------------------------------------------------
        -- Debug exception (#DB, vector 1) from debug registers (hardware breakpoint)
        db_error        : in  std_logic;

        -- Overflow (#OF, vector 4) from INTO instruction
        of_error        : in  std_logic;

        -- BOUND range exceeded (#BR, vector 5) from BOUND instruction
        br_error        : in  std_logic;

        -- Invalid opcode (#UD, vector 6) from decoder
        ud_error        : in  std_logic;

        -- Device not available (#NM, vector 7) from FPU access check
        nm_error        : in  std_logic;

        -- Double fault (#DF, vector 8) - generated internally
        df_error        : in  std_logic;

        -- x87 FPU error (#MF, vector 16) from FPU unmasked exception
        mf_error        : in  std_logic;

        -- Invalid TSS (#TS, vector 10)
        ts_error        : in  std_logic;
        ts_error_code   : in  word_t;

        -- Segment not present (#NP, vector 11)
        np_error        : in  std_logic;
        np_error_code   : in  word_t;

        -- Stack segment fault (#SS, vector 12)
        ss_error        : in  std_logic;
        ss_error_code   : in  word_t;

        -- General protection (#GP, vector 13)
        gp_error        : in  std_logic;
        gp_error_code   : in  word_t;

        -- Page fault (#PF, vector 14) from MMU
        pf_error        : in  std_logic;
        pf_error_code   : in  word_t;
        pf_fault_addr   : in  word_t;

        ---------------------------------------------------------------------------
        -- Control Interface (from sequencer)
        ---------------------------------------------------------------------------
        -- Clear: exception fully handled, ready for next
        exc_clear       : in  std_logic;

        -- IRET executed (clears handling state)
        iret_done       : in  std_logic;

        ---------------------------------------------------------------------------
        -- Output (to sequencer)
        ---------------------------------------------------------------------------
        -- Latched exception info
        exc_info        : out exception_info_t;

        -- Any exception pending (combinational)
        exc_pending     : out std_logic;

        -- Currently handling an exception (between exc_clear and iret_done)
        exc_handling    : out std_logic
    );
end entity exception_ctrl;

architecture rtl of exception_ctrl is

    ---------------------------------------------------------------------------
    -- Exception Classification (Intel SDM Table 6-5)
    ---------------------------------------------------------------------------
    -- Contributory: #DE(0), #TS(10), #NP(11), #SS(12), #GP(13)
    -- Page Fault:   #PF(14)
    -- #DF only when both first and second are contributory or #PF.
    function is_contrib_or_pf(vec : std_logic_vector(7 downto 0)) return std_logic is
        variable v : natural;
    begin
        v := safe_to_nat(unsigned(vec));
        case v is
            when 0 | 10 | 11 | 12 | 13 | 14 => return '1';
            when others => return '0';
        end case;
    end function;

    ---------------------------------------------------------------------------
    -- Exception Latch Register
    ---------------------------------------------------------------------------
    signal exc_latch_r : exception_info_t := EXCEPTION_INFO_NONE;

    ---------------------------------------------------------------------------
    -- Nested Exception Detection
    ---------------------------------------------------------------------------
    signal handling_exc_r      : std_logic := '0';  -- Currently handling an exception
    signal first_exc_contrib_r : std_logic := '0';  -- First exception was contributory/#PF
    signal double_fault_r      : std_logic := '0';  -- Internal DF generation
    signal triple_fault_r      : std_logic := '0';  -- Triple fault (reset)

    ---------------------------------------------------------------------------
    -- Priority Encoder Output (combinational)
    ---------------------------------------------------------------------------
    signal pri_valid      : std_logic := '0';
    signal pri_vector     : std_logic_vector(7 downto 0) := (others => '0');
    signal pri_error_code : word_t := (others => '0');
    signal pri_has_error  : std_logic := '0';
    signal pri_fault_addr : word_t := (others => '0');

begin

    ---------------------------------------------------------------------------
    -- Priority Encoder (combinational)
    ---------------------------------------------------------------------------
    -- Priority order (highest to lowest per Intel SDM):
    --   #DF (8), #PF (14), #GP (13), #SS (12), #NP (11), #TS (10),
    --   #MF (16), #NM (7), #BR (5), #OF (4), #UD (6), #DB (1), #DE (0)
    ---------------------------------------------------------------------------
    process(all)
    begin
        -- Defaults
        pri_valid      <= '0';
        pri_vector     <= (others => '0');
        pri_error_code <= (others => '0');
        pri_has_error  <= '0';
        pri_fault_addr <= (others => '0');

        -- Priority encoding (highest priority first)
        if df_error = '1' then
            -- Double Fault (#DF, vector 8) - error code always 0
            pri_valid      <= '1';
            pri_vector     <= std_logic_vector(to_unsigned(EXC_DF, 8));
            pri_error_code <= (others => '0');
            pri_has_error  <= '1';  -- #DF has error code (always 0)
            pri_fault_addr <= (others => '0');

        elsif pf_error = '1' then
            -- Page Fault (#PF, vector 14) - has error code and fault address
            pri_valid      <= '1';
            pri_vector     <= std_logic_vector(to_unsigned(EXC_PF, 8));
            pri_error_code <= pf_error_code;
            pri_has_error  <= '1';
            pri_fault_addr <= pf_fault_addr;

        elsif gp_error = '1' then
            -- General Protection (#GP, vector 13) - has error code
            pri_valid      <= '1';
            pri_vector     <= std_logic_vector(to_unsigned(EXC_GP, 8));
            pri_error_code <= gp_error_code;
            pri_has_error  <= '1';
            pri_fault_addr <= (others => '0');

        elsif ss_error = '1' then
            -- Stack Segment Fault (#SS, vector 12) - has error code
            pri_valid      <= '1';
            pri_vector     <= std_logic_vector(to_unsigned(EXC_SS, 8));
            pri_error_code <= ss_error_code;
            pri_has_error  <= '1';
            pri_fault_addr <= (others => '0');

        elsif np_error = '1' then
            -- Segment Not Present (#NP, vector 11) - has error code
            pri_valid      <= '1';
            pri_vector     <= std_logic_vector(to_unsigned(EXC_NP, 8));
            pri_error_code <= np_error_code;
            pri_has_error  <= '1';
            pri_fault_addr <= (others => '0');

        elsif ts_error = '1' then
            -- Invalid TSS (#TS, vector 10) - has error code
            pri_valid      <= '1';
            pri_vector     <= std_logic_vector(to_unsigned(EXC_TS, 8));
            pri_error_code <= ts_error_code;
            pri_has_error  <= '1';
            pri_fault_addr <= (others => '0');

        elsif mf_error = '1' then
            -- x87 FPU Error (#MF, vector 16) - no error code
            -- Raised when FPU unmasked exception pending
            pri_valid      <= '1';
            pri_vector     <= std_logic_vector(to_unsigned(EXC_MF, 8));
            pri_error_code <= (others => '0');
            pri_has_error  <= '0';
            pri_fault_addr <= (others => '0');

        elsif nm_error = '1' then
            -- Device Not Available (#NM, vector 7) - no error code
            -- Raised when FPU accessed with CR0.EM=1 or CR0.TS=1
            pri_valid      <= '1';
            pri_vector     <= std_logic_vector(to_unsigned(EXC_NM, 8));
            pri_error_code <= (others => '0');
            pri_has_error  <= '0';
            pri_fault_addr <= (others => '0');

        elsif br_error = '1' then
            -- BOUND Range Exceeded (#BR, vector 5) - no error code
            -- Raised by BOUND instruction when array index out of bounds
            pri_valid      <= '1';
            pri_vector     <= std_logic_vector(to_unsigned(EXC_BR, 8));
            pri_error_code <= (others => '0');
            pri_has_error  <= '0';
            pri_fault_addr <= (others => '0');

        elsif of_error = '1' then
            -- Overflow (#OF, vector 4) - no error code
            -- Raised by INTO instruction when OF flag is set
            pri_valid      <= '1';
            pri_vector     <= std_logic_vector(to_unsigned(EXC_OF, 8));
            pri_error_code <= (others => '0');
            pri_has_error  <= '0';
            pri_fault_addr <= (others => '0');

        elsif ud_error = '1' then
            -- Invalid Opcode (#UD, vector 6) - no error code
            pri_valid      <= '1';
            pri_vector     <= std_logic_vector(to_unsigned(EXC_UD, 8));
            pri_error_code <= (others => '0');
            pri_has_error  <= '0';
            pri_fault_addr <= (others => '0');

        elsif db_error = '1' then
            -- Debug (#DB, vector 1) - no error code
            -- Raised by hardware breakpoints (DR0-DR3) or single-step
            pri_valid      <= '1';
            pri_vector     <= std_logic_vector(to_unsigned(EXC_DB, 8));
            pri_error_code <= (others => '0');
            pri_has_error  <= '0';
            pri_fault_addr <= (others => '0');

        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Exception Latch Register with Nested Exception Detection
    ---------------------------------------------------------------------------
    -- - Latch exception on first edge-detection (not already latched)
    -- - Clear when exc_clear asserted by sequencer
    -- - Track handling state for nested exception detection
    -- - Generate #DF if exception during handling, triple fault if #DF
    ---------------------------------------------------------------------------
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' or triple_fault_r = '1' then
                -- Reset or triple fault: clear everything
                exc_latch_r <= EXCEPTION_INFO_NONE;
                handling_exc_r <= '0';
                first_exc_contrib_r <= '0';
                double_fault_r <= '0';
                triple_fault_r <= '0';

            elsif iret_done = '1' then
                -- IRET: clear handling state (exception handler returned)
                handling_exc_r <= '0';
                first_exc_contrib_r <= '0';
                double_fault_r <= '0';  -- Clear #DF state only on IRET

            elsif exc_clear = '1' then
                -- Sequencer has started handling, clear latch but mark handling
                -- NOTE: DO NOT clear double_fault_r here - we need to track if we're
                -- handling a #DF for triple fault detection
                exc_latch_r <= EXCEPTION_INFO_NONE;
                handling_exc_r <= '1';
                first_exc_contrib_r <= is_contrib_or_pf(exc_latch_r.vector);

            elsif pri_valid = '1' and exc_latch_r.valid = '0' then
                -- New exception input detected
                if handling_exc_r = '1' then
                    -- Exception during exception handling
                    if double_fault_r = '1' then
                        -- Exception during #DF handling -> triple fault
                        triple_fault_r <= '1';
                        -- synthesis translate_off
                        report "TRIPLE FAULT: Exception during #DF handling" severity failure;
                        -- synthesis translate_on
                    elsif first_exc_contrib_r = '1' and is_contrib_or_pf(pri_vector) = '1' then
                        -- Contributory/#PF during contributory/#PF handling -> #DF
                        double_fault_r <= '1';
                        exc_latch_r.valid      <= '1';
                        exc_latch_r.vector     <= std_logic_vector(to_unsigned(EXC_DF, 8));
                        exc_latch_r.error_code <= (others => '0');
                        exc_latch_r.has_error  <= '1';
                        exc_latch_r.fault_addr <= (others => '0');
                        -- synthesis translate_off
                        report "DOUBLE FAULT: Exception (vector " &
                               integer'image(to_integer(unsigned(pri_vector))) &
                               ") during exception handling";
                        -- synthesis translate_on
                    else
                        -- Benign combination: serve new exception normally
                        exc_latch_r.valid      <= '1';
                        exc_latch_r.vector     <= pri_vector;
                        exc_latch_r.error_code <= pri_error_code;
                        exc_latch_r.has_error  <= pri_has_error;
                        exc_latch_r.fault_addr <= pri_fault_addr;
                    end if;
                else
                    -- Normal case: latch new exception
                    exc_latch_r.valid      <= '1';
                    exc_latch_r.vector     <= pri_vector;
                    exc_latch_r.error_code <= pri_error_code;
                    exc_latch_r.has_error  <= pri_has_error;
                    exc_latch_r.fault_addr <= pri_fault_addr;
                end if;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Outputs
    ---------------------------------------------------------------------------
    exc_info     <= exc_latch_r;
    exc_pending  <= exc_latch_r.valid;
    exc_handling <= handling_exc_r;

end architecture rtl;
