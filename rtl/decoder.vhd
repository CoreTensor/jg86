-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 Decoder (Front-End)
-- VHDL-2008
--
-- Handles instruction fetch, prefix scanning, ModR/M decode, and immediate/displacement
-- fetch. Outputs decoded instructions to the decoded FIFO for execution by the back-end.
--
-- Uses ifetch_buffer for instruction bytes (16-byte lookahead).
-- Consumes variable bytes per instruction phase via consume_en/consume_bytes.
--
-- FSM States:
--   FE_IDLE         - Waiting for backend ready / FIFO space
--   FE_BUFFER_WAIT  - Wait for sufficient bytes in ifetch_buffer
--   FE_PREFIX_SCAN  - Scan for prefix bytes
--   FE_DECODE_WAIT  - Wait for decode ROM latency
--   FE_FETCH_MODRM  - Process ModR/M byte from buffer
--   FE_FETCH_SIB    - Process SIB byte from buffer
--   FE_FETCH_DISP   - Process displacement bytes
--   FE_FETCH_IMM    - Process immediate bytes
--   FE_OUTPUT       - Push decoded instruction to FIFO

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;
use work.decode_pkg.all;
use work.frontend_pkg.all;
use work.uop_pkg.all;

entity decoder is
    generic (
        -- Reset EIP value (Intel-spec: 0x0000FFF0, test harness: 0x00000000)
        G_RESET_EIP : std_logic_vector(31 downto 0) := x"0000FFF0"
    );
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        ---------------------------------------------------------------------------
        -- Control Interface (from execute_core)
        ---------------------------------------------------------------------------
        flush           : in  std_logic;                    -- Flush on branch/exception
        redirect_eip    : in  word_t;                       -- New EIP after branch
        redirect_valid  : in  std_logic;                    -- Redirect valid
        stall           : in  std_logic;                    -- Backend stall (FIFO full)

        ---------------------------------------------------------------------------
        -- Decoded FIFO Interface (output)
        ---------------------------------------------------------------------------
        fifo_wr_en      : out std_logic;                    -- Write to decoded FIFO
        fifo_wr_data    : out decoded_instr_t;              -- Decoded instruction
        fifo_wr_ack     : in  std_logic;                    -- Write acknowledged by FIFO
        fifo_full       : in  std_logic;                    -- FIFO full

        ---------------------------------------------------------------------------
        -- Instruction Fetch Buffer Interface (from ifetch_buffer)
        ---------------------------------------------------------------------------
        ifbuf_data        : in  std_logic_vector(119 downto 0);  -- 15-byte lookahead
        ifbuf_valid_bytes : in  unsigned(5 downto 0);            -- 0..32 bytes available
        ifbuf_consume_bytes : out unsigned(3 downto 0);          -- bytes to consume (0-15)
        ifbuf_consume_en  : out std_logic;                       -- consume strobe
        ifbuf_consume_ack : in  std_logic;                       -- consume acknowledged

        ---------------------------------------------------------------------------
        -- Decode ROM Interface
        ---------------------------------------------------------------------------
        decode_addr     : out decode_addr_t;                -- Decode ROM address
        decode_data     : in  decode_entry_t;               -- Decode ROM data
        decode_mode_16  : out std_logic;                    -- 16-bit mode select

        ---------------------------------------------------------------------------
        -- Configuration (from control registers)
        ---------------------------------------------------------------------------
        cs_db           : in  std_logic;                    -- CS.D bit (default operand size)
        cpu_mode        : in  std_logic;                    -- 0=real, 1=protected

        ---------------------------------------------------------------------------
        -- Debug/Status
        ---------------------------------------------------------------------------
        eip_out         : out word_t;                       -- Current EIP
        halted_in       : in  std_logic;                    -- CPU halted

        ---------------------------------------------------------------------------
        -- Exception Output
        ---------------------------------------------------------------------------
        ud_error        : out std_logic                     -- Invalid opcode detected
    );
end entity decoder;

architecture rtl of decoder is

    ---------------------------------------------------------------------------
    -- FSM State (updated for buffer-based fetch)
    ---------------------------------------------------------------------------
    type decoder_state_t is (
        FE_IDLE,            -- Waiting for backend ready
        FE_BUFFER_WAIT,     -- Wait for sufficient bytes in buffer
        FE_CONSUME_WAIT,    -- Wait for buffer to update after consume
        FE_PREFIX_SCAN,     -- Scan for prefix bytes
        FE_DECODE,          -- Wait for ROM address to propagate
        FE_DECODE_WAIT,     -- Wait for decode ROM output to be valid
        FE_FETCH_MODRM,     -- Process ModR/M byte from buffer
        FE_FETCH_SIB,       -- Process SIB byte from buffer
        FE_FETCH_DISP,      -- Process displacement bytes
        FE_FETCH_IMM,       -- Process immediate bytes
        FE_OUTPUT           -- Output decoded instruction to FIFO
    );

    signal state : decoder_state_t := FE_IDLE;
    signal return_state : decoder_state_t := FE_IDLE;  -- State to return to after consume wait

    ---------------------------------------------------------------------------
    -- Instruction Pointer
    ---------------------------------------------------------------------------
    signal eip_r : word_t := (others => '0');

    ---------------------------------------------------------------------------
    -- Prefix Accumulator
    ---------------------------------------------------------------------------
    signal prefix_seg_override : seg_addr_t := SEG_NONE;
    signal prefix_op_size      : std_logic := '0';
    signal prefix_addr_size    : std_logic := '0';
    signal prefix_rep          : std_logic := '0';
    signal prefix_repne        : std_logic := '0';
    signal prefix_lock         : std_logic := '0';

    ---------------------------------------------------------------------------
    -- Instruction Bytes (fetched from buffer)
    ---------------------------------------------------------------------------
    signal opcode_r    : byte_t := (others => '0');
    signal opcode2_r   : byte_t := (others => '0');
    signal modrm_r     : byte_t := (others => '0');
    signal sib_r       : byte_t := (others => '0');
    signal disp_r      : word_t := (others => '0');
    signal imm_r       : word_t := (others => '0');
    signal is_twobyte  : std_logic := '0';

    ---------------------------------------------------------------------------
    -- Decode State
    ---------------------------------------------------------------------------
    signal instr_start_eip : word_t := (others => '0');  -- Start address of current instruction
    signal byte_offset : unsigned(3 downto 0) := (others => '0');
    signal has_modrm   : std_logic := '0';
    signal has_sib     : std_logic := '0';
    signal has_disp    : std_logic := '0';
    signal has_imm     : std_logic := '0';
    signal disp_size   : unsigned(2 downto 0) := (others => '0');  -- 0, 1, 2, 4
    signal imm_size    : unsigned(2 downto 0) := (others => '0');  -- 0, 1, 2, 4
    signal bytes_needed: unsigned(3 downto 0) := (others => '0');  -- Bytes needed in current state
    signal consume_wait_skip : std_logic := '0';  -- Skip first cycle in FE_CONSUME_WAIT
    signal dec_entry_r : decode_entry_t := (others => '0');  -- Latched decode entry

    ---------------------------------------------------------------------------
    -- ModR/M Decode (combinatorial from modrm_r)
    ---------------------------------------------------------------------------
    signal modrm_mod   : std_logic_vector(1 downto 0) := (others => '0');
    signal modrm_reg   : std_logic_vector(2 downto 0) := (others => '0');
    signal modrm_rm    : std_logic_vector(2 downto 0) := (others => '0');
    signal modrm_is_reg: std_logic := '0';

    ---------------------------------------------------------------------------
    -- Effective operand/address size
    ---------------------------------------------------------------------------
    signal eff_op_size_16  : std_logic := '0';
    signal eff_addr_size_16: std_logic := '0';

    ---------------------------------------------------------------------------
    -- Consume Control
    ---------------------------------------------------------------------------
    signal consume_en_r    : std_logic := '0';
    signal consume_bytes_r : unsigned(3 downto 0) := (others => '0');

    ---------------------------------------------------------------------------
    -- Output Register
    ---------------------------------------------------------------------------
    signal decoded_out : decoded_instr_t := DECODED_INSTR_RESET;
    signal fifo_wr_en_r: std_logic := '0';
    signal ud_error_r  : std_logic := '0';  -- Invalid opcode detected

    ---------------------------------------------------------------------------
    -- Decode ROM Field Extraction (combinatorial)
    ---------------------------------------------------------------------------
    signal dec_has_modrm  : std_logic := '0';
    signal dec_has_imm    : std_logic := '0';
    signal dec_imm_size   : std_logic_vector(1 downto 0) := (others => '0');
    signal dec_op_typ     : std_logic_vector(1 downto 0) := (others => '0');
    signal eff_op_typ     : std_logic_vector(1 downto 0) := (others => '0');  -- Adjusted for operand size prefix
    signal dec_next_fetch : std_logic_vector(3 downto 0) := (others => '0');
    signal dec_ucode_entry: std_logic_vector(6 downto 0) := (others => '0');

    ---------------------------------------------------------------------------
    -- Helper: Extract byte from ifbuf_data at given offset
    ---------------------------------------------------------------------------
    function get_buf_byte(buf : std_logic_vector(119 downto 0); offset : natural) return byte_t is
    begin
        if offset < 15 then
            return buf(offset * 8 + 7 downto offset * 8);
        else
            return x"00";
        end if;
    end function;

    ---------------------------------------------------------------------------
    -- FPU Decode Result Record
    ---------------------------------------------------------------------------
    type fpu_decode_t is record
        alu_op      : fpu_alu_op_t;
        st_idx      : std_logic_vector(2 downto 0);
        pop_count   : std_logic_vector(1 downto 0);
        swap_ops    : std_logic;
        dst_st0     : std_logic;
        cmp_eflags  : std_logic;  -- FCOMI/FUCOMI: write result to EFLAGS
        fcmov_cond  : std_logic_vector(2 downto 0);
        mem_size    : std_logic_vector(3 downto 0);
    end record;

    constant FPU_DECODE_DEFAULT : fpu_decode_t := (
        alu_op     => FPU_OP_NOP,
        st_idx     => "000",
        pop_count  => "00",
        swap_ops   => '0',
        dst_st0    => '1',
        cmp_eflags => '0',
        fcmov_cond => "000",
        mem_size   => FPU_MEM_SIZE_32FP
    );

    ---------------------------------------------------------------------------
    -- Helper: Decode FPU register-form instructions (modrm_mod = "11")
    ---------------------------------------------------------------------------
    function decode_fpu_reg(
        opcode     : byte_t;
        modrm      : byte_t;
        mreg       : std_logic_vector(2 downto 0);
        mrm        : std_logic_vector(2 downto 0)
    ) return fpu_decode_t is
        variable r : fpu_decode_t := FPU_DECODE_DEFAULT;
    begin
        r.st_idx := mrm;  -- Default: ST(i) from modrm_rm

        case opcode is
            when x"D8" =>
                -- D8 reg: FADD/FMUL/FCOM/FCOMP/FSUB/FSUBR/FDIV/FDIVR ST(0),ST(i)
                case mreg is
                    when "000" => r.alu_op := FPU_OP_ADD;
                    when "001" => r.alu_op := FPU_OP_MUL;
                    when "010" => r.alu_op := FPU_OP_CMP;
                    when "011" => r.alu_op := FPU_OP_CMP; r.pop_count := "01";
                    when "100" => r.alu_op := FPU_OP_SUB;
                    when "101" => r.alu_op := FPU_OP_SUB; r.swap_ops := '1';
                    when "110" => r.alu_op := FPU_OP_DIV;
                    when "111" => r.alu_op := FPU_OP_DIV; r.swap_ops := '1';
                    when others => null;
                end case;

            when x"D9" =>
                case modrm is
                    when x"C0" | x"C1" | x"C2" | x"C3" | x"C4" | x"C5" | x"C6" | x"C7" =>
                        r.alu_op := FPU_OP_FLDST;  -- FLD ST(i)
                    when x"C8" | x"C9" | x"CA" | x"CB" | x"CC" | x"CD" | x"CE" | x"CF" =>
                        r.alu_op := FPU_OP_FXCH;
                    when x"D0" => r.alu_op := FPU_OP_NOP;     -- FNOP
                    when x"E0" => r.alu_op := FPU_OP_NEG;     -- FCHS
                    when x"E1" => r.alu_op := FPU_OP_ABS;     -- FABS
                    when x"E4" => r.alu_op := FPU_OP_TST;  -- FTST: compare ST(0) with 0.0
                    when x"E5" => r.alu_op := FPU_OP_XEXAM;   -- FXAM
                    when x"E8" => r.alu_op := FPU_OP_FLD1;    -- FLD1
                    when x"E9" => r.alu_op := FPU_OP_FLDL2T;  -- FLDL2T
                    when x"EA" => r.alu_op := FPU_OP_FLDL2E;  -- FLDL2E
                    when x"EB" => r.alu_op := FPU_OP_FLDPI;   -- FLDPI
                    when x"EC" => r.alu_op := FPU_OP_FLDLG2;  -- FLDLG2
                    when x"ED" => r.alu_op := FPU_OP_FLDLN2;  -- FLDLN2
                    when x"EE" => r.alu_op := FPU_OP_FLDZ;    -- FLDZ
                    when x"F0" => r.alu_op := FPU_OP_F2XM1;
                    when x"F1" => r.alu_op := FPU_OP_FYL2X;
                    when x"F2" => r.alu_op := FPU_OP_FPTAN;
                    when x"F3" => r.alu_op := FPU_OP_FPATAN;
                    when x"F4" => r.alu_op := FPU_OP_FXTRACT;
                    when x"F5" => r.alu_op := FPU_OP_FPREM1;
                    when x"F6" => r.alu_op := FPU_OP_DECSTP;
                    when x"F7" => r.alu_op := FPU_OP_INCSTP;
                    when x"F8" => r.alu_op := FPU_OP_FPREM;
                    when x"F9" => r.alu_op := FPU_OP_FYL2XP1;
                    when x"FA" => r.alu_op := FPU_OP_SQRT;
                    when x"FB" => r.alu_op := FPU_OP_FSINCOS;
                    when x"FC" => r.alu_op := FPU_OP_FRNDINT;
                    when x"FD" => r.alu_op := FPU_OP_FSCALE;
                    when x"FE" => r.alu_op := FPU_OP_FSIN;
                    when x"FF" => r.alu_op := FPU_OP_FCOS;
                    when others => null;
                end case;

            when x"DA" =>
                if modrm = x"E9" then
                    -- FUCOMPP
                    r.alu_op := FPU_OP_CMP;
                    r.pop_count := "10";
                    r.st_idx := "001";
                elsif modrm(7 downto 5) = "110" then
                    -- FCMOVB/E/BE/U
                    r.alu_op := FPU_OP_FCMOV;
                    r.fcmov_cond := modrm(5 downto 3);
                end if;

            when x"DB" =>
                if modrm(7 downto 5) = "110" then
                    -- FCMOVNB/NE/NBE/NU
                    r.alu_op := FPU_OP_FCMOV;
                    r.fcmov_cond := "1" & modrm(4 downto 3);
                elsif modrm = x"E2" then
                    -- FCLEX/FNCLEX
                    r.alu_op := FPU_OP_FCLEX;
                elsif modrm = x"E3" then
                    -- FINIT/FNINIT
                    r.alu_op := FPU_OP_FINIT;
                elsif modrm(7 downto 3) = "11101" then
                    -- FUCOMI ST(0), ST(i) - compare, write EFLAGS
                    r.alu_op := FPU_OP_CMP;
                    r.st_idx := modrm(2 downto 0);
                    r.cmp_eflags := '1';
                elsif modrm(7 downto 3) = "11110" then
                    -- FCOMI ST(0), ST(i) - compare, write EFLAGS
                    r.alu_op := FPU_OP_CMP;
                    r.st_idx := modrm(2 downto 0);
                    r.cmp_eflags := '1';
                end if;

            when x"DC" =>
                -- DC reg: result to ST(i)
                r.dst_st0 := '0';
                case mreg is
                    when "000" => r.alu_op := FPU_OP_ADD;
                    when "001" => r.alu_op := FPU_OP_MUL;
                    when "010" => r.alu_op := FPU_OP_CMP; r.dst_st0 := '1';
                    when "011" => r.alu_op := FPU_OP_CMP; r.pop_count := "01"; r.dst_st0 := '1';
                    when "100" => r.alu_op := FPU_OP_SUB;  -- FSUBR
                    when "101" => r.alu_op := FPU_OP_SUB; r.swap_ops := '1';  -- FSUB
                    when "110" => r.alu_op := FPU_OP_DIV;  -- FDIVR
                    when "111" => r.alu_op := FPU_OP_DIV; r.swap_ops := '1';  -- FDIV
                    when others => null;
                end case;

            when x"DD" =>
                case mreg is
                    when "000" => r.alu_op := FPU_OP_FFREE;
                    when "100" => r.alu_op := FPU_OP_CMP;  -- FUCOM
                    when "101" => r.alu_op := FPU_OP_CMP; r.pop_count := "01";  -- FUCOMP
                    when others => null;
                end case;

            when x"DE" =>
                -- DE reg: pop after, result to ST(i)
                r.pop_count := "01";
                r.dst_st0 := '0';
                if modrm = x"D9" then
                    -- FCOMPP
                    r.alu_op := FPU_OP_CMP;
                    r.pop_count := "10";
                    r.st_idx := "001";
                    r.dst_st0 := '1';
                else
                    case mreg is
                        when "000" => r.alu_op := FPU_OP_ADD;
                        when "001" => r.alu_op := FPU_OP_MUL; r.swap_ops := '1';
                        when "010" | "011" => r.alu_op := FPU_OP_CMP; r.dst_st0 := '1';
                        when "100" => r.alu_op := FPU_OP_SUB;  -- FSUBRP
                        when "101" => r.alu_op := FPU_OP_SUB; r.swap_ops := '1';  -- FSUBP
                        when "110" => r.alu_op := FPU_OP_DIV;  -- FDIVRP
                        when "111" => r.alu_op := FPU_OP_DIV; r.swap_ops := '1';  -- FDIVP
                        when others => null;
                    end case;
                end if;

            when x"DF" =>
                -- DF reg: FNSTSW AX, FUCOMIP, FCOMIP
                if modrm = x"E0" then
                    -- FNSTSW AX: Store status word to AX
                    r.alu_op := FPU_OP_FSTSW_AX;
                elsif modrm(7 downto 3) = "11101" then
                    -- FUCOMIP ST(0), ST(i) - compare and pop, set EFLAGS
                    r.alu_op := FPU_OP_CMP;
                    r.pop_count := "01";
                    r.st_idx := modrm(2 downto 0);
                    r.cmp_eflags := '1';
                elsif modrm(7 downto 3) = "11110" then
                    -- FCOMIP ST(0), ST(i) - compare and pop, set EFLAGS
                    r.alu_op := FPU_OP_CMP;
                    r.pop_count := "01";
                    r.st_idx := modrm(2 downto 0);
                    r.cmp_eflags := '1';
                end if;

            when others =>
                null;
        end case;

        return r;
    end function;

    ---------------------------------------------------------------------------
    -- Helper: Decode FPU memory-form instructions (modrm_mod != "11")
    -- Maps opcode and modrm.reg to FPU operation for memory operands
    ---------------------------------------------------------------------------
    function decode_fpu_mem(
        opcode     : byte_t;
        mreg       : std_logic_vector(2 downto 0)
    ) return fpu_decode_t is
        variable r : fpu_decode_t := FPU_DECODE_DEFAULT;
    begin
        case opcode is
            when x"D8" =>
                -- D8 mem: FADD/FMUL/FCOM/FCOMP/FSUB/FSUBR/FDIV/FDIVR m32fp
                r.mem_size := FPU_MEM_SIZE_32FP;
                case mreg is
                    when "000" => r.alu_op := FPU_OP_ADD;
                    when "001" => r.alu_op := FPU_OP_MUL;
                    when "010" => r.alu_op := FPU_OP_CMP;
                    when "011" => r.alu_op := FPU_OP_CMP; r.pop_count := "01";
                    when "100" => r.alu_op := FPU_OP_SUB;
                    when "101" => r.alu_op := FPU_OP_SUB; r.swap_ops := '1';  -- FSUBR
                    when "110" => r.alu_op := FPU_OP_DIV;
                    when "111" => r.alu_op := FPU_OP_DIV; r.swap_ops := '1';  -- FDIVR
                    when others => null;
                end case;

            when x"D9" =>
                -- D9 mem: FLD/FST/FSTP m32fp, FLDENV/FLDCW/FNSTENV/FNSTCW
                case mreg is
                    when "000" => r.alu_op := FPU_OP_FLD;  r.mem_size := FPU_MEM_SIZE_32FP;  -- FLD m32fp
                    when "010" => r.alu_op := FPU_OP_FST;  r.mem_size := FPU_MEM_SIZE_32FP;  -- FST m32fp
                    when "011" => r.alu_op := FPU_OP_FSTP; r.mem_size := FPU_MEM_SIZE_32FP;  -- FSTP m32fp
                    when "100" => r.alu_op := FPU_OP_FLDENV; r.mem_size := FPU_MEM_SIZE_28ENV;  -- FLDENV (32-bit default)
                    when "101" => r.alu_op := FPU_OP_FLDCW;  r.mem_size := FPU_MEM_SIZE_16INT;  -- FLDCW (16-bit)
                    when "110" => r.alu_op := FPU_OP_FSTENV; r.mem_size := FPU_MEM_SIZE_28ENV;  -- FNSTENV (32-bit default)
                    when "111" => r.alu_op := FPU_OP_FSTCW;  r.mem_size := FPU_MEM_SIZE_16INT;  -- FNSTCW (16-bit)
                    when others => null;
                end case;

            when x"DA" =>
                -- DA mem: FIADD/FIMUL/FICOM/FICOMP/FISUB/FISUBR/FIDIV/FIDIVR m32int
                r.mem_size := FPU_MEM_SIZE_32INT;
                case mreg is
                    when "000" => r.alu_op := FPU_OP_ADD;      -- FIADD (int->fp then add)
                    when "001" => r.alu_op := FPU_OP_MUL;      -- FIMUL
                    when "010" => r.alu_op := FPU_OP_CMP;      -- FICOM
                    when "011" => r.alu_op := FPU_OP_CMP; r.pop_count := "01";  -- FICOMP
                    when "100" => r.alu_op := FPU_OP_SUB;      -- FISUB
                    when "101" => r.alu_op := FPU_OP_SUB; r.swap_ops := '1';  -- FISUBR
                    when "110" => r.alu_op := FPU_OP_DIV;      -- FIDIV
                    when "111" => r.alu_op := FPU_OP_DIV; r.swap_ops := '1';  -- FIDIVR
                    when others => null;
                end case;

            when x"DB" =>
                -- DB mem: FILD/FIST/FISTP m32int, FLD/FSTP m80fp
                case mreg is
                    when "000" => r.alu_op := FPU_OP_FILD;  r.mem_size := FPU_MEM_SIZE_32INT;  -- FILD m32int
                    when "010" => r.alu_op := FPU_OP_FIST;  r.mem_size := FPU_MEM_SIZE_32INT;  -- FIST m32int
                    when "011" => r.alu_op := FPU_OP_FISTP; r.mem_size := FPU_MEM_SIZE_32INT;  -- FISTP m32int
                    when "101" => r.alu_op := FPU_OP_FLD;   r.mem_size := FPU_MEM_SIZE_80FP;   -- FLD m80fp
                    when "111" => r.alu_op := FPU_OP_FSTP;  r.mem_size := FPU_MEM_SIZE_80FP;   -- FSTP m80fp
                    when others => null;
                end case;

            when x"DC" =>
                -- DC mem: FADD/FMUL/FCOM/FCOMP/FSUB/FSUBR/FDIV/FDIVR m64fp
                r.mem_size := FPU_MEM_SIZE_64FP;
                case mreg is
                    when "000" => r.alu_op := FPU_OP_ADD;
                    when "001" => r.alu_op := FPU_OP_MUL;
                    when "010" => r.alu_op := FPU_OP_CMP;
                    when "011" => r.alu_op := FPU_OP_CMP; r.pop_count := "01";
                    when "100" => r.alu_op := FPU_OP_SUB;
                    when "101" => r.alu_op := FPU_OP_SUB; r.swap_ops := '1';  -- FSUBR
                    when "110" => r.alu_op := FPU_OP_DIV;
                    when "111" => r.alu_op := FPU_OP_DIV; r.swap_ops := '1';  -- FDIVR
                    when others => null;
                end case;

            when x"DD" =>
                -- DD mem: FLD/FST/FSTP m64fp, FRSTOR/FNSAVE/FNSTSW
                case mreg is
                    when "000" => r.alu_op := FPU_OP_FLD;    r.mem_size := FPU_MEM_SIZE_64FP;   -- FLD m64fp
                    when "010" => r.alu_op := FPU_OP_FST;    r.mem_size := FPU_MEM_SIZE_64FP;   -- FST m64fp
                    when "011" => r.alu_op := FPU_OP_FSTP;   r.mem_size := FPU_MEM_SIZE_64FP;   -- FSTP m64fp
                    when "100" => r.alu_op := FPU_OP_FRSTOR; r.mem_size := FPU_MEM_SIZE_108SAV; -- FRSTOR (32-bit default)
                    when "110" => r.alu_op := FPU_OP_FSAVE;  r.mem_size := FPU_MEM_SIZE_108SAV; -- FNSAVE (32-bit default)
                    when "111" => r.alu_op := FPU_OP_FSTSW;  r.mem_size := FPU_MEM_SIZE_16INT;  -- FNSTSW m16
                    when others => null;
                end case;

            when x"DE" =>
                -- DE mem: FIADD/FIMUL/FICOM/FICOMP/FISUB/FISUBR/FIDIV/FIDIVR m16int
                r.mem_size := FPU_MEM_SIZE_16INT;
                case mreg is
                    when "000" => r.alu_op := FPU_OP_ADD;      -- FIADD
                    when "001" => r.alu_op := FPU_OP_MUL;      -- FIMUL
                    when "010" => r.alu_op := FPU_OP_CMP;      -- FICOM
                    when "011" => r.alu_op := FPU_OP_CMP; r.pop_count := "01";  -- FICOMP
                    when "100" => r.alu_op := FPU_OP_SUB;      -- FISUB
                    when "101" => r.alu_op := FPU_OP_SUB; r.swap_ops := '1';  -- FISUBR
                    when "110" => r.alu_op := FPU_OP_DIV;      -- FIDIV
                    when "111" => r.alu_op := FPU_OP_DIV; r.swap_ops := '1';  -- FIDIVR
                    when others => null;
                end case;

            when x"DF" =>
                -- DF mem: FILD/FIST/FISTP m16int/m64int, FBLD/FBSTP m80bcd
                case mreg is
                    when "000" => r.alu_op := FPU_OP_FILD;  r.mem_size := FPU_MEM_SIZE_16INT;  -- FILD m16int
                    when "010" => r.alu_op := FPU_OP_FIST;  r.mem_size := FPU_MEM_SIZE_16INT;  -- FIST m16int
                    when "011" => r.alu_op := FPU_OP_FISTP; r.mem_size := FPU_MEM_SIZE_16INT;  -- FISTP m16int
                    when "100" => r.alu_op := FPU_OP_FBLD;  r.mem_size := FPU_MEM_SIZE_80BCD;  -- FBLD m80bcd
                    when "101" => r.alu_op := FPU_OP_FILD;  r.mem_size := FPU_MEM_SIZE_64INT;  -- FILD m64int
                    when "110" => r.alu_op := FPU_OP_FBSTP; r.mem_size := FPU_MEM_SIZE_80BCD;  -- FBSTP m80bcd
                    when "111" => r.alu_op := FPU_OP_FISTP; r.mem_size := FPU_MEM_SIZE_64INT;  -- FISTP m64int
                    when others => null;
                end case;

            when others =>
                null;
        end case;

        return r;
    end function;

begin

    ---------------------------------------------------------------------------
    -- Effective Size Calculation
    ---------------------------------------------------------------------------
    -- Operand size: XOR CS.D with prefix_op_size
    eff_op_size_16 <= (not cs_db) xor prefix_op_size;
    -- Address size: XOR CS.D with prefix_addr_size
    eff_addr_size_16 <= (not cs_db) xor prefix_addr_size;

    ---------------------------------------------------------------------------
    -- Decode ROM Output
    ---------------------------------------------------------------------------
    decode_mode_16 <= eff_op_size_16;

    ---------------------------------------------------------------------------
    -- Decode ROM Field Extraction
    ---------------------------------------------------------------------------
    dec_has_modrm   <= decode_data(0);
    dec_has_imm     <= decode_data(1);
    dec_imm_size    <= decode_data(3 downto 2);
    dec_op_typ      <= decode_data(DEC_OP_TYP_HI downto DEC_OP_TYP_LO);
    dec_next_fetch  <= decode_data(DEC_NEXT_FETCH_HI downto DEC_NEXT_FETCH_LO);
    dec_ucode_entry <= decode_data(DEC_UCODE_HI downto DEC_UCODE_LO);

    ---------------------------------------------------------------------------
    -- Effective op_typ considering operand size prefix (66h)
    -- Byte operations stay as-is, word/dword swap based on eff_op_size_16
    ---------------------------------------------------------------------------
    eff_op_typ <= dec_op_typ when dec_op_typ = OP_TYP_BYTE else
                  OP_TYP_WORD when eff_op_size_16 = '1' else
                  OP_TYP_DWORD;

    ---------------------------------------------------------------------------
    -- ModR/M Field Extraction (combinatorial)
    ---------------------------------------------------------------------------
    modrm_mod    <= modrm_r(7 downto 6);
    modrm_reg    <= modrm_r(5 downto 3);
    modrm_rm     <= modrm_r(2 downto 0);
    modrm_is_reg <= '1' when modrm_mod = "11" else '0';

    ---------------------------------------------------------------------------
    -- Output Assignments
    ---------------------------------------------------------------------------
    eip_out      <= eip_r;
    fifo_wr_en   <= fifo_wr_en_r;
    fifo_wr_data <= decoded_out;
    ifbuf_consume_en <= consume_en_r;
    ifbuf_consume_bytes <= consume_bytes_r;
    ud_error     <= ud_error_r;

    ---------------------------------------------------------------------------
    -- Decode ROM Address
    ---------------------------------------------------------------------------
    decode_addr <= "1" & opcode2_r when is_twobyte = '1' else
                   "0" & opcode_r;

    ---------------------------------------------------------------------------
    -- Main FSM
    ---------------------------------------------------------------------------
    process(clk)
        variable buf_byte : byte_t;
        variable buf_byte2 : byte_t;
        variable buf_byte3 : byte_t;
        variable buf_byte4 : byte_t;
        variable fpu_dec : fpu_decode_t;

        procedure consume_prefix_byte is
        begin
            consume_en_r <= '1';
            consume_bytes_r <= to_unsigned(1, 4);
            eip_r <= std_logic_vector(unsigned(eip_r) + 1);
            byte_offset <= byte_offset + 1;
            bytes_needed <= to_unsigned(1, 4);
            return_state <= FE_PREFIX_SCAN;
            consume_wait_skip <= '1';
            state <= FE_CONSUME_WAIT;
        end procedure;
    begin
        if rising_edge(clk) then
            if rst = '1' then
                state <= FE_IDLE;
                eip_r <= G_RESET_EIP;  -- Configurable reset EIP
                opcode_r <= (others => '0');
                opcode2_r <= (others => '0');
                modrm_r <= (others => '0');
                sib_r <= (others => '0');
                disp_r <= (others => '0');
                imm_r <= (others => '0');
                is_twobyte <= '0';
                prefix_seg_override <= SEG_NONE;
                prefix_op_size <= '0';
                prefix_addr_size <= '0';
                prefix_rep <= '0';
                prefix_repne <= '0';
                prefix_lock <= '0';
                byte_offset <= (others => '0');
                has_modrm <= '0';
                has_sib <= '0';
                has_disp <= '0';
                has_imm <= '0';
                disp_size <= (others => '0');
                imm_size <= (others => '0');
                bytes_needed <= (others => '0');
                consume_en_r <= '0';
                consume_bytes_r <= (others => '0');
                consume_wait_skip <= '0';
                fifo_wr_en_r <= '0';
                ud_error_r <= '0';
                decoded_out <= DECODED_INSTR_RESET;

            elsif flush = '1' then
                -- Flush: reset to idle, redirect EIP
                state <= FE_IDLE;
                if redirect_valid = '1' then
                    eip_r <= redirect_eip;
                end if;
                prefix_seg_override <= SEG_NONE;
                prefix_op_size <= '0';
                prefix_addr_size <= '0';
                prefix_rep <= '0';
                prefix_repne <= '0';
                prefix_lock <= '0';
                is_twobyte <= '0';
                byte_offset <= (others => '0');
                disp_r <= (others => '0');
                imm_r <= (others => '0');
                has_modrm <= '0';
                has_sib <= '0';
                has_disp <= '0';
                has_imm <= '0';
                consume_en_r <= '0';
                consume_bytes_r <= (others => '0');
                consume_wait_skip <= '0';
                fifo_wr_en_r <= '0';
                ud_error_r <= '0';

            else
                -- Clear single-cycle signals
                fifo_wr_en_r <= '0';
                ud_error_r <= '0';
                consume_en_r <= '0';
                consume_bytes_r <= (others => '0');

                case state is
                    ---------------------------------------------------------
                    -- FE_IDLE: Wait for conditions to start fetch
                    ---------------------------------------------------------
                    when FE_IDLE =>
                        if halted_in = '0' and fifo_full = '0' and stall = '0' then
                            -- Capture instruction start address
                            instr_start_eip <= eip_r;
                            bytes_needed <= to_unsigned(1, 4);  -- Need at least 1 byte
                            state <= FE_BUFFER_WAIT;
                        end if;

                    ---------------------------------------------------------
                    -- FE_BUFFER_WAIT: Wait for sufficient bytes in buffer
                    ---------------------------------------------------------
                    when FE_BUFFER_WAIT =>
                        if ifbuf_valid_bytes >= bytes_needed then
                            -- Have enough bytes, get first byte
                            buf_byte := get_buf_byte(ifbuf_data, 0);
                            opcode_r <= buf_byte;
                            state <= FE_PREFIX_SCAN;
                        end if;

                    ---------------------------------------------------------
                    -- FE_CONSUME_WAIT: Wait for buffer to update after consume
                    -- This gives the buffer one cycle to process the consume
                    -- strobe before we read the next bytes.
                    ---------------------------------------------------------
                    when FE_CONSUME_WAIT =>
                        -- Skip first cycle to allow consume to take effect
                        if consume_wait_skip = '1' then
                            consume_wait_skip <= '0';
                        elsif ifbuf_valid_bytes >= bytes_needed then
                            state <= return_state;
                        end if;

                    ---------------------------------------------------------
                    -- FE_PREFIX_SCAN: Check for prefix bytes
                    ---------------------------------------------------------
                    when FE_PREFIX_SCAN =>
                        buf_byte := get_buf_byte(ifbuf_data, 0);

                        case buf_byte is
                            -- Segment overrides (ES, CS, SS, DS, FS, GS)
                            when x"26" | x"2E" | x"36" | x"3E" | x"64" | x"65" =>
                                prefix_seg_override <= get_seg_from_prefix(buf_byte);
                                consume_prefix_byte;
                            -- Operand size
                            when x"66" =>
                                prefix_op_size <= '1';
                                consume_prefix_byte;
                            -- Address size
                            when x"67" =>
                                prefix_addr_size <= '1';
                                consume_prefix_byte;
                            -- LOCK
                            when x"F0" =>
                                prefix_lock <= '1';
                                consume_prefix_byte;
                            -- REP (clears REPNE)
                            when x"F3" =>
                                prefix_rep <= '1';
                                prefix_repne <= '0';
                                consume_prefix_byte;
                            -- REPNE (clears REP)
                            when x"F2" =>
                                prefix_repne <= '1';
                                prefix_rep <= '0';
                                consume_prefix_byte;
                            -- Two-byte opcode escape
                            when x"0F" =>
                                is_twobyte <= '1';
                                consume_prefix_byte;
                            -- Not a prefix - this is the opcode
                            when others =>
                                -- Capture opcode (already in buf_byte)
                                opcode_r <= buf_byte;
                                -- If two-byte, the buf_byte is opcode2
                                if is_twobyte = '1' then
                                    opcode2_r <= buf_byte;
                                end if;
                                byte_offset <= byte_offset + 1;  -- opcode byte
                                -- Consume the opcode byte
                                consume_en_r <= '1';
                                consume_bytes_r <= to_unsigned(1, 4);
                                eip_r <= std_logic_vector(unsigned(eip_r) + 1);
                                -- Go to FE_DECODE to wait for ROM address to propagate
                                state <= FE_DECODE;
                        end case;

                    ---------------------------------------------------------
                    -- FE_DECODE: Wait for ROM address to propagate
                    -- ROM has 1-cycle latency: address valid now, output valid next cycle
                    ---------------------------------------------------------
                    when FE_DECODE =>
                        state <= FE_DECODE_WAIT;

                    ---------------------------------------------------------
                    -- FE_DECODE_WAIT: ROM output now valid, extract fields
                    ---------------------------------------------------------
                    when FE_DECODE_WAIT =>
                        -- ROM data now valid - latch it before opcode_r changes
                        dec_entry_r <= decode_data;
                        has_modrm <= dec_has_modrm;
                        has_imm <= dec_has_imm;

                        -- Determine immediate size (matches IMM_* constants in decode_pkg)
                        case dec_imm_size is
                            when "00" => imm_size <= "001";  -- IMM_8: 1 byte
                            when "01" => imm_size <= "010";  -- IMM_16: 2 bytes
                            when "10" => imm_size <= "100";  -- IMM_32: 4 bytes
                            when "11" =>
                                -- IMM_MODE: mode-dependent (2 bytes in 16-bit mode, 4 in 32-bit)
                                if eff_op_size_16 = '1' then
                                    imm_size <= "010";  -- 2 bytes
                                else
                                    imm_size <= "100";  -- 4 bytes
                                end if;
                            when others => imm_size <= "100";  -- Default 4 bytes
                        end case;

                        -- MOV moffs (A0-A3): displacement uses ADDRESS size, not operand size
                        -- Must override ROM's imm_size based on actual address size
                        if (opcode_r = x"A0" or opcode_r = x"A1" or
                            opcode_r = x"A2" or opcode_r = x"A3") then
                            if eff_addr_size_16 = '1' then
                                imm_size <= "010";  -- 2-byte displacement in 16-bit addr mode
                            else
                                imm_size <= "100";  -- 4-byte displacement in 32-bit addr mode
                            end if;
                        end if;

                        -- Next state depends on what we need to fetch
                        if dec_has_modrm = '1' then
                            bytes_needed <= to_unsigned(1, 4);  -- Need ModR/M byte
                            state <= FE_FETCH_MODRM;
                        elsif dec_has_imm = '1' then
                            -- Set bytes_needed based on immediate size
                            case dec_imm_size is
                                when "00" => bytes_needed <= to_unsigned(1, 4);  -- 1 byte
                                when "01" => bytes_needed <= to_unsigned(2, 4);  -- 2 bytes
                                when "10" => bytes_needed <= to_unsigned(4, 4);  -- 4 bytes
                                when "11" =>
                                    if eff_op_size_16 = '1' then
                                        bytes_needed <= to_unsigned(2, 4);
                                    else
                                        bytes_needed <= to_unsigned(4, 4);
                                    end if;
                                when others => bytes_needed <= to_unsigned(4, 4);
                            end case;
                            -- MOV moffs: displacement uses ADDRESS size
                            if (opcode_r = x"A0" or opcode_r = x"A1" or
                                opcode_r = x"A2" or opcode_r = x"A3") then
                                if eff_addr_size_16 = '1' then
                                    bytes_needed <= to_unsigned(2, 4);
                                else
                                    bytes_needed <= to_unsigned(4, 4);
                                end if;
                            end if;
                            -- ENTER: needs 3 bytes (imm16 + imm8), not 2
                            if opcode_r = x"C8" then
                                bytes_needed <= to_unsigned(3, 4);
                            end if;
                            state <= FE_FETCH_IMM;
                        else
                            state <= FE_OUTPUT;
                        end if;

                    ---------------------------------------------------------
                    -- FE_FETCH_MODRM: Process ModR/M byte from buffer
                    ---------------------------------------------------------
                    when FE_FETCH_MODRM =>
                        if ifbuf_valid_bytes >= 1 then
                            buf_byte := get_buf_byte(ifbuf_data, 0);
                            modrm_r <= buf_byte;
                            byte_offset <= byte_offset + 1;

                            -- Consume the ModR/M byte
                            consume_en_r <= '1';
                            consume_bytes_r <= to_unsigned(1, 4);
                            eip_r <= std_logic_vector(unsigned(eip_r) + 1);

                            -- Group 3 TEST (F6/F7 /0) has an immediate operand
                            -- that is NOT indicated in the base decode entry
                            if dec_entry_r(DEC_GRP3_TEST_IMM) = '1' and buf_byte(5 downto 3) = "000" then
                                has_imm <= '1';
                                -- op_typ BYTE → imm8; MODE → mode-dependent (2 or 4)
                                if dec_entry_r(DEC_OP_TYP_HI downto DEC_OP_TYP_LO) = OP_TYP_BYTE then
                                    imm_size <= "001";  -- 1 byte
                                elsif eff_op_size_16 = '1' then
                                    imm_size <= "010";  -- 2 bytes
                                else
                                    imm_size <= "100";  -- 4 bytes
                                end if;
                            end if;

                            -- Decode ModR/M to determine if we need SIB/disp
                            -- After consuming, must wait for buffer to update
                            if eff_addr_size_16 = '0' then
                                -- 32-bit addressing
                                if buf_byte(7 downto 6) /= "11" and buf_byte(2 downto 0) = "100" then
                                    -- Need SIB byte
                                    has_sib <= '1';
                                    bytes_needed <= to_unsigned(1, 4);
                                    return_state <= FE_FETCH_SIB;
                                    state <= FE_CONSUME_WAIT;
                                elsif buf_byte(7 downto 6) = "00" and buf_byte(2 downto 0) = "101" then
                                    -- disp32 only (no base)
                                    has_disp <= '1';
                                    disp_size <= "100";  -- 4 bytes
                                    bytes_needed <= to_unsigned(4, 4);
                                    return_state <= FE_FETCH_DISP;
                                    state <= FE_CONSUME_WAIT;
                                elsif buf_byte(7 downto 6) = "01" then
                                    -- disp8
                                    has_disp <= '1';
                                    disp_size <= "001";  -- 1 byte
                                    bytes_needed <= to_unsigned(1, 4);
                                    return_state <= FE_FETCH_DISP;
                                    state <= FE_CONSUME_WAIT;
                                elsif buf_byte(7 downto 6) = "10" then
                                    -- disp32
                                    has_disp <= '1';
                                    disp_size <= "100";  -- 4 bytes
                                    bytes_needed <= to_unsigned(4, 4);
                                    return_state <= FE_FETCH_DISP;
                                    state <= FE_CONSUME_WAIT;
                                elsif has_imm = '1' or
                                      (dec_entry_r(DEC_GRP3_TEST_IMM) = '1' and buf_byte(5 downto 3) = "000") then
                                    bytes_needed <= resize(imm_size, 4);
                                    return_state <= FE_FETCH_IMM;
                                    state <= FE_CONSUME_WAIT;
                                else
                                    state <= FE_OUTPUT;
                                end if;
                            else
                                -- 16-bit addressing
                                if buf_byte(7 downto 6) = "00" and buf_byte(2 downto 0) = "110" then
                                    -- disp16 only
                                    has_disp <= '1';
                                    disp_size <= "010";  -- 2 bytes
                                    bytes_needed <= to_unsigned(2, 4);
                                    return_state <= FE_FETCH_DISP;
                                    state <= FE_CONSUME_WAIT;
                                elsif buf_byte(7 downto 6) = "01" then
                                    -- disp8
                                    has_disp <= '1';
                                    disp_size <= "001";
                                    bytes_needed <= to_unsigned(1, 4);
                                    return_state <= FE_FETCH_DISP;
                                    state <= FE_CONSUME_WAIT;
                                elsif buf_byte(7 downto 6) = "10" then
                                    -- disp16
                                    has_disp <= '1';
                                    disp_size <= "010";
                                    bytes_needed <= to_unsigned(2, 4);
                                    return_state <= FE_FETCH_DISP;
                                    state <= FE_CONSUME_WAIT;
                                elsif has_imm = '1' or
                                      (dec_entry_r(DEC_GRP3_TEST_IMM) = '1' and buf_byte(5 downto 3) = "000") then
                                    bytes_needed <= resize(imm_size, 4);
                                    return_state <= FE_FETCH_IMM;
                                    state <= FE_CONSUME_WAIT;
                                else
                                    state <= FE_OUTPUT;
                                end if;
                            end if;
                        end if;

                    ---------------------------------------------------------
                    -- FE_FETCH_SIB: Process SIB byte from buffer
                    ---------------------------------------------------------
                    when FE_FETCH_SIB =>
                        if ifbuf_valid_bytes >= 1 then
                            buf_byte := get_buf_byte(ifbuf_data, 0);
                            sib_r <= buf_byte;
                            byte_offset <= byte_offset + 1;

                            -- Consume the SIB byte
                            consume_en_r <= '1';
                            consume_bytes_r <= to_unsigned(1, 4);
                            eip_r <= std_logic_vector(unsigned(eip_r) + 1);

                            -- Check if SIB specifies base=101 (needs disp32 if mod=00)
                            -- After consuming, must wait for buffer to update
                            if modrm_mod = "00" and buf_byte(2 downto 0) = "101" then
                                has_disp <= '1';
                                disp_size <= "100";  -- 4 bytes
                                bytes_needed <= to_unsigned(4, 4);
                                return_state <= FE_FETCH_DISP;
                                state <= FE_CONSUME_WAIT;
                            elsif modrm_mod = "01" then
                                has_disp <= '1';
                                disp_size <= "001";  -- 1 byte
                                bytes_needed <= to_unsigned(1, 4);
                                return_state <= FE_FETCH_DISP;
                                state <= FE_CONSUME_WAIT;
                            elsif modrm_mod = "10" then
                                has_disp <= '1';
                                disp_size <= "100";  -- 4 bytes
                                bytes_needed <= to_unsigned(4, 4);
                                return_state <= FE_FETCH_DISP;
                                state <= FE_CONSUME_WAIT;
                            elsif has_imm = '1' then
                                -- has_imm/imm_size set in FE_FETCH_MODRM for Group 3 TEST
                                bytes_needed <= resize(imm_size, 4);
                                return_state <= FE_FETCH_IMM;
                                state <= FE_CONSUME_WAIT;
                            else
                                state <= FE_OUTPUT;
                            end if;
                        end if;

                    ---------------------------------------------------------
                    -- FE_FETCH_DISP: Process displacement bytes from buffer
                    ---------------------------------------------------------
                    when FE_FETCH_DISP =>
                        if ifbuf_valid_bytes >= bytes_needed then
                            -- Get all displacement bytes at once
                            buf_byte := get_buf_byte(ifbuf_data, 0);
                            buf_byte2 := get_buf_byte(ifbuf_data, 1);
                            buf_byte3 := get_buf_byte(ifbuf_data, 2);
                            buf_byte4 := get_buf_byte(ifbuf_data, 3);

                            case disp_size is
                                when "001" =>
                                    -- 1 byte: sign-extend
                                    disp_r(7 downto 0) <= buf_byte;
                                    disp_r(31 downto 8) <= (others => buf_byte(7));
                                    consume_bytes_r <= to_unsigned(1, 4);
                                    byte_offset <= byte_offset + 1;
                                when "010" =>
                                    -- 2 bytes: sign-extend
                                    disp_r(7 downto 0) <= buf_byte;
                                    disp_r(15 downto 8) <= buf_byte2;
                                    disp_r(31 downto 16) <= (others => buf_byte2(7));
                                    consume_bytes_r <= to_unsigned(2, 4);
                                    byte_offset <= byte_offset + 2;
                                when "100" =>
                                    -- 4 bytes
                                    disp_r(7 downto 0) <= buf_byte;
                                    disp_r(15 downto 8) <= buf_byte2;
                                    disp_r(23 downto 16) <= buf_byte3;
                                    disp_r(31 downto 24) <= buf_byte4;
                                    consume_bytes_r <= to_unsigned(4, 4);
                                    byte_offset <= byte_offset + 4;
                                when others =>
                                    -- Default 4 bytes
                                    disp_r <= buf_byte4 & buf_byte3 & buf_byte2 & buf_byte;
                                    consume_bytes_r <= to_unsigned(4, 4);
                                    byte_offset <= byte_offset + 4;
                            end case;

                            consume_en_r <= '1';
                            eip_r <= std_logic_vector(unsigned(eip_r) + resize(disp_size, 32));

                            if has_imm = '1' then
                                -- has_imm/imm_size set in FE_FETCH_MODRM for Group 3 TEST
                                bytes_needed <= resize(imm_size, 4);
                                return_state <= FE_FETCH_IMM;
                                state <= FE_CONSUME_WAIT;
                            else
                                state <= FE_OUTPUT;
                            end if;
                        end if;

                    ---------------------------------------------------------
                    -- FE_FETCH_IMM: Process immediate bytes from buffer
                    ---------------------------------------------------------
                    when FE_FETCH_IMM =>
                        -- ENTER special case: 3 bytes (imm16 + imm8)
                        if opcode_r = x"C8" and ifbuf_valid_bytes >= 3 then
                            buf_byte := get_buf_byte(ifbuf_data, 0);
                            buf_byte2 := get_buf_byte(ifbuf_data, 1);
                            buf_byte3 := get_buf_byte(ifbuf_data, 2);
                            -- imm16 (local space) in bits 15:0, imm8 (level) in bits 23:16
                            imm_r(7 downto 0) <= buf_byte;
                            imm_r(15 downto 8) <= buf_byte2;
                            imm_r(23 downto 16) <= buf_byte3;
                            imm_r(31 downto 24) <= (others => '0');
                            consume_en_r <= '1';
                            consume_bytes_r <= to_unsigned(3, 4);
                            byte_offset <= byte_offset + 3;
                            eip_r <= std_logic_vector(unsigned(eip_r) + 3);
                            state <= FE_OUTPUT;
                        elsif ifbuf_valid_bytes >= bytes_needed then
                            -- Get all immediate bytes at once
                            buf_byte := get_buf_byte(ifbuf_data, 0);
                            buf_byte2 := get_buf_byte(ifbuf_data, 1);
                            buf_byte3 := get_buf_byte(ifbuf_data, 2);
                            buf_byte4 := get_buf_byte(ifbuf_data, 3);

                            case imm_size is
                                when "001" =>
                                    -- 1 byte: sign-extend
                                    imm_r(7 downto 0) <= buf_byte;
                                    imm_r(31 downto 8) <= (others => buf_byte(7));
                                    consume_bytes_r <= to_unsigned(1, 4);
                                    byte_offset <= byte_offset + 1;
                                when "010" =>
                                    -- 2 bytes: sign-extend for rel16/immediates
                                    imm_r(7 downto 0) <= buf_byte;
                                    imm_r(15 downto 8) <= buf_byte2;
                                    imm_r(31 downto 16) <= (others => buf_byte2(7));
                                    consume_bytes_r <= to_unsigned(2, 4);
                                    byte_offset <= byte_offset + 2;
                                when "100" =>
                                    -- 4 bytes
                                    imm_r(7 downto 0) <= buf_byte;
                                    imm_r(15 downto 8) <= buf_byte2;
                                    imm_r(23 downto 16) <= buf_byte3;
                                    imm_r(31 downto 24) <= buf_byte4;
                                    consume_bytes_r <= to_unsigned(4, 4);
                                    byte_offset <= byte_offset + 4;
                                when others =>
                                    -- Default 4 bytes
                                    imm_r <= buf_byte4 & buf_byte3 & buf_byte2 & buf_byte;
                                    consume_bytes_r <= to_unsigned(4, 4);
                                    byte_offset <= byte_offset + 4;
                            end case;

                            consume_en_r <= '1';
                            eip_r <= std_logic_vector(unsigned(eip_r) + resize(imm_size, 32));
                            state <= FE_OUTPUT;
                        end if;

                    ---------------------------------------------------------
                    -- FE_OUTPUT: Push decoded instruction to FIFO
                    ---------------------------------------------------------
                    when FE_OUTPUT =>
                        -- Populate decoded instruction record
                        decoded_out.eip <= instr_start_eip;  -- Use captured start address
                        -- For ROM-routed ops with displacement (LEA, memory ops): pass disp in imm32
                        -- ROM templates use OP_DISP which resolves to REG_IMM, reading from imm field
                        if has_disp = '1' and has_imm = '0' then
                            decoded_out.imm32 <= disp_r;
                        else
                            decoded_out.imm32 <= imm_r;
                        end if;
                        decoded_out.instr_len <= byte_offset;

                        -- Instruction ID and desc_load from ROM (single source of truth)
                        decoded_out.instr_id <= get_instr_id(dec_entry_r);
                        decoded_out.desc_load <= get_desc_load(dec_entry_r);
                        decoded_out.jcc_cond <= (others => '0');

                        -- Pre-compute microcode entry address (executor uses this)
                        -- One-byte: 0x000 + opcode, Two-byte: 0x100 + opcode2
                        if is_twobyte = '0' then
                            decoded_out.ucode_addr <= "000" & opcode_r;
                        else
                            decoded_out.ucode_addr <= "001" & opcode2_r;
                        end if;

                        -- Overrides requiring modrm_reg (unavailable at ROM read time)
                        if is_twobyte = '0' then
                            case opcode_r is
                                -- Jcc rel8: extract condition from opcode[3:0]
                                when x"70" | x"71" | x"72" | x"73" | x"74" | x"75" | x"76" | x"77" |
                                     x"78" | x"79" | x"7A" | x"7B" | x"7C" | x"7D" | x"7E" | x"7F" =>
                                    decoded_out.jcc_cond <= opcode_r(3 downto 0);
                                -- Shift by 1 (D0/D1): synthesize imm32 = 1
                                when x"D0" | x"D1" =>
                                    decoded_out.imm32 <= x"00000001";
                                -- FPU (D8-DF): decode fpu_* fields
                                when x"D8" | x"D9" | x"DA" | x"DB" | x"DC" | x"DD" | x"DE" | x"DF" =>
                                    if modrm_mod = "11" then
                                        fpu_dec := decode_fpu_reg(opcode_r, modrm_r, modrm_reg, modrm_rm);
                                    else
                                        fpu_dec := decode_fpu_mem(opcode_r, modrm_reg);
                                        -- Adjust env size for 16-bit operand mode
                                        if eff_op_size_16 = '1' and fpu_dec.mem_size = FPU_MEM_SIZE_28ENV then
                                            fpu_dec.mem_size := FPU_MEM_SIZE_14ENV;
                                        end if;
                                    end if;
                                    decoded_out.fpu_alu_op <= fpu_dec.alu_op;
                                    decoded_out.fpu_st_idx <= fpu_dec.st_idx;
                                    decoded_out.fpu_pop_count <= fpu_dec.pop_count;
                                    decoded_out.fpu_swap_ops <= fpu_dec.swap_ops;
                                    decoded_out.fpu_dst_st0 <= fpu_dec.dst_st0;
                                    decoded_out.fpu_cmp_eflags <= fpu_dec.cmp_eflags;
                                    decoded_out.fpu_fcmov_cond <= fpu_dec.fcmov_cond;
                                    decoded_out.fpu_mem_size <= fpu_dec.mem_size;
                                -- Group 3 (F6/F7): modrm_reg dispatch
                                when x"F6" | x"F7" =>
                                    if modrm_reg = "000" then
                                        decoded_out.instr_id <= INSTR_GRP3_TEST;
                                    elsif modrm_reg = "010" then
                                        decoded_out.instr_id <= INSTR_GRP3_NOT;
                                    elsif modrm_reg = "011" then
                                        decoded_out.instr_id <= INSTR_GRP3_NEG;
                                    end if;
                                -- Group 5 (FE/FF): modrm_reg dispatch
                                when x"FE" | x"FF" =>
                                    if modrm_reg = "000" or modrm_reg = "001" or  -- INC/DEC
                                       modrm_reg = "100" or                        -- JMP near
                                       modrm_reg = "110" or                        -- PUSH
                                       (modrm_reg = "010" and modrm_is_reg = '1') then  -- CALL near reg
                                        decoded_out.instr_id <= INSTR_GROUP5;
                                    else
                                        -- FF /3 = CALL far, FF /5 = JMP far (indirect)
                                        if modrm_reg = "011" or modrm_reg = "101" then
                                            decoded_out.desc_load <= '1';
                                        end if;
                                    end if;
                                when others => null;
                            end case;
                        else
                            -- Two-byte overrides
                            case opcode2_r is
                                -- Jcc rel16/32 (0F 80-8F)
                                when x"80" | x"81" | x"82" | x"83" | x"84" | x"85" | x"86" | x"87" |
                                     x"88" | x"89" | x"8A" | x"8B" | x"8C" | x"8D" | x"8E" | x"8F" =>
                                    decoded_out.jcc_cond <= opcode2_r(3 downto 0);
                                -- CMOVcc (0F 40-4F)
                                when x"40" | x"41" | x"42" | x"43" | x"44" | x"45" | x"46" | x"47" |
                                     x"48" | x"49" | x"4A" | x"4B" | x"4C" | x"4D" | x"4E" | x"4F" =>
                                    decoded_out.jcc_cond <= opcode2_r(3 downto 0);
                                -- SETcc (0F 90-9F)
                                when x"90" | x"91" | x"92" | x"93" | x"94" | x"95" | x"96" | x"97" |
                                     x"98" | x"99" | x"9A" | x"9B" | x"9C" | x"9D" | x"9E" | x"9F" =>
                                    decoded_out.jcc_cond <= opcode2_r(3 downto 0);
                                -- 0F AE: fence/clflush modrm_reg dispatch
                                when x"AE" =>
                                    if modrm_is_reg = '1' then
                                        case modrm_reg is
                                            when "101" => decoded_out.instr_id <= INSTR_LFENCE;
                                            when "110" => decoded_out.instr_id <= INSTR_MFENCE;
                                            when "111" => decoded_out.instr_id <= INSTR_SFENCE;
                                            when others => decoded_out.instr_id <= INSTR_ILLEGAL;
                                        end case;
                                    else
                                        if modrm_reg = "111" then
                                            decoded_out.instr_id <= INSTR_CLFLUSH;
                                        else
                                            decoded_out.instr_id <= INSTR_ILLEGAL;
                                        end if;
                                    end if;
                                when others => null;
                            end case;
                        end if;

                        decoded_out.modrm_valid <= has_modrm;
                        decoded_out.modrm_reg <= modrm_reg;
                        decoded_out.modrm_rm <= modrm_rm;
                        decoded_out.modrm_is_reg <= modrm_is_reg;
                        decoded_out.eff_addr_valid <= has_disp;
                        decoded_out.eff_addr <= disp_r;  -- For disp-only modes; executor adds base/index
                        decoded_out.imm_valid <= has_imm;
                        decoded_out.sib_scale <= sib_r(7 downto 6);
                        decoded_out.eff_addr_16 <= eff_addr_size_16;

                        -- AGU: Compute addr_* fields for address generation
                        -- Default: no base or index register
                        decoded_out.addr_has_base <= '0';
                        decoded_out.addr_has_index <= '0';
                        decoded_out.addr_base_reg <= (others => '0');
                        decoded_out.addr_index_reg <= (others => '0');

                        -- Only compute for memory operands (not register mode)
                        if modrm_is_reg = '0' and has_modrm = '1' then
                            if eff_addr_size_16 = '0' then
                                -- 32-bit addressing
                                if has_sib = '1' then
                                    -- SIB addressing
                                    -- Base: sib_base, except base=101 + mod=00 means no base
                                    if sib_r(2 downto 0) = "101" and modrm_mod = "00" then
                                        decoded_out.addr_has_base <= '0';
                                    else
                                        decoded_out.addr_has_base <= '1';
                                        decoded_out.addr_base_reg <= sib_r(2 downto 0);
                                    end if;
                                    -- Index: sib_index, except index=100 means no index
                                    if sib_r(5 downto 3) = "100" then
                                        decoded_out.addr_has_index <= '0';
                                    else
                                        decoded_out.addr_has_index <= '1';
                                        decoded_out.addr_index_reg <= sib_r(5 downto 3);
                                    end if;
                                elsif modrm_mod = "00" and modrm_rm = "101" then
                                    -- [disp32] only - no base, no index
                                    decoded_out.addr_has_base <= '0';
                                    decoded_out.addr_has_index <= '0';
                                else
                                    -- [reg] or [reg+disp]
                                    decoded_out.addr_has_base <= '1';
                                    decoded_out.addr_base_reg <= modrm_rm;
                                    decoded_out.addr_has_index <= '0';
                                end if;
                            else
                                -- 16-bit addressing (67h prefix in 32-bit mode)
                                case modrm_rm is
                                    when "000" =>  -- BX+SI
                                        decoded_out.addr_has_base <= '1';
                                        decoded_out.addr_base_reg <= work.pkg_types.REG_EBX;
                                        decoded_out.addr_has_index <= '1';
                                        decoded_out.addr_index_reg <= work.pkg_types.REG_ESI;
                                    when "001" =>  -- BX+DI
                                        decoded_out.addr_has_base <= '1';
                                        decoded_out.addr_base_reg <= work.pkg_types.REG_EBX;
                                        decoded_out.addr_has_index <= '1';
                                        decoded_out.addr_index_reg <= work.pkg_types.REG_EDI;
                                    when "010" =>  -- BP+SI
                                        decoded_out.addr_has_base <= '1';
                                        decoded_out.addr_base_reg <= work.pkg_types.REG_EBP;
                                        decoded_out.addr_has_index <= '1';
                                        decoded_out.addr_index_reg <= work.pkg_types.REG_ESI;
                                    when "011" =>  -- BP+DI
                                        decoded_out.addr_has_base <= '1';
                                        decoded_out.addr_base_reg <= work.pkg_types.REG_EBP;
                                        decoded_out.addr_has_index <= '1';
                                        decoded_out.addr_index_reg <= work.pkg_types.REG_EDI;
                                    when "100" =>  -- SI only
                                        decoded_out.addr_has_base <= '1';
                                        decoded_out.addr_base_reg <= work.pkg_types.REG_ESI;
                                        decoded_out.addr_has_index <= '0';
                                    when "101" =>  -- DI only
                                        decoded_out.addr_has_base <= '1';
                                        decoded_out.addr_base_reg <= work.pkg_types.REG_EDI;
                                        decoded_out.addr_has_index <= '0';
                                    when "110" =>  -- BP or disp16
                                        if modrm_mod = "00" then
                                            decoded_out.addr_has_base <= '0';  -- disp16 only
                                        else
                                            decoded_out.addr_has_base <= '1';
                                            decoded_out.addr_base_reg <= work.pkg_types.REG_EBP;
                                        end if;
                                        decoded_out.addr_has_index <= '0';
                                    when others =>  -- "111" = BX only
                                        decoded_out.addr_has_base <= '1';
                                        decoded_out.addr_base_reg <= work.pkg_types.REG_EBX;
                                        decoded_out.addr_has_index <= '0';
                                end case;
                            end if;
                        end if;

                        decoded_out.segment <= prefix_seg_override;
                        decoded_out.dec_entry <= dec_entry_r;
                        decoded_out.prefix_op_sz <= prefix_op_size;
                        decoded_out.prefix_addr_sz <= prefix_addr_size;
                        decoded_out.prefix_rep <= prefix_rep;
                        decoded_out.prefix_repne <= prefix_repne;
                        decoded_out.prefix_lock <= prefix_lock;

                        -- x86 spec: XCHG with memory operand has implicit LOCK
                        if (opcode_r = x"86" or opcode_r = x"87") and modrm_mod /= "11" then
                            decoded_out.prefix_lock <= '1';
                        end if;

                        decoded_out.op_typ <= eff_op_typ;

                        -- MOVZX/MOVSX: source operand size is fixed by opcode, not prefix
                        -- 0F B6/BE: source is r/m8 (OP_TYP_BYTE)
                        -- 0F B7/BF: source is r/m16 (OP_TYP_WORD)
                        -- Don't let eff_op_typ override the decode ROM's op_typ for these
                        if is_twobyte = '1' then
                            if opcode2_r = x"B6" or opcode2_r = x"B7" or
                               opcode2_r = x"BE" or opcode2_r = x"BF" then
                                decoded_out.op_typ <= dec_op_typ;
                            end if;
                            -- CMPXCHG8B (0F C7 /1): always operates on 64-bit (two dwords),
                            -- operand size prefix is ignored per Intel SDM
                            if opcode2_r = x"C7" then
                                decoded_out.op_typ <= OP_TYP_DWORD;
                            end if;
                        end if;
                        -- MOV to/from segment registers (8C/8E): operand size is fixed 16-bit
                        if opcode_r = x"8C" or opcode_r = x"8E" then
                            decoded_out.op_typ <= OP_TYP_WORD;
                        end if;

                        -- Set exception pending for illegal opcodes
                        if decoded_out.instr_id = INSTR_ILLEGAL then
                            decoded_out.exc_pending <= '1';
                            ud_error_r <= '1';
                        -- LOCK prefix validation (Intel SDM Vol.2):
                        -- 1. LOCK is only valid with memory destination (not register)
                        -- 2. LOCK is only valid with specific opcodes (whitelist)
                        elsif prefix_lock = '1' then
                            -- Check 1: memory destination required
                            if has_modrm = '1' and modrm_is_reg = '1' then
                                -- LOCK with register destination -> #UD
                                decoded_out.exc_pending <= '1';
                                ud_error_r <= '1';
                                -- synthesis translate_off
                                report "LOCK prefix with register destination: #UD";
                                -- synthesis translate_on
                            elsif has_modrm = '0' then
                                -- LOCK without ModR/M (no memory dest possible)
                                decoded_out.exc_pending <= '1';
                                ud_error_r <= '1';
                                -- synthesis translate_off
                                report "LOCK prefix without ModR/M (no memory operand): #UD";
                                -- synthesis translate_on
                            -- Check 2: opcode whitelist validation
                            elsif is_twobyte = '0' and
                                  is_lockable_opcode(opcode_r, '0', modrm_reg) = '0' then
                                -- One-byte opcode not in LOCK whitelist -> #UD
                                decoded_out.exc_pending <= '1';
                                ud_error_r <= '1';
                                -- synthesis translate_off
                                report "LOCK prefix with non-lockable opcode (1-byte): #UD opcode=" &
                                       to_hstring(opcode_r) & " modrm_reg=" & to_string(modrm_reg);
                                -- synthesis translate_on
                            elsif is_twobyte = '1' and
                                  is_lockable_opcode(opcode2_r, '1', modrm_reg) = '0' then
                                -- Two-byte opcode not in LOCK whitelist -> #UD
                                decoded_out.exc_pending <= '1';
                                ud_error_r <= '1';
                                -- synthesis translate_off
                                report "LOCK prefix with non-lockable opcode (2-byte): #UD opcode2=" &
                                       to_hstring(opcode2_r) & " modrm_reg=" & to_string(modrm_reg);
                                -- synthesis translate_on
                            else
                                -- Valid LOCK usage
                                decoded_out.exc_pending <= '0';
                            end if;
                        else
                            decoded_out.exc_pending <= '0';
                        end if;

                        -- Compute write mask and resolved addresses based on operand class
                        -- Default: 32-bit full dword
                        decoded_out.dst_write_mask <= "1111";
                        decoded_out.dst_reg_addr <= modrm_rm;
                        decoded_out.src_reg_addr <= modrm_reg;
                        decoded_out.src_is_high_byte <= '0';

                        -- Operand size determines base mask (effective op_typ)
                        case eff_op_typ is
                            when OP_TYP_BYTE =>
                                -- Byte operation: determine if high or low byte
                                case decode_data(DEC_OPD_CLASS_HI downto DEC_OPD_CLASS_LO) is
                                    when OPC_REG_ONLY =>
                                        -- dst=opcode[2:0], no src reg
                                        if opcode_r(2) = '1' then
                                            -- High byte (AH,CH,DH,BH): regs 4-7 map to 0-3
                                            decoded_out.dst_write_mask <= "0010";
                                            decoded_out.dst_reg_addr <= "0" & opcode_r(1 downto 0);
                                        else
                                            -- Low byte (AL,CL,DL,BL)
                                            decoded_out.dst_write_mask <= "0001";
                                            decoded_out.dst_reg_addr <= opcode_r(2 downto 0);
                                        end if;

                                    when OPC_RM_REG =>
                                        -- dst=modrm_rm, src=modrm_reg
                                        if modrm_rm(2) = '1' then
                                            decoded_out.dst_write_mask <= "0010";
                                            decoded_out.dst_reg_addr <= "0" & modrm_rm(1 downto 0);
                                        else
                                            decoded_out.dst_write_mask <= "0001";
                                            decoded_out.dst_reg_addr <= modrm_rm;
                                        end if;
                                        if modrm_reg(2) = '1' then
                                            decoded_out.src_reg_addr <= "0" & modrm_reg(1 downto 0);
                                            decoded_out.src_is_high_byte <= '1';
                                        else
                                            decoded_out.src_reg_addr <= modrm_reg;
                                        end if;

                                    when OPC_REG_RM =>
                                        -- dst=modrm_reg, src=modrm_rm
                                        if modrm_reg(2) = '1' then
                                            decoded_out.dst_write_mask <= "0010";
                                            decoded_out.dst_reg_addr <= "0" & modrm_reg(1 downto 0);
                                        else
                                            decoded_out.dst_write_mask <= "0001";
                                            decoded_out.dst_reg_addr <= modrm_reg;
                                        end if;
                                        if modrm_rm(2) = '1' then
                                            decoded_out.src_reg_addr <= "0" & modrm_rm(1 downto 0);
                                            decoded_out.src_is_high_byte <= '1';
                                        else
                                            decoded_out.src_reg_addr <= modrm_rm;
                                        end if;

                                    when OPC_ACC_IMM =>
                                        -- dst=AL (always low byte for byte ops)
                                        decoded_out.dst_write_mask <= "0001";
                                        decoded_out.dst_reg_addr <= work.pkg_types.REG_EAX;

                                    when OPC_RM_IMM =>
                                        -- dst=modrm_rm, src=imm
                                        if modrm_rm(2) = '1' then
                                            decoded_out.dst_write_mask <= "0010";
                                            decoded_out.dst_reg_addr <= "0" & modrm_rm(1 downto 0);
                                        else
                                            decoded_out.dst_write_mask <= "0001";
                                            decoded_out.dst_reg_addr <= modrm_rm;
                                        end if;

                                    when others =>
                                        decoded_out.dst_write_mask <= "0001";
                                end case;

                            when OP_TYP_WORD =>
                                -- Word operation
                                decoded_out.dst_write_mask <= "0011";
                                -- No high-byte mapping needed for word ops
                                case decode_data(DEC_OPD_CLASS_HI downto DEC_OPD_CLASS_LO) is
                                    when OPC_REG_ONLY =>
                                        -- For 2-byte opcodes (0F xx), register is in opcode2[2:0]
                                        if is_twobyte = '1' then
                                            decoded_out.dst_reg_addr <= opcode2_r(2 downto 0);
                                        else
                                            decoded_out.dst_reg_addr <= opcode_r(2 downto 0);
                                        end if;
                                    when OPC_RM_REG =>
                                        decoded_out.dst_reg_addr <= modrm_rm;
                                        decoded_out.src_reg_addr <= modrm_reg;
                                    when OPC_REG_RM =>
                                        decoded_out.dst_reg_addr <= modrm_reg;
                                        decoded_out.src_reg_addr <= modrm_rm;
                                    when OPC_ACC_IMM =>
                                        decoded_out.dst_reg_addr <= work.pkg_types.REG_EAX;
                                    when OPC_RM_IMM =>
                                        decoded_out.dst_reg_addr <= modrm_rm;
                                    when others =>
                                        null;
                                end case;

                            when others =>
                                -- Dword operation (OP_TYP_DWORD): full 32-bit, no mapping needed
                                case decode_data(DEC_OPD_CLASS_HI downto DEC_OPD_CLASS_LO) is
                                    when OPC_REG_ONLY =>
                                        -- For 2-byte opcodes (0F xx), register is in opcode2[2:0]
                                        if is_twobyte = '1' then
                                            decoded_out.dst_reg_addr <= opcode2_r(2 downto 0);
                                        else
                                            decoded_out.dst_reg_addr <= opcode_r(2 downto 0);
                                        end if;
                                    when OPC_RM_REG =>
                                        decoded_out.dst_reg_addr <= modrm_rm;
                                        decoded_out.src_reg_addr <= modrm_reg;
                                    when OPC_REG_RM =>
                                        decoded_out.dst_reg_addr <= modrm_reg;
                                        decoded_out.src_reg_addr <= modrm_rm;
                                    when OPC_ACC_IMM =>
                                        decoded_out.dst_reg_addr <= work.pkg_types.REG_EAX;
                                    when OPC_RM_IMM =>
                                        decoded_out.dst_reg_addr <= modrm_rm;
                                    when others =>
                                        null;
                                end case;
                        end case;

                        -- synthesis translate_off
                        report "DEC_OUT: eip=" & to_hstring(instr_start_eip) &
                               " opcode=" & to_hstring(opcode_r) &
                               " modrm=" & to_hstring(modrm_r) &
                               " len=" & integer'image(to_integer(byte_offset));
                        -- synthesis translate_on

                        -- Write to FIFO with backpressure handshake
                        -- Assert wr_en and wait for wr_ack to confirm write accepted
                        if fifo_wr_ack = '1' then
                            -- Write acknowledged, reset for next instruction
                            -- fifo_wr_en_r stays '0' (cleared by single-cycle signal logic)
                            prefix_seg_override <= SEG_NONE;
                            prefix_op_size <= '0';
                            prefix_addr_size <= '0';
                            prefix_rep <= '0';
                            prefix_repne <= '0';
                            prefix_lock <= '0';
                            is_twobyte <= '0';
                            has_modrm <= '0';
                            has_sib <= '0';
                            has_disp <= '0';
                            has_imm <= '0';
                            byte_offset <= (others => '0');
                            disp_r <= (others => '0');
                            imm_r <= (others => '0');

                            state <= FE_IDLE;
                        else
                            -- Not yet acknowledged, keep asserting wr_en
                            fifo_wr_en_r <= '1';
                        end if;
                        -- If wr_ack = '0' (FIFO full), stay in FE_OUTPUT (stall)

                    when others =>
                        state <= FE_IDLE;
                end case;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- PSL Assertions
    ---------------------------------------------------------------------------
    -- psl default clock is rising_edge(clk);

    -- FIFO write should only happen in OUTPUT state
    -- psl assert always (fifo_wr_en_r = '1') -> (state = FE_OUTPUT);

    -- FIFO write completes when ack is received
    -- psl assert always (fifo_wr_ack = '1') -> (fifo_wr_en_r = '1');

    -- Consume should only happen when valid_bytes >= consume_bytes
    -- psl assert always (consume_en_r = '1') -> (ifbuf_valid_bytes >= consume_bytes_r);

end architecture rtl;
