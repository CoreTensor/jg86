-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- I-TLB Refill Controller
-- VHDL-2008
-- Translates icache refill requests through the I-TLB when paging is enabled.
-- When paging is disabled, bypasses translation (combinational pass-through).

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;
use work.paging_pkg.all;

entity itlb_refill_ctrl is
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;
        flush           : in  std_logic;

        -- Paging control
        paging_en       : in  std_logic;  -- CR0.PG
        is_user         : in  std_logic;  -- CPL[1] = user mode

        -- I-cache refill interface (linear addresses)
        refill_req      : in  std_logic;
        refill_addr     : in  word_t;
        refill_ack      : in  std_logic;

        -- MMU translation interface
        trans_req       : out std_logic;
        trans_linear    : out word_t;
        trans_is_user   : out std_logic;
        trans_done      : in  std_logic;
        trans_fault     : in  std_logic;
        trans_phys      : in  phys_addr_t;
        trans_error     : in  pf_error_t;

        -- Physical refill output (to cache arbiter)
        phys_req        : out std_logic;
        phys_addr       : out phys_addr_t;

        -- Fault status (to exception handler)
        faulted         : out std_logic;
        fault_linear    : out word_t;
        fault_error     : out pf_error_t
    );
end entity itlb_refill_ctrl;

architecture rtl of itlb_refill_ctrl is

    type state_t is (IT_IDLE, IT_TRANSLATE, IT_REFILL, IT_FAULT);
    signal state            : state_t := IT_IDLE;
    signal refill_req_r     : std_logic := '0';
    signal refill_addr_r    : phys_addr_t := (others => '0');
    signal faulted_r        : std_logic := '0';
    signal fault_linear_r   : word_t := (others => '0');
    signal fault_error_r    : pf_error_t := PF_ERROR_ZERO;

begin

    -- User mode from CPL
    trans_is_user <= is_user;

    -- Paging bypass: when paging off, pass through combinationally
    phys_req  <= refill_req                                     when paging_en = '0' else refill_req_r;
    phys_addr <= (35 downto 32 => '0') & refill_addr            when paging_en = '0' else refill_addr_r;

    faulted     <= faulted_r;
    fault_linear <= fault_linear_r;
    fault_error <= fault_error_r;

    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' or flush = '1' then
                state          <= IT_IDLE;
                trans_req      <= '0';
                refill_req_r   <= '0';
                refill_addr_r  <= (others => '0');
                faulted_r      <= '0';
                fault_linear_r <= (others => '0');
                fault_error_r  <= PF_ERROR_ZERO;
            else
                trans_req    <= '0';  -- Default: deassert
                refill_req_r <= '0';  -- Default: deassert

                case state is
                    when IT_IDLE =>
                        faulted_r <= '0';
                        if refill_req = '1' and paging_en = '1' then
                            trans_req      <= '1';
                            trans_linear   <= refill_addr;
                            fault_linear_r <= refill_addr;
                            state          <= IT_TRANSLATE;
                        end if;

                    when IT_TRANSLATE =>
                        if trans_done = '1' then
                            if trans_fault = '1' then
                                faulted_r     <= '1';
                                fault_error_r <= trans_error;
                                state         <= IT_FAULT;
                            else
                                refill_addr_r <= trans_phys(35 downto 12) &
                                                 fault_linear_r(11 downto 0);
                                refill_req_r  <= '1';
                                state         <= IT_REFILL;
                            end if;
                        end if;

                    when IT_REFILL =>
                        refill_req_r <= '1';
                        if refill_ack = '1' then
                            refill_req_r <= '0';
                            state        <= IT_IDLE;
                        end if;

                    when IT_FAULT =>
                        state <= IT_FAULT;
                end case;
            end if;
        end if;
    end process;

end architecture rtl;
