-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 TLB Arbiter
-- VHDL-2008
--
-- Arbitrates between I-TLB and D-TLB miss requests to the shared page walker.
-- Priority: D-TLB > I-TLB (data misses have higher priority to avoid pipeline stalls)
--
-- Operation:
--   1. Accept miss request from either I-TLB or D-TLB
--   2. Forward request to page walker
--   3. Route page walker result back to requesting TLB for fill

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;
use work.paging_pkg.all;

entity tlb_arbiter is
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        ---------------------------------------------------------------------------
        -- I-TLB Interface (instruction fetch misses)
        ---------------------------------------------------------------------------
        itlb_miss_req   : in  std_logic;                    -- I-TLB miss, request walk
        itlb_miss_linear: in  word_t;                       -- Linear address for I-TLB miss
        itlb_miss_user  : in  std_logic;                    -- I-TLB miss is for user mode
        itlb_miss_ack   : out std_logic;                    -- Walk started for I-TLB

        -- I-TLB fill (from page walker result)
        itlb_fill_en    : out std_logic;                    -- Fill I-TLB with result
        itlb_fill_linear: out word_t;                       -- Linear address tag
        itlb_fill_phys  : out phys_addr_t;                  -- Physical address
        itlb_fill_pte   : out pte_t;                        -- PTE for permissions
        itlb_fill_large : out std_logic;                    -- Large page flag

        -- I-TLB fault notification
        itlb_fault      : out std_logic;                    -- Page fault for I-TLB request
        itlb_fault_error: out pf_error_t;                   -- Fault error code

        ---------------------------------------------------------------------------
        -- D-TLB Interface (data access misses)
        ---------------------------------------------------------------------------
        dtlb_miss_req   : in  std_logic;                    -- D-TLB miss, request walk
        dtlb_miss_linear: in  word_t;                       -- Linear address for D-TLB miss
        dtlb_miss_write : in  std_logic;                    -- D-TLB miss is for write access
        dtlb_miss_user  : in  std_logic;                    -- D-TLB miss is for user mode
        dtlb_miss_ack   : out std_logic;                    -- Walk started for D-TLB

        -- D-TLB fill (from page walker result)
        dtlb_fill_en    : out std_logic;                    -- Fill D-TLB with result
        dtlb_fill_linear: out word_t;                       -- Linear address tag
        dtlb_fill_phys  : out phys_addr_t;                  -- Physical address
        dtlb_fill_pte   : out pte_t;                        -- PTE for permissions
        dtlb_fill_large : out std_logic;                    -- Large page flag

        -- D-TLB fault notification
        dtlb_fault      : out std_logic;                    -- Page fault for D-TLB request
        dtlb_fault_error: out pf_error_t;                   -- Fault error code

        ---------------------------------------------------------------------------
        -- Page Walker Interface
        ---------------------------------------------------------------------------
        -- Walk request (to page walker)
        walk_req        : out std_logic;
        walk_linear     : out word_t;
        walk_is_write   : out std_logic;
        walk_is_user    : out std_logic;
        walk_is_exec    : out std_logic;

        -- Walk result (from page walker)
        walk_done       : in  std_logic;
        walk_fault      : in  std_logic;
        walk_phys       : in  phys_addr_t;
        walk_pte        : in  pte_t;
        walk_is_large   : in  std_logic;
        walk_error      : in  pf_error_t
    );
end entity tlb_arbiter;

architecture rtl of tlb_arbiter is

    ---------------------------------------------------------------------------
    -- FSM States
    ---------------------------------------------------------------------------
    type state_t is (
        S_IDLE,             -- Waiting for miss request
        S_WALK_ITLB,        -- Walking for I-TLB miss
        S_WALK_DTLB         -- Walking for D-TLB miss
    );

    signal state : state_t := S_IDLE;

    -- Saved request info
    signal saved_linear : word_t := (others => '0');
    signal saved_write  : std_logic := '0';
    signal saved_user   : std_logic := '0';

    -- Registered fill/fault outputs (hold for one cycle after walk_done)
    signal itlb_fill_en_reg    : std_logic := '0';
    signal itlb_fault_reg      : std_logic := '0';
    signal dtlb_fill_en_reg    : std_logic := '0';
    signal dtlb_fault_reg      : std_logic := '0';
    signal fill_phys_reg       : phys_addr_t := (others => '0');
    signal fill_pte_reg        : pte_t := PTE_NOT_PRESENT;
    signal fill_large_reg      : std_logic := '0';
    signal fill_linear_reg     : word_t := (others => '0');
    signal fault_error_reg     : pf_error_t := PF_ERROR_ZERO;

begin

    ---------------------------------------------------------------------------
    -- FSM and Arbitration Logic
    ---------------------------------------------------------------------------
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                state <= S_IDLE;
                saved_linear <= (others => '0');
                saved_write  <= '0';
                saved_user   <= '0';
            else
                case state is
                    when S_IDLE =>
                        -- Priority: D-TLB > I-TLB
                        if dtlb_miss_req = '1' then
                            state <= S_WALK_DTLB;
                            saved_linear <= dtlb_miss_linear;
                            saved_write  <= dtlb_miss_write;
                            saved_user   <= dtlb_miss_user;
                        elsif itlb_miss_req = '1' then
                            state <= S_WALK_ITLB;
                            saved_linear <= itlb_miss_linear;
                            saved_write  <= '0';  -- I-TLB is always read
                            saved_user   <= itlb_miss_user;  -- CPL determines user/supervisor
                        end if;

                    when S_WALK_ITLB =>
                        if walk_done = '1' then
                            state <= S_IDLE;
                        end if;

                    when S_WALK_DTLB =>
                        if walk_done = '1' then
                            state <= S_IDLE;
                        end if;
                end case;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Walk Request Output (active during walk states)
    -- Deassert immediately when walk_done pulses to prevent walker restart
    ---------------------------------------------------------------------------
    walk_req      <= '1' when (state = S_WALK_ITLB or state = S_WALK_DTLB) and walk_done = '0' else '0';
    walk_linear   <= saved_linear;
    walk_is_write <= saved_write;
    walk_is_user  <= saved_user;
    walk_is_exec  <= '1' when state = S_WALK_ITLB else '0';

    ---------------------------------------------------------------------------
    -- Miss Acknowledgment (pulse when entering walk state)
    ---------------------------------------------------------------------------
    process(clk)
        variable prev_state : state_t;
    begin
        if rising_edge(clk) then
            if rst = '1' then
                itlb_miss_ack <= '0';
                dtlb_miss_ack <= '0';
                prev_state := S_IDLE;
            else
                -- Default: no ack
                itlb_miss_ack <= '0';
                dtlb_miss_ack <= '0';

                -- Pulse ack on state transition
                if prev_state = S_IDLE and state = S_WALK_ITLB then
                    itlb_miss_ack <= '1';
                elsif prev_state = S_IDLE and state = S_WALK_DTLB then
                    dtlb_miss_ack <= '1';
                end if;

                prev_state := state;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Registered Fill/Fault Outputs
    -- Register on walk_done so they persist for one cycle for MMU to sample
    ---------------------------------------------------------------------------
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                itlb_fill_en_reg <= '0';
                itlb_fault_reg   <= '0';
                dtlb_fill_en_reg <= '0';
                dtlb_fault_reg   <= '0';
                fill_phys_reg    <= (others => '0');
                fill_pte_reg     <= PTE_NOT_PRESENT;
                fill_large_reg   <= '0';
                fill_linear_reg  <= (others => '0');
                fault_error_reg  <= PF_ERROR_ZERO;
            else
                -- Default: deassert enable/fault signals after one cycle
                itlb_fill_en_reg <= '0';
                itlb_fault_reg   <= '0';
                dtlb_fill_en_reg <= '0';
                dtlb_fault_reg   <= '0';

                -- Capture walk result on walk_done
                if walk_done = '1' then
                    fill_phys_reg   <= walk_phys;
                    fill_pte_reg    <= walk_pte;
                    fill_large_reg  <= walk_is_large;
                    fill_linear_reg <= saved_linear;
                    fault_error_reg <= walk_error;

                    if state = S_WALK_ITLB then
                        if walk_fault = '1' then
                            itlb_fault_reg <= '1';
                        else
                            itlb_fill_en_reg <= '1';
                        end if;
                    elsif state = S_WALK_DTLB then
                        if walk_fault = '1' then
                            dtlb_fault_reg <= '1';
                        else
                            dtlb_fill_en_reg <= '1';
                        end if;
                    end if;
                end if;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Fill Outputs (registered for stable sampling)
    ---------------------------------------------------------------------------
    -- I-TLB fill
    itlb_fill_en     <= itlb_fill_en_reg;
    itlb_fill_linear <= fill_linear_reg;
    itlb_fill_phys   <= fill_phys_reg;
    itlb_fill_pte    <= fill_pte_reg;
    itlb_fill_large  <= fill_large_reg;

    -- D-TLB fill
    dtlb_fill_en     <= dtlb_fill_en_reg;
    dtlb_fill_linear <= fill_linear_reg;
    dtlb_fill_phys   <= fill_phys_reg;
    dtlb_fill_pte    <= fill_pte_reg;
    dtlb_fill_large  <= fill_large_reg;

    ---------------------------------------------------------------------------
    -- Fault Outputs (registered for stable sampling)
    ---------------------------------------------------------------------------
    -- I-TLB fault
    itlb_fault       <= itlb_fault_reg;
    itlb_fault_error <= fault_error_reg;

    -- D-TLB fault
    dtlb_fault       <= dtlb_fault_reg;
    dtlb_fault_error <= fault_error_reg;

end architecture rtl;
