-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 TLB FSM (shared between D-TLB and I-TLB)
-- VHDL-2008
--
-- Parameterized TLB translation FSM. Instantiated twice in mmu.vhd:
--   IS_INSTRUCTION=false  (D-TLB): RW+dirty checks, id='0' in error codes
--   IS_INSTRUCTION=true   (I-TLB): NX check, id='1' in error codes

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;
use work.paging_pkg.all;

entity tlb_fsm is
    generic (
        IS_INSTRUCTION : boolean := false
    );
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        -- Translation request
        req             : in  std_logic;
        linear          : in  word_t;
        is_write        : in  std_logic;
        is_user         : in  std_logic;

        -- Translation result
        done            : out std_logic;
        fault           : out std_logic;
        ready           : out std_logic;
        phys            : out phys_addr_t;
        error           : out pf_error_t;

        -- TLB lookup interface
        lookup_linear   : out word_t;
        tlb_hit         : in  std_logic;
        tlb_phys        : in  phys_addr_t;
        tlb_pte         : in  pte_t;

        -- Arbiter miss interface
        arb_miss_req    : out std_logic;
        arb_miss_linear : out word_t;
        arb_miss_write  : out std_logic;
        arb_miss_user   : out std_logic;
        arb_miss_ack    : in  std_logic;

        -- Arbiter fill interface
        arb_fill_en     : in  std_logic;
        arb_fill_phys   : in  phys_addr_t;

        -- Arbiter fault interface
        arb_fault       : in  std_logic;
        arb_fault_error : in  pf_error_t;

        -- Control registers
        paging_en       : in  std_logic;
        wp_en           : in  std_logic;
        nxe_en          : in  std_logic
    );
end entity tlb_fsm;

architecture rtl of tlb_fsm is

    type state_t is (S_IDLE, S_WALK_REQ, S_WALK_WAIT, S_DONE, S_FAULT);
    signal state : state_t := S_IDLE;

    signal linear_reg   : word_t := (others => '0');
    signal is_write_reg : std_logic := '0';
    signal is_user_reg  : std_logic := '0';
    signal phys_reg     : phys_addr_t := (others => '0');
    signal error_reg    : pf_error_t := PF_ERROR_ZERO;

    signal done_i       : std_logic := '0';
    signal fault_i      : std_logic := '0';
    signal miss_req_i   : std_logic := '0';

begin

    -- Concurrent output assignments
    done  <= done_i;
    fault <= fault_i;
    phys  <= phys_reg;
    error <= error_reg;

    ready <= '1' when state = S_IDLE else '0';

    lookup_linear <= linear_reg when state /= S_IDLE else linear;

    arb_miss_req <= miss_req_i;

    ---------------------------------------------------------------------------
    -- FSM Process
    ---------------------------------------------------------------------------
    process(clk)
        variable pte_v : pte_t;
        variable id_v  : std_logic;
    begin
        if rising_edge(clk) then
            -- Elaboration-time constant for error code id bit
            if IS_INSTRUCTION then id_v := '1'; else id_v := '0'; end if;

            if rst = '1' then
                state <= S_IDLE;
                done_i <= '0';
                fault_i <= '0';
                miss_req_i <= '0';
                phys_reg <= (others => '0');
                error_reg <= PF_ERROR_ZERO;
                linear_reg <= (others => '0');
                is_write_reg <= '0';
                is_user_reg <= '0';

            else
                -- Defaults: deassert pulse outputs
                done_i <= '0';
                fault_i <= '0';
                miss_req_i <= '0';

                case state is
                    when S_IDLE =>
                        if req = '1' then
                            linear_reg <= linear;
                            is_write_reg <= is_write;
                            is_user_reg <= is_user;
                            if paging_en = '0' then
                                -- Paging disabled: physical = linear
                                phys_reg <= word_to_phys(linear);
                                state <= S_DONE;
                            elsif tlb_hit = '1' then
                                -- TLB hit - check permissions
                                pte_v := tlb_pte;
                                if is_user = '1' and pte_v.us = '0' then
                                    -- User accessing supervisor page
                                    error_reg <= (p => '1', wr => is_write,
                                                  us => '1', rsvd => '0', id => id_v);
                                    state <= S_FAULT;
                                elsif (not IS_INSTRUCTION) and is_write = '1'
                                      and pte_v.rw = '0' then
                                    -- Write to read-only page (D-TLB only)
                                    if is_user = '1' or wp_en = '1' then
                                        error_reg <= (p => '1', wr => '1',
                                                      us => is_user, rsvd => '0',
                                                      id => '0');
                                        state <= S_FAULT;
                                    else
                                        -- Supervisor with WP=0 can write read-only
                                        phys_reg <= tlb_phys;
                                        state <= S_DONE;
                                    end if;
                                elsif (not IS_INSTRUCTION) and is_write = '1'
                                      and pte_v.d = '0' then
                                    -- Dirty bit not set - force re-walk (D-TLB only)
                                    state <= S_WALK_REQ;
                                elsif IS_INSTRUCTION and nxe_en = '1'
                                      and pte_v.nx = '1' then
                                    -- NX violation (I-TLB only)
                                    error_reg <= (p => '1', wr => '0',
                                                  us => is_user, rsvd => '0',
                                                  id => '1');
                                    state <= S_FAULT;
                                else
                                    -- Access allowed
                                    phys_reg <= tlb_phys;
                                    state <= S_DONE;
                                end if;
                            else
                                -- TLB miss: request walk
                                state <= S_WALK_REQ;
                            end if;
                        end if;

                    when S_WALK_REQ =>
                        -- Request walk via arbiter - hold req high until ack
                        miss_req_i <= '1';
                        arb_miss_linear <= linear_reg;
                        arb_miss_write <= is_write_reg;
                        arb_miss_user <= is_user_reg;
                        if arb_miss_ack = '1' then
                            state <= S_WALK_WAIT;
                        end if;

                    when S_WALK_WAIT =>
                        -- Wait for walk result
                        if arb_fill_en = '1' then
                            phys_reg <= arb_fill_phys;
                            state <= S_DONE;
                        elsif arb_fault = '1' then
                            error_reg <= arb_fault_error;
                            if IS_INSTRUCTION then
                                -- Override id bit for instruction fetch
                                error_reg.id <= '1';
                            end if;
                            state <= S_FAULT;
                        end if;

                    when S_DONE =>
                        done_i <= '1';
                        fault_i <= '0';
                        state <= S_IDLE;

                    when S_FAULT =>
                        done_i <= '1';
                        fault_i <= '1';
                        state <= S_IDLE;
                end case;
            end if;
        end if;
    end process;

end architecture rtl;
