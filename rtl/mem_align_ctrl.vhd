-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 Memory Alignment Controller
-- VHDL-2008
--
-- Centralized FSM for handling unaligned memory accesses that cross dword
-- boundaries. x86 allows unaligned access at any byte address; this controller
-- splits such accesses into two aligned transactions.
--
-- Split detection:
--   - Byte: never splits
--   - Word: splits only if addr[1:0] = "11" (crosses dword boundary)
--   - Dword: splits if addr[1:0] /= "00"
--
-- Architecture:
--   Executor -> mem_align_ctrl -> dcache_ctrl -> dcache
--
-- Design principles:
--   - Combinatorial fast path for aligned accesses (zero latency penalty)
--   - FSM only activates for split transactions
--   - Reuses mem_align.vhd for byte steering on aligned portion
--   - No atomicity (correct x86 behavior for unaligned)

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;
use work.cache_pkg.all;

entity mem_align_ctrl is
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        ---------------------------------------------------------------------------
        -- Upstream interface (from executor)
        ---------------------------------------------------------------------------
        req_valid       : in  std_logic;                      -- Request valid
        req_addr        : in  word_t;                         -- Memory address (any alignment)
        req_data        : in  word_t;                         -- Write data (lane-steered by executor)
        req_strb        : in  std_logic_vector(3 downto 0);   -- Write strobe (from executor)
        req_size        : in  std_logic_vector(1 downto 0);   -- "00"=byte, "01"=word, "10"=dword
        req_is_write    : in  std_logic;                      -- 0=read, 1=write
        req_lock        : in  std_logic;                      -- LOCK prefix (exclusive access)
        req_ready       : out std_logic;                      -- Ready to accept request
        resp_valid      : out std_logic;                      -- Response valid
        resp_data       : out word_t;                         -- Read data (assembled from split reads)
        resp_is_write   : out std_logic;                      -- Response was for write request

        ---------------------------------------------------------------------------
        -- Downstream interface (to dcache_ctrl)
        ---------------------------------------------------------------------------
        dc_req_valid    : out std_logic;                      -- DCache request valid
        dc_req_addr     : out word_t;                         -- DCache address (dword-aligned)
        dc_req_data     : out word_t;                         -- DCache write data
        dc_req_strb     : out std_logic_vector(3 downto 0);   -- DCache byte strobe
        dc_req_is_write : out std_logic;                      -- DCache read/write
        dc_req_lock     : out std_logic;                      -- DCache LOCK (exclusive access)
        dc_resp_ready   : in  std_logic;                      -- DCache response ready
        dc_resp_data    : in  word_t                          -- DCache read data
    );
end entity mem_align_ctrl;

architecture rtl of mem_align_ctrl is

    ---------------------------------------------------------------------------
    -- FSM States
    ---------------------------------------------------------------------------
    type state_t is (
        ST_IDLE,              -- Ready for new request
        ST_ALIGNED_WAIT,      -- Waiting for aligned/passthrough response
        ST_SPLIT_FIRST,       -- Issue first part of split transaction
        ST_SPLIT_FIRST_WAIT,  -- Wait for first response
        ST_SPLIT_SECOND,      -- Issue second part of split transaction
        ST_SPLIT_SECOND_WAIT  -- Wait for second response
    );
    signal state : state_t := ST_IDLE;

    ---------------------------------------------------------------------------
    -- Latched request parameters
    ---------------------------------------------------------------------------
    signal addr_r       : word_t := (others => '0');
    signal data_r       : word_t := (others => '0');
    signal strb_r       : std_logic_vector(3 downto 0) := "0000";
    signal size_r       : std_logic_vector(1 downto 0) := "00";
    signal is_write_r   : std_logic := '0';
    signal lock_r       : std_logic := '0';
    signal offset_r     : std_logic_vector(1 downto 0) := "00";

    ---------------------------------------------------------------------------
    -- Split transaction state
    ---------------------------------------------------------------------------
    signal first_data_r : word_t := (others => '0');   -- First dword from split read

    ---------------------------------------------------------------------------
    -- Split detection
    ---------------------------------------------------------------------------
    signal needs_split  : std_logic := '0';

    ---------------------------------------------------------------------------
    -- Write strobe/data generation for split transactions
    ---------------------------------------------------------------------------
    signal first_strb   : std_logic_vector(3 downto 0) := (others => '0');
    signal first_wdata  : word_t := (others => '0');
    signal second_strb  : std_logic_vector(3 downto 0) := (others => '0');
    signal second_wdata : word_t := (others => '0');

    ---------------------------------------------------------------------------
    -- Read data assembly
    ---------------------------------------------------------------------------
    signal assembled_data : word_t := (others => '0');

    ---------------------------------------------------------------------------
    -- Byte-lane steering for non-split transactions
    -- Shift data/strobe based on address offset within dword
    ---------------------------------------------------------------------------
    signal steered_data : word_t := (others => '0');
    signal steered_strb : std_logic_vector(3 downto 0) := (others => '0');

    ---------------------------------------------------------------------------
    -- Aligned read right-justify (byte/word)
    -- mem_align_ctrl is the single source of lane steering:
    --   - Writes: shift data/strb into lanes
    --   - Reads: return right-justified data
    ---------------------------------------------------------------------------
    signal aligned_data : word_t := (others => '0');
    signal resp_size    : std_logic_vector(1 downto 0) := "00";
    signal resp_offset  : std_logic_vector(1 downto 0) := "00";

begin

    ---------------------------------------------------------------------------
    -- Byte-Lane Steering Logic (combinatorial)
    -- For writes: shift data and strobe left by address offset
    -- For reads: data comes back in correct lanes, mem_align.vhd extracts
    ---------------------------------------------------------------------------
    process(all)
        variable off    : std_logic_vector(1 downto 0);
        variable v_data : word_t;
        variable v_strb : std_logic_vector(3 downto 0);
    begin
        -- MUX inputs: use current request in IDLE fast path, latched otherwise
        if state = ST_IDLE then
            off    := req_addr(1 downto 0);
            v_data := req_data;
            v_strb := req_strb;
        else
            off    := offset_r;
            v_data := data_r;
            v_strb := strb_r;
        end if;

        -- Shift data and strobe based on address offset
        case off is
            when "00" =>
                steered_data <= v_data;
                steered_strb <= v_strb;
            when "01" =>
                steered_data <= v_data(23 downto 0) & x"00";
                steered_strb <= v_strb(2 downto 0) & '0';
            when "10" =>
                steered_data <= v_data(15 downto 0) & x"0000";
                steered_strb <= v_strb(1 downto 0) & "00";
            when others =>  -- "11"
                steered_data <= v_data(7 downto 0) & x"000000";
                steered_strb <= v_strb(0) & "000";
        end case;
    end process;

    ---------------------------------------------------------------------------
    -- Split Detection Logic (combinatorial)
    -- Byte: never splits
    -- Word: splits only if bits 1:0 = 11 (crosses dword boundary)
    -- Dword: splits if bits 1:0 /= 00
    ---------------------------------------------------------------------------
    process(all)
    begin
        case req_size is
            when "00" =>  -- Byte: never splits
                needs_split <= '0';
            when "01" =>  -- Word: splits only at offset 0x03 (crosses dword boundary)
                needs_split <= req_addr(1) and req_addr(0);
            when others =>  -- Dword: splits if not aligned
                if req_addr(1 downto 0) = "00" then
                    needs_split <= '0';
                else
                    needs_split <= '1';
                end if;
        end case;
    end process;

    ---------------------------------------------------------------------------
    -- Write Strobe/Data Generation for Split Transactions
    -- First transaction: write bytes starting from offset to end of dword
    -- Second transaction: write remaining bytes at start of next dword
    ---------------------------------------------------------------------------
    process(all)
        variable off : std_logic_vector(1 downto 0);
    begin
        off := offset_r;

        -- Default: full dword
        first_strb <= "1111";
        first_wdata <= data_r;
        second_strb <= "0000";
        second_wdata <= (others => '0');

        if size_r = "01" then
            -- Word split (only happens at offset 3)
            case off is
                when "11" =>
                    -- Offset 3: byte 3 at aligned addr, remaining at next dword
                    first_strb <= "1000";
                    first_wdata <= data_r(7 downto 0) & x"000000";
                    second_strb <= "0001";
                    second_wdata <= x"000000" & data_r(15 downto 8);
                when others =>
                    null;  -- Shouldn't happen for split word
            end case;

        elsif size_r = "10" then
            -- Dword split
            case off is
                when "01" =>
                    -- Offset 1: bytes 1-3 at aligned, byte 0 at next
                    first_strb <= "1110";
                    first_wdata <= data_r(23 downto 0) & x"00";
                    second_strb <= "0001";
                    second_wdata <= x"000000" & data_r(31 downto 24);
                when "10" =>
                    -- Offset 2: bytes 2-3 at aligned, bytes 0-1 at next
                    first_strb <= "1100";
                    first_wdata <= data_r(15 downto 0) & x"0000";
                    second_strb <= "0011";
                    second_wdata <= x"0000" & data_r(31 downto 16);
                when "11" =>
                    -- Offset 3: byte 3 at aligned, bytes 0-2 at next
                    first_strb <= "1000";
                    first_wdata <= data_r(7 downto 0) & x"000000";
                    second_strb <= "0111";
                    second_wdata <= x"00" & data_r(31 downto 8);
                when others =>
                    null;  -- "00" shouldn't happen for split dword
            end case;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Read Data Assembly for Split Reads
    -- Combine bytes from two dwords based on offset
    ---------------------------------------------------------------------------
    process(all)
    begin
        if size_r = "01" then
            -- Word assembly (only happens at offset 3)
            if offset_r = "11" then
                -- second[7:0] is byte 1, first[31:24] is byte 0
                assembled_data <= x"0000" & dc_resp_data(7 downto 0) & first_data_r(31 downto 24);
            else
                assembled_data <= dc_resp_data;
            end if;
        elsif size_r = "10" then
            -- Dword assembly
            case offset_r is
                when "01" =>
                    -- second[7:0] & first[31:8]
                    assembled_data <= dc_resp_data(7 downto 0) & first_data_r(31 downto 8);
                when "10" =>
                    -- second[15:0] & first[31:16]
                    assembled_data <= dc_resp_data(15 downto 0) & first_data_r(31 downto 16);
                when "11" =>
                    -- second[23:0] & first[31:24]
                    assembled_data <= dc_resp_data(23 downto 0) & first_data_r(31 downto 24);
                when others =>
                    assembled_data <= dc_resp_data;
            end case;
        else
            assembled_data <= dc_resp_data;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Aligned Read Right-Justify
    ---------------------------------------------------------------------------
    process(all)
        variable v_size   : std_logic_vector(1 downto 0);
        variable v_offset : std_logic_vector(1 downto 0);
    begin
        -- Default: use current request in IDLE fast-path, latched otherwise
        if state = ST_IDLE then
            v_size   := req_size;
            v_offset := req_addr(1 downto 0);
        else
            v_size   := size_r;
            v_offset := offset_r;
        end if;

        resp_size   <= v_size;
        resp_offset <= v_offset;

        case v_size is
            when "00" =>  -- Byte
                case v_offset is
                    when "00"   => aligned_data <= x"000000" & dc_resp_data(7 downto 0);
                    when "01"   => aligned_data <= x"000000" & dc_resp_data(15 downto 8);
                    when "10"   => aligned_data <= x"000000" & dc_resp_data(23 downto 16);
                    when others => aligned_data <= x"000000" & dc_resp_data(31 downto 24);
                end case;
            when "01" =>  -- Word
                case v_offset is
                    when "00"   => aligned_data <= x"0000" & dc_resp_data(15 downto 0);
                    when "01"   => aligned_data <= x"0000" & dc_resp_data(23 downto 8);
                    when "10"   => aligned_data <= x"0000" & dc_resp_data(31 downto 16);
                    when others => aligned_data <= x"0000" & dc_resp_data(15 downto 0);
                end case;
            when others =>  -- Dword (aligned)
                aligned_data <= dc_resp_data;
        end case;
    end process;

    ---------------------------------------------------------------------------
    -- Main FSM
    ---------------------------------------------------------------------------
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                state <= ST_IDLE;
                addr_r <= (others => '0');
                data_r <= (others => '0');
                strb_r <= "0000";
                size_r <= "00";
                is_write_r <= '0';
                lock_r <= '0';
                offset_r <= "00";
                first_data_r <= (others => '0');
            else
                case state is
                    when ST_IDLE =>
                        if req_valid = '1' then
                            -- synthesis translate_off
                            report "MAC: ST_IDLE req_valid addr=" & to_hstring(req_addr) &
                                   " lock=" & std_logic'image(req_lock) &
                                   " is_write=" & std_logic'image(req_is_write);
                            -- synthesis translate_on
                            -- Latch request parameters
                            addr_r <= req_addr;
                            data_r <= req_data;
                            strb_r <= req_strb;
                            size_r <= req_size;
                            is_write_r <= req_is_write;
                            lock_r <= req_lock;
                            offset_r <= req_addr(1 downto 0);

                            if needs_split = '1' then
                                -- Split transaction needed
                                state <= ST_SPLIT_FIRST;
                            elsif dc_resp_ready = '1' then
                                -- Fast path: aligned with same-cycle response (cache hit)
                                -- Stay in IDLE, transaction already complete
                                state <= ST_IDLE;
                            else
                                -- Aligned but no same-cycle response: wait
                                state <= ST_ALIGNED_WAIT;
                            end if;
                        end if;

                    when ST_ALIGNED_WAIT =>
                        -- Wait for dcache response
                        if dc_resp_ready = '1' then
                            state <= ST_IDLE;
                        end if;

                    when ST_SPLIT_FIRST =>
                        -- First part issued, wait for response
                        state <= ST_SPLIT_FIRST_WAIT;

                    when ST_SPLIT_FIRST_WAIT =>
                        if dc_resp_ready = '1' then
                            -- Save first read data for assembly
                            if is_write_r = '0' then
                                first_data_r <= dc_resp_data;
                            end if;
                            state <= ST_SPLIT_SECOND;
                        end if;

                    when ST_SPLIT_SECOND =>
                        -- Second part issued, wait for response
                        state <= ST_SPLIT_SECOND_WAIT;

                    when ST_SPLIT_SECOND_WAIT =>
                        if dc_resp_ready = '1' then
                            state <= ST_IDLE;
                        end if;
                end case;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Output Generation
    ---------------------------------------------------------------------------

    -- Ready to accept new request only when idle
    req_ready <= '1' when state = ST_IDLE else '0';

    -- Response valid when completing a transaction
    -- Fast path: aligned request with same-cycle response (cache hit)
    -- Normal path: waiting in ST_ALIGNED_WAIT or ST_SPLIT_SECOND_WAIT
    resp_valid <= '1' when (state = ST_IDLE and req_valid = '1' and needs_split = '0' and dc_resp_ready = '1') or
                           (state = ST_ALIGNED_WAIT and dc_resp_ready = '1') or
                           (state = ST_SPLIT_SECOND_WAIT and dc_resp_ready = '1') else '0';

    -- Response data: right-justified for aligned, assembled for split
    resp_data <= assembled_data when state = ST_SPLIT_SECOND_WAIT else aligned_data;

    -- Response is_write: use latched value for non-IDLE states, current request for IDLE fast path
    resp_is_write <= req_is_write when state = ST_IDLE else is_write_r;

    -- DCache LOCK: pass through from latched request (or direct in fast path)
    dc_req_lock <= req_lock when state = ST_IDLE else lock_r;

    -- DCache request generation
    process(all)
    begin
        -- Defaults
        dc_req_valid <= '0';
        dc_req_addr <= (others => '0');
        dc_req_data <= (others => '0');
        dc_req_strb <= "0000";
        dc_req_is_write <= '0';

        case state is
            when ST_IDLE =>
                -- Pass through request for aligned, defer split to ST_SPLIT_FIRST
                if req_valid = '1' and needs_split = '0' then
                    -- Aligned: issue request immediately with byte-lane steering
                    dc_req_valid <= '1';
                    dc_req_is_write <= req_is_write;
                    dc_req_addr <= req_addr(31 downto 2) & "00";
                    dc_req_data <= steered_data;
                    dc_req_strb <= steered_strb;
                end if;
                -- For split: don't issue in ST_IDLE, wait for ST_SPLIT_FIRST

            when ST_ALIGNED_WAIT =>
                -- Keep request asserted until response
                -- Reuse steered_data/steered_strb (MUXed to latched inputs in non-IDLE)
                if dc_resp_ready = '0' then
                    dc_req_valid <= '1';
                    dc_req_addr <= addr_r(31 downto 2) & "00";
                    dc_req_is_write <= is_write_r;
                    dc_req_data <= steered_data;
                    dc_req_strb <= steered_strb;
                end if;

            when ST_SPLIT_FIRST | ST_SPLIT_FIRST_WAIT =>
                -- First part of split transaction
                if dc_resp_ready = '0' or state = ST_SPLIT_FIRST then
                    dc_req_valid <= '1';
                    dc_req_addr <= addr_r(31 downto 2) & "00";
                    dc_req_data <= first_wdata;
                    dc_req_strb <= first_strb;
                    dc_req_is_write <= is_write_r;
                end if;

            when ST_SPLIT_SECOND | ST_SPLIT_SECOND_WAIT =>
                -- Second part: next dword-aligned address
                if dc_resp_ready = '0' or state = ST_SPLIT_SECOND then
                    dc_req_valid <= '1';
                    dc_req_addr <= std_logic_vector(unsigned(addr_r(31 downto 2) & "00") + 4);
                    dc_req_data <= second_wdata;
                    dc_req_strb <= second_strb;
                    dc_req_is_write <= is_write_r;
                end if;
        end case;
    end process;

end architecture rtl;
