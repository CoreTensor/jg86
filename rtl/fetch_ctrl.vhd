-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 Fetch Controller
-- VHDL-2008
--
-- Manages instruction fetch from I-cache to ifetch_buffer.
-- Monitors buffer level and issues fetch requests when buffer runs low.
-- Uses generation counter to discard stale responses after flush/redirect.
--
-- Address formation:
--   Real mode: linear = (CS << 4) + IP, 20-bit (A20 gating is applied in cpu_core)
--   Protected mode: linear = CS.base + EIP
--
-- I-cache interface is synchronous:
--   - Assert fetch_req with address
--   - Same cycle: fetch_hit indicates cache hit, fetch_data is valid
--   - On miss: wait for fetch_valid with generation match

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;
use work.frontend_pkg.all;

entity fetch_ctrl is
    generic (
        -- Reset EIP value (should match decoder's G_RESET_EIP)
        G_RESET_EIP : std_logic_vector(31 downto 0) := x"0000FFF0"
    );
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        ---------------------------------------------------------------------------
        -- Redirect/Flush Interface (from executor)
        ---------------------------------------------------------------------------
        redirect_eip    : in  word_t;                       -- New EIP after branch
        redirect_valid  : in  std_logic;                    -- Redirect valid
        flush           : in  std_logic;                    -- Flush on branch/exception
        smc_flush       : in  std_logic;                    -- SMC detected: restart from committed EIP
        smc_eip         : in  word_t;                       -- EIP to restart from on SMC flush

        ---------------------------------------------------------------------------
        -- Segment State (from segfile)
        ---------------------------------------------------------------------------
        cs_base         : in  word_t;                       -- CS segment base
        cs_selector     : in  std_logic_vector(15 downto 0);-- CS selector (for real mode)
        mode_real       : in  std_logic;                    -- 1=real mode, 0=protected

        ---------------------------------------------------------------------------
        -- Current EIP (from decoder)
        ---------------------------------------------------------------------------
        decode_eip      : in  word_t;                       -- Current decode EIP

        ---------------------------------------------------------------------------
        -- I-Cache Request Interface
        ---------------------------------------------------------------------------
        icache_req_valid  : out std_logic;                  -- Request valid
        icache_req_addr   : out word_t;                     -- Request address (linear)
        icache_req_gen    : out unsigned(7 downto 0);       -- Request generation (8-bit)

        ---------------------------------------------------------------------------
        -- I-Cache Response Interface
        ---------------------------------------------------------------------------
        icache_resp_valid : in  std_logic;                  -- Response valid (hit or refill done)
        icache_resp_data  : in  icache_line_t;              -- Response data (256 bits)
        icache_resp_gen   : in  unsigned(7 downto 0);       -- Response generation (8-bit)
        icache_resp_fault : in  std_logic;                  -- Fault during fetch

        ---------------------------------------------------------------------------
        -- ifetch_buffer Fill Interface
        ---------------------------------------------------------------------------
        ifbuf_bytes_avail : in  unsigned(5 downto 0);       -- Bytes in buffer
        ifbuf_fill_data   : out icache_line_t;              -- Data to fill (256 bits)
        ifbuf_fill_en     : out std_logic;                  -- Fill enable
        ifbuf_fill_offset : out icache_offset_t;            -- Offset within line
        ifbuf_fill_valid_bytes : out unsigned(5 downto 0);  -- Valid bytes in fill

        ---------------------------------------------------------------------------
        -- SMC Detection (prefetch range for smc_detector)
        ---------------------------------------------------------------------------
        prefetch_base_linear : out word_t;                  -- Linear addr of oldest byte
        prefetch_end_linear  : out word_t;                  -- Linear addr of next byte to fetch
        prefetch_valid       : out std_logic;               -- ifbuf has valid data
        prefetch_base_eip    : out word_t;                  -- EIP of oldest byte (for redirect)

        ---------------------------------------------------------------------------
        -- Status
        ---------------------------------------------------------------------------
        halted_in       : in  std_logic;                    -- CPU halted
        smc_wb_stall    : in  std_logic                     -- Stall fetch while WB drains after SMC
    );
end entity fetch_ctrl;

architecture rtl of fetch_ctrl is

    ---------------------------------------------------------------------------
    -- FSM States
    ---------------------------------------------------------------------------
    type fetch_ctrl_state_t is (
        FC_IDLE,        -- Check if buffer needs data, issue request
        FC_WAIT_RESP    -- Waiting for cache miss refill
    );

    signal state : fetch_ctrl_state_t := FC_IDLE;

    ---------------------------------------------------------------------------
    -- Generation Counter (for flush correctness)
    -- Expanded to 8 bits to prevent wraparound matching stale responses
    ---------------------------------------------------------------------------
    signal fetch_gen : unsigned(7 downto 0) := (others => '0');

    ---------------------------------------------------------------------------
    -- Fill Pointer - tracks next linear address to fetch
    ---------------------------------------------------------------------------
    signal fill_eip : word_t := (others => '0');

    ---------------------------------------------------------------------------
    -- Linear Address Calculation
    ---------------------------------------------------------------------------
    signal fill_linear : word_t := (others => '0');
    signal base_eip    : word_t := (others => '0');  -- EIP of oldest byte in buffer
    signal base_linear : word_t := (others => '0');  -- Linear address of oldest byte

    ---------------------------------------------------------------------------
    -- Request/Fill Control
    ---------------------------------------------------------------------------
    signal req_active    : std_logic := '0';
    signal fill_en_r     : std_logic := '0';
    signal fill_data_r   : icache_line_t := (others => '0');
    signal fill_offset_r : icache_offset_t := (others => '0');
    signal fill_valid_r  : unsigned(5 downto 0) := (others => '0');

    ---------------------------------------------------------------------------
    -- Fetch Controller Constants
    ---------------------------------------------------------------------------
    constant FETCH_THRESHOLD   : natural := 16;          -- Trigger fetch when buffer < 16 bytes
    constant LINE_BYTES        : natural := 32;          -- I-cache line size in bytes

begin

    ---------------------------------------------------------------------------
    -- Base EIP Calculation (oldest byte in buffer)
    ---------------------------------------------------------------------------
    -- base_eip = fill_eip - ifbuf_bytes_avail
    -- This gives the EIP of the oldest byte still in the fetch buffer
    base_eip <= std_logic_vector(unsigned(fill_eip) - resize(ifbuf_bytes_avail, 32));

    ---------------------------------------------------------------------------
    -- Linear Address Formation
    ---------------------------------------------------------------------------
    process(all)
        variable seg_base_20 : unsigned(19 downto 0);
        variable linear_20   : unsigned(19 downto 0);
        variable base_20     : unsigned(19 downto 0);
        variable expected_base : std_logic_vector(31 downto 0);
        variable use_full_base : boolean;
    begin
        -- In real mode, normally linear = (selector << 4) + IP (20-bit).
        -- However, after Intel CPU reset, CS.base = 0xFFFF0000 (not selector << 4).
        -- We detect this "unreal" state by checking if cs_base != (selector << 4).
        -- This allows the first fetch from 0xFFFFFFF0 to work correctly.
        -- Expected base = selector << 4 (zero-extended to 32 bits)
        expected_base := x"000" & cs_selector(15 downto 0) & x"0";
        use_full_base := (cs_base /= expected_base);

        if mode_real = '1' and not use_full_base then
            -- Normal real mode: segment << 4
            seg_base_20 := unsigned(cs_selector(15 downto 0)) & "0000";
            -- Fill linear (next byte to fetch)
            linear_20 := seg_base_20(19 downto 0) + unsigned(fill_eip(15 downto 0));
            fill_linear <= x"000" & std_logic_vector(linear_20);
            -- Base linear (oldest byte in buffer)
            base_20 := seg_base_20(19 downto 0) + unsigned(base_eip(15 downto 0));
            base_linear <= x"000" & std_logic_vector(base_20);
        else
            -- Protected mode OR "unreal" real mode (cs_base != selector << 4):
            -- Use full 32-bit CS.base + EIP
            fill_linear <= std_logic_vector(unsigned(cs_base) + unsigned(fill_eip));
            base_linear <= std_logic_vector(unsigned(cs_base) + unsigned(base_eip));
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Output Assignments
    ---------------------------------------------------------------------------
    icache_req_valid  <= req_active;
    icache_req_addr   <= fill_linear;
    icache_req_gen    <= fetch_gen;

    ifbuf_fill_en     <= fill_en_r;
    ifbuf_fill_data   <= fill_data_r;
    ifbuf_fill_offset <= fill_offset_r;
    ifbuf_fill_valid_bytes <= fill_valid_r;

    -- SMC detection outputs
    prefetch_base_linear <= base_linear;
    prefetch_end_linear  <= fill_linear;
    prefetch_valid       <= '1' when ifbuf_bytes_avail > 0 else '0';
    prefetch_base_eip    <= base_eip;

    ---------------------------------------------------------------------------
    -- Main FSM
    ---------------------------------------------------------------------------
    process(clk)
        variable line_offset       : unsigned(4 downto 0);
        variable bytes_from_offset : unsigned(5 downto 0);
    begin
        if rising_edge(clk) then
            if rst = '1' then
                state <= FC_IDLE;
                fetch_gen <= (others => '0');
                -- Initialize fill_eip to reset vector (matches decoder's G_RESET_EIP)
                -- This ensures the first fetch goes to the correct address after reset
                fill_eip <= G_RESET_EIP;
                req_active <= '0';
                fill_en_r <= '0';
                fill_data_r <= (others => '0');
                fill_offset_r <= (others => '0');
                fill_valid_r <= (others => '0');
                -- Debug output disabled for cleaner logs
                -- synthesis translate_off
                -- report "FETCH_CTRL: reset with G_RESET_EIP=" & to_hstring(G_RESET_EIP);
                -- synthesis translate_on

            elsif smc_flush = '1' then
                -- SMC detected: restart from committed EIP
                -- This re-fetches all in-flight instructions including modified ones
                fetch_gen <= fetch_gen + 1;
                fill_eip <= smc_eip;
                state <= FC_IDLE;
                req_active <= '0';
                fill_en_r <= '0';

            elsif flush = '1' or redirect_valid = '1' then
                -- Redirect/flush: increment generation, reset fill pointer
                fetch_gen <= fetch_gen + 1;
                if redirect_valid = '1' then
                    fill_eip <= redirect_eip;
                end if;
                state <= FC_IDLE;
                req_active <= '0';
                fill_en_r <= '0';

            else
                -- Clear single-cycle signals
                fill_en_r <= '0';

                case state is
                    ---------------------------------------------------------
                    -- FC_IDLE: Check if buffer needs data, issue request
                    ---------------------------------------------------------
                    when FC_IDLE =>
                        -- Don't issue new fill if one is already in progress (fill_en_r = '1')
                        -- This prevents overwriting buffer data before decoder consumes it
                        -- Also stall if waiting for write buffer to drain after SMC
                        if halted_in = '0' and smc_wb_stall = '0' and
                           ifbuf_bytes_avail < FETCH_THRESHOLD and fill_en_r = '0' then
                            -- Need more data - issue fetch request
                            req_active <= '1';

                            -- Check for immediate hit (combinatorial from icache)
                            if icache_resp_valid = '1' and icache_resp_gen = fetch_gen then
                                if icache_resp_fault = '0' then
                                    -- Hit - fill buffer immediately
                                    line_offset := unsigned(fill_linear(4 downto 0));
                                    bytes_from_offset := to_unsigned(32, 6) - resize(line_offset, 6);

                                    -- Cap to available buffer space
                                    if bytes_from_offset > (LINE_BYTES - ifbuf_bytes_avail) then
                                        bytes_from_offset := LINE_BYTES - ifbuf_bytes_avail;
                                    end if;

                                    fill_data_r <= icache_resp_data;
                                    fill_offset_r <= std_logic_vector(line_offset);
                                    fill_valid_r <= bytes_from_offset;
                                    fill_en_r <= '1';

                                    -- Advance fill pointer by actual bytes that will be accepted
                                    fill_eip <= std_logic_vector(unsigned(fill_eip) + resize(bytes_from_offset, 32));
                                    req_active <= '0';
                                    -- Stay in IDLE to potentially issue next request
                                end if;
                            else
                                -- Miss - wait for refill
                                state <= FC_WAIT_RESP;
                            end if;
                        else
                            req_active <= '0';
                        end if;

                    ---------------------------------------------------------
                    -- FC_WAIT_RESP: Wait for cache refill completion
                    ---------------------------------------------------------
                    when FC_WAIT_RESP =>
                        -- Keep request active until response
                        if icache_resp_valid = '1' then
                            if icache_resp_gen = fetch_gen then
                                if icache_resp_fault = '0' then
                                    -- Refill complete - fill buffer
                                    line_offset := unsigned(fill_linear(4 downto 0));
                                    bytes_from_offset := to_unsigned(32, 6) - resize(line_offset, 6);

                                    -- Cap to available buffer space
                                    if bytes_from_offset > (LINE_BYTES - ifbuf_bytes_avail) then
                                        bytes_from_offset := LINE_BYTES - ifbuf_bytes_avail;
                                    end if;

                                    fill_data_r <= icache_resp_data;
                                    fill_offset_r <= std_logic_vector(line_offset);
                                    fill_valid_r <= bytes_from_offset;
                                    fill_en_r <= '1';

                                    -- Advance fill pointer by actual bytes that will be accepted
                                    fill_eip <= std_logic_vector(unsigned(fill_eip) + resize(bytes_from_offset, 32));
                                end if;
                            end if;
                            -- Go back to idle regardless (stale response also returns to idle)
                            req_active <= '0';
                            state <= FC_IDLE;
                        end if;

                end case;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- PSL Assertions
    ---------------------------------------------------------------------------
    -- psl default clock is rising_edge(clk);

    -- Buffer fill only occurs when response is valid and generation matches
    -- psl assert always (fill_en_r = '1') ->
    --     (icache_resp_valid'last_value = '1' and icache_resp_gen'last_value = fetch_gen'last_value);

    -- No fetch request when CPU is halted (in steady state)
    -- psl assert always (halted_in = '1' and state = FC_IDLE and rst = '0') -> (req_active = '0');

    -- Request only active in appropriate states
    -- psl assert always (req_active = '1') -> (state = FC_IDLE or state = FC_WAIT_RESP);

    -- fill_eip advances only when fill occurs
    -- (fill_eip changes by bytes_from_offset when fill_en_r is set)

    -- Generation counter only increments on flush or redirect
    -- psl assert always (fetch_gen /= fetch_gen'last_value) ->
    --     (flush'last_value = '1' or redirect_valid'last_value = '1' or rst = '1');

    -- fill_valid_r is bounded by line size
    -- psl assert always (fill_valid_r <= to_unsigned(LINE_BYTES, 6));

    -- fill_valid_r doesn't exceed available buffer space (prevents fill_eip desync)
    -- psl assert always (fill_en_r = '1') -> (fill_valid_r <= (LINE_BYTES - ifbuf_bytes_avail));

    -- State machine one-hot encoding (implicit in VHDL enum, but good to verify FSM doesn't stuck)
    -- psl assert always (state = FC_IDLE or state = FC_WAIT_RESP);

end architecture rtl;
