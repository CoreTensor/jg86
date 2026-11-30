-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- FPU Microsequencer
-- Executes micro-programs for transcendental and iterative FPU operations
-- Architecture: 8 working registers, RISC-like micro-ops, CORDIC-optimized
--
-- Micro-op Encoding (32-bit):
--   [31:28] opcode    - 4-bit primary opcode
--   [27:24] dst       - 4-bit destination register
--   [23:20] src1      - 4-bit source 1 register
--   [19:16] src2      - 4-bit source 2 register
--   [15:0]  imm16     - 16-bit immediate (sub-op, shift amount, branch target, etc.)
--
-- Opcodes:
--   0x0: NOP         - No operation
--   0x1: LOAD        - dst = src1
--   0x2: IADD        - dst = src1 + src2 (integer)
--   0x3: ISUB        - dst = src1 - src2 (integer)
--   0x4: SHR         - dst = src1 >>> imm[6:0] (arithmetic)
--   0x5: SHL         - dst = src1 << imm[6:0]
--   0x6: ADDSHR      - dst = src1 + (src2 >>> imm[6:0]) (CORDIC core op)
--   0x7: SUBSHR      - dst = src1 - (src2 >>> imm[6:0]) (CORDIC core op)
--   0x8: CONST       - dst = const_rom[imm[7:0]]
--   0x9: ICMP        - flags = cmp(src1, src2), no writeback
--   0xA: BRANCH      - if cond[imm[15:8]] then pc = imm[7:0]
--   0xB: LOOP        - R6--, if R6 != 0 then pc = imm[10:0]
--   0xC: LOGIC       - sub-op in imm[15:14]: AND/OR/XOR/NOT
--   0xD: EXT80       - sub-op in imm[15:12]: GETEXP/GETMANT/SETEXP/etc.
--   0xE: FPALU       - sub-op in imm[15:12]: ADD/SUB/MUL/DIV/CMP via fpu_alu
--   0xF: DONE        - signal completion, output results
--
-- Registers:
--   R0-R7:   Working registers (80-bit each)
--   0x8:     INPUT_A (read-only, latched on start)
--   0x9:     INPUT_B (read-only, latched on start)
--   0xA:     OUTPUT  (write-only, result)
--   0xB:     OUTPUT_B (write-only, second result for FSINCOS)
--   0xC:     ZERO    (read-only, constant 0)
--   0xD:     ONE     (read-only, constant 1.0 in ext80)

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;
use work.pkg_types.all;
use work.fpu_ucode_pkg.all;

entity fpu_sequencer is
    port (
        clk     : in  std_logic;
        rst     : in  std_logic;
        
        -- Start/control interface
        start   : in  std_logic;                        -- Start execution
        opcode  : in  std_logic_vector(7 downto 0);     -- Which operation (entry point)
        input_a : in  fpu_reg_t;                        -- Input operand A
        input_b : in  fpu_reg_t;                        -- Input operand B
        
        -- Status/output interface
        done    : out std_logic;                        -- Operation complete
        output  : out fpu_reg_t;                        -- Result
        output_b: out fpu_reg_t;                        -- Second result (for FSINCOS)
        
        -- Shared fpu_addsub interface (for ADD/SUB/CMP/FRNDINT micro-ops)
        addsub_start  : out std_logic;
        addsub_op     : out fpu_alu_op_t;
        addsub_a      : out fpu_reg_t;
        addsub_b      : out fpu_reg_t;
        addsub_rmode  : out std_logic_vector(1 downto 0);
        addsub_done   : in  std_logic;
        addsub_result : in  fpu_alu_result_t;

        -- Condition code outputs (for FPREM C2 flag)
        cc_c2   : out std_logic                         -- C2 flag (incomplete for FPREM)
    );
end entity fpu_sequencer;

architecture rtl of fpu_sequencer is

    ---------------------------------------------------------------------------
    -- Internal State Machine
    ---------------------------------------------------------------------------
    type state_t is (
        IDLE,           -- Waiting for start
        FETCH,          -- Fetch micro-op from ROM
        DECODE,         -- Decode micro-op
        EXEC_ALU,       -- Execute ALU operation
        EXEC_FPALU,     -- Execute FP ALU operation (combinational for NEG/ABS, or start addsub)
        EXEC_FPALU_WAIT,-- Waiting for external fpu_addsub unit to complete
        EXEC_BRANCH,    -- Execute branch/loop
        EXEC_DONE       -- Complete, assert done
    );
    signal state : state_t := IDLE;
    
    ---------------------------------------------------------------------------
    -- Working Registers (8 × 80-bit)
    ---------------------------------------------------------------------------
    signal regs : fpu_regfile_t := (others => (others => '0'));
    
    ---------------------------------------------------------------------------
    -- Program Counter
    ---------------------------------------------------------------------------
    signal pc : unsigned(UCODE_ROM_ADDR_BITS-1 downto 0) := (others => '0');
    
    ---------------------------------------------------------------------------
    -- Micro-ROM Interface
    ---------------------------------------------------------------------------
    signal rom_addr : std_logic_vector(UCODE_ROM_ADDR_BITS-1 downto 0) := (others => '0');
    signal rom_data : ucode_instr_t := (others => '0');
    
    ---------------------------------------------------------------------------
    -- Constant ROM Interface
    ---------------------------------------------------------------------------
    signal const_addr : std_logic_vector(CONST_ROM_ADDR_BITS-1 downto 0) := (others => '0');
    signal const_data : fpu_reg_t := (others => '0');
    
    ---------------------------------------------------------------------------
    -- Decoded Micro-Op Fields
    ---------------------------------------------------------------------------
    signal uop_opcode : std_logic_vector(3 downto 0) := (others => '0');
    signal uop_dst    : std_logic_vector(3 downto 0) := (others => '0');
    signal uop_src1   : std_logic_vector(3 downto 0) := (others => '0');
    signal uop_src2   : std_logic_vector(3 downto 0) := (others => '0');
    signal uop_imm16  : std_logic_vector(15 downto 0) := (others => '0');
    
    ---------------------------------------------------------------------------
    -- ALU Operands and Result
    ---------------------------------------------------------------------------
    signal alu_a      : fpu_reg_t := (others => '0');
    signal alu_b      : fpu_reg_t := (others => '0');
    signal alu_result : fpu_reg_t := (others => '0');
    
    ---------------------------------------------------------------------------
    -- Internal fpu_alu Instance Signals
    ---------------------------------------------------------------------------
    signal seq_fpu_alu_op     : fpu_alu_op_t := FPU_OP_NOP;
    signal seq_fpu_alu_a      : fpu_reg_t := (others => '0');
    signal seq_fpu_alu_b      : fpu_reg_t := (others => '0');
    signal seq_fpu_alu_rmode  : std_logic_vector(1 downto 0) := (others => '0');
    signal seq_fpu_alu_result : fpu_alu_result_t := FPU_ALU_RESULT_ZERO;
    
    ---------------------------------------------------------------------------
    -- Flags
    ---------------------------------------------------------------------------
    signal flag_zero  : std_logic := '0';
    signal flag_sign  : std_logic := '0';
    signal flag_carry : std_logic := '0';
    
    ---------------------------------------------------------------------------
    -- Input/Output Latches
    ---------------------------------------------------------------------------
    signal input_a_latch : fpu_reg_t := (others => '0');
    signal input_b_latch : fpu_reg_t := (others => '0');
    signal output_latch  : fpu_reg_t := (others => '0');
    signal output_b_latch: fpu_reg_t := (others => '0');
    
    ---------------------------------------------------------------------------
    -- C2 flag latch (for FPREM incomplete indication)
    ---------------------------------------------------------------------------
    signal cc_c2_latch : std_logic := '0';

begin

    ---------------------------------------------------------------------------
    -- Instantiate Micro-ROM
    ---------------------------------------------------------------------------
    rom_addr <= std_logic_vector(pc);
    
    ucode_rom_inst: entity work.fpu_ucode_rom
        port map (
            clk         => clk,
            ucode_addr  => rom_addr,
            ucode_data  => rom_data,
            const_addr  => const_addr,
            const_data  => const_data
        );
    
    ---------------------------------------------------------------------------
    -- Instantiate Internal fpu_alu for FPALU micro-ops
    ---------------------------------------------------------------------------
    seq_fpu_alu_inst: entity work.fpu_alu
        port map (
            op     => seq_fpu_alu_op,
            a      => seq_fpu_alu_a,
            b      => seq_fpu_alu_b,
            rmode  => seq_fpu_alu_rmode,
            result => seq_fpu_alu_result
        );
    
    ---------------------------------------------------------------------------
    -- Decode Micro-Op
    ---------------------------------------------------------------------------
    uop_opcode <= rom_data(31 downto 28);
    uop_dst    <= rom_data(27 downto 24);
    uop_src1   <= rom_data(23 downto 20);
    uop_src2   <= rom_data(19 downto 16);
    uop_imm16  <= rom_data(15 downto 0);
    
    ---------------------------------------------------------------------------
    -- Source Operand Muxes
    ---------------------------------------------------------------------------
    process(uop_src1, regs, input_a_latch, input_b_latch, output_latch, output_b_latch)
    begin
        case uop_src1 is
            when x"0" => alu_a <= regs(0);
            when x"1" => alu_a <= regs(1);
            when x"2" => alu_a <= regs(2);
            when x"3" => alu_a <= regs(3);
            when x"4" => alu_a <= regs(4);
            when x"5" => alu_a <= regs(5);
            when x"6" => alu_a <= regs(6);
            when x"7" => alu_a <= regs(7);
            when x"8" => alu_a <= input_a_latch;  -- INPUT_A
            when x"9" => alu_a <= input_b_latch;  -- INPUT_B
            when x"A" => alu_a <= output_latch;   -- OUTPUT
            when x"B" => alu_a <= output_b_latch; -- OUTPUT_B
            when x"C" => alu_a <= (others => '0'); -- ZERO
            when x"D" => alu_a <= EXT80_ONE;       -- ONE (1.0 in 80-bit)
            when others => alu_a <= (others => '0');
        end case;
    end process;
    
    process(uop_src2, regs, input_a_latch, input_b_latch, output_latch, output_b_latch)
    begin
        case uop_src2 is
            when x"0" => alu_b <= regs(0);
            when x"1" => alu_b <= regs(1);
            when x"2" => alu_b <= regs(2);
            when x"3" => alu_b <= regs(3);
            when x"4" => alu_b <= regs(4);
            when x"5" => alu_b <= regs(5);
            when x"6" => alu_b <= regs(6);
            when x"7" => alu_b <= regs(7);
            when x"8" => alu_b <= input_a_latch;  -- INPUT_A
            when x"9" => alu_b <= input_b_latch;  -- INPUT_B
            when x"A" => alu_b <= output_latch;   -- OUTPUT
            when x"B" => alu_b <= output_b_latch; -- OUTPUT_B
            when x"C" => alu_b <= (others => '0'); -- ZERO
            when x"D" => alu_b <= EXT80_ONE;       -- ONE
            when others => alu_b <= (others => '0');
        end case;
    end process;
    
    ---------------------------------------------------------------------------
    -- FPALU Operand Routing (directly from source muxes)
    ---------------------------------------------------------------------------
    seq_fpu_alu_a <= alu_a;
    seq_fpu_alu_b <= alu_b;
    -- Rounding mode for FPALU:
    -- Sub-op 0x9 = FPTRUNC uses truncation mode (round toward zero)
    -- All other sub-ops use round-to-nearest
    seq_fpu_alu_rmode <= FPU_RND_TRUNC when uop_imm16(15 downto 12) = x"9" else
                         FPU_RND_NEAREST;
    
    ---------------------------------------------------------------------------
    -- Main FSM
    ---------------------------------------------------------------------------
    process(clk)
        variable v_result    : fpu_reg_t;
        variable v_shift_amt : natural range 0 to 79;
        variable v_shifted   : signed(79 downto 0);
        -- Variables for FPGETEXP (sub-op 0xB)
        variable fpgetexp_exp_biased   : unsigned(14 downto 0);
        variable fpgetexp_exp_unbiased : signed(15 downto 0);
        variable fpgetexp_exp_abs      : unsigned(15 downto 0);
        variable fpgetexp_sign         : std_logic;
        variable fpgetexp_result_exp   : unsigned(14 downto 0);
        variable fpgetexp_result_mant  : unsigned(63 downto 0);
        variable fpgetexp_bit_pos      : integer;
        -- Variables for EXPADD (sub-op 0xC)
        variable expadd_b_exp     : unsigned(14 downto 0);
        variable expadd_b_mant    : unsigned(63 downto 0);
        variable expadd_b_exp_unb : integer;
        variable expadd_shift_amt : integer;
        variable expadd_b_int_val : signed(15 downto 0);
        variable expadd_a_exp     : unsigned(14 downto 0);
        variable expadd_new_exp   : signed(16 downto 0);
    begin
        if rising_edge(clk) then
            if rst = '1' then
                state <= IDLE;
                pc <= (others => '0');
                done <= '0';
                regs <= (others => (others => '0'));
                output <= (others => '0');
                output_b <= (others => '0');
                cc_c2 <= '0';
                cc_c2_latch <= '0';
                flag_zero <= '0';
                flag_sign <= '0';
                flag_carry <= '0';
                seq_fpu_alu_op <= FPU_OP_NOP;
                addsub_start <= '0';
                addsub_op <= FPU_OP_NOP;
                addsub_a <= (others => '0');
                addsub_b <= (others => '0');
                addsub_rmode <= "00";

            else
                -- Default: clear single-cycle addsub start strobe
                addsub_start <= '0';
                case state is
                    when IDLE =>
                        done <= '0';
                        if start = '1' then
                            -- Latch inputs
                            input_a_latch <= input_a;
                            input_b_latch <= input_b;
                            -- Set PC based on opcode (entry point) - opcode IS the address
                            pc <= resize(unsigned(opcode), UCODE_ROM_ADDR_BITS);
                            -- Clear C2 flag
                            cc_c2_latch <= '0';
                            -- Start execution
                            state <= FETCH;
                        end if;
                    
                    when FETCH =>
                        -- ROM read takes 1 cycle, data ready next cycle
                        state <= DECODE;
                    
                    when DECODE =>
                        -- Decode and route to appropriate execution state
                        case uop_opcode is
                            when x"0" =>  -- NOP
                                pc <= pc + 1;
                                state <= FETCH;
                            
                            when x"1" | x"2" | x"3" | x"4" | x"5" | x"6" | x"7" =>
                                -- LOAD, IADD, ISUB, SHR, SHL, ADDSHR, SUBSHR
                                state <= EXEC_ALU;
                            
                            when x"8" =>  -- CONST dst, imm
                                -- imm[15:14] encoding:
                                --   "0x": immediate mode (imm[15:0] zero-extended)
                                --   "10": ROM mode (ROM[imm[7:0]])
                                --   "11": indexed mode (ROM[src1[6:0] + imm[6:0]])
                                if uop_imm16(15 downto 14) = "11" then
                                    -- Indexed mode: ROM[src1 + offset]
                                    const_addr <= std_logic_vector(
                                        resize(unsigned(alu_a(6 downto 0)), CONST_ROM_ADDR_BITS) +
                                        resize(unsigned(uop_imm16(6 downto 0)), CONST_ROM_ADDR_BITS));
                                elsif uop_imm16(15) = '1' then
                                    -- ROM mode: ROM[imm[7:0]]
                                    const_addr <= uop_imm16(CONST_ROM_ADDR_BITS-1 downto 0);
                                end if;
                                state <= EXEC_ALU;
                            
                            when x"9" =>  -- ICMP
                                state <= EXEC_ALU;
                            
                            when x"A" | x"B" =>  -- BRANCH, LOOP
                                state <= EXEC_BRANCH;
                            
                            when x"C" | x"D" =>  -- LOGIC, EXT80
                                state <= EXEC_ALU;
                            
                            when x"E" =>  -- FPALU
                                -- Set up fpu_alu operation based on sub-op
                                case uop_imm16(15 downto 12) is
                                    when x"0" => seq_fpu_alu_op <= FPU_OP_ADD;
                                    when x"1" => seq_fpu_alu_op <= FPU_OP_SUB;
                                    when x"2" => seq_fpu_alu_op <= FPU_OP_MUL;
                                    when x"3" => seq_fpu_alu_op <= FPU_OP_DIV;
                                    when x"4" => seq_fpu_alu_op <= FPU_OP_CMP;
                                    when x"5" => seq_fpu_alu_op <= FPU_OP_NEG;
                                    when x"6" => seq_fpu_alu_op <= FPU_OP_ABS;
                                    when x"7" => seq_fpu_alu_op <= FPU_OP_SQRT;
                                    when x"8" => seq_fpu_alu_op <= FPU_OP_FRNDINT;
                                    when x"9" => seq_fpu_alu_op <= FPU_OP_FRNDINT;  -- FPTRUNC: FRNDINT with truncation mode
                                    when others => seq_fpu_alu_op <= FPU_OP_NOP;
                                end case;
                                state <= EXEC_FPALU;
                            
                            when x"F" =>  -- DONE
                                state <= EXEC_DONE;
                            
                            when others =>
                                pc <= pc + 1;
                                state <= FETCH;
                        end case;
                    
                    when EXEC_ALU =>
                        -- Execute integer ALU operation and write back
                        case uop_opcode is
                            when x"1" =>  -- LOAD
                                v_result := alu_a;
                            
                            when x"2" =>  -- IADD
                                v_result := std_logic_vector(unsigned(alu_a) + unsigned(alu_b));
                            
                            when x"3" =>  -- ISUB
                                v_result := std_logic_vector(unsigned(alu_a) - unsigned(alu_b));
                            
                            when x"4" =>  -- SHR (arithmetic shift right)
                                v_shift_amt := safe_to_nat(unsigned(uop_imm16(6 downto 0)));
                                v_result := std_logic_vector(shift_right(signed(alu_a), v_shift_amt));
                            
                            when x"5" =>  -- SHL
                                v_shift_amt := safe_to_nat(unsigned(uop_imm16(6 downto 0)));
                                v_result := std_logic_vector(shift_left(unsigned(alu_a), v_shift_amt));
                            
                            when x"6" =>  -- ADDSHR: dst = src1 + (src2 >>> imm)
                                v_shift_amt := safe_to_nat(unsigned(uop_imm16(6 downto 0)));
                                v_shifted := shift_right(signed(alu_b), v_shift_amt);
                                v_result := std_logic_vector(signed(alu_a) + v_shifted);
                            
                            when x"7" =>  -- SUBSHR: dst = src1 - (src2 >>> imm)
                                v_shift_amt := safe_to_nat(unsigned(uop_imm16(6 downto 0)));
                                v_shifted := shift_right(signed(alu_b), v_shift_amt);
                                v_result := std_logic_vector(signed(alu_a) - v_shifted);
                            
                            when x"8" =>  -- CONST: load constant or immediate
                                -- imm[15:14] = "11": indexed ROM (addr set in DECODE)
                                -- imm[15:14] = "10": direct ROM (addr set in DECODE)
                                -- imm[15:14] = "0x": zero-extend immediate
                                if uop_imm16(15) = '1' then
                                    -- ROM mode (indexed or direct) - const_addr was set in DECODE
                                    v_result := const_data;
                                else
                                    -- Zero-extend immediate to 80-bit integer
                                    v_result := (79 downto 16 => '0') & uop_imm16;
                                end if;
                            
                            when x"9" =>  -- ICMP - set flags only
                                v_result := (others => '0');  -- Not written
                                if unsigned(alu_a) = unsigned(alu_b) then
                                    flag_zero <= '1';
                                else
                                    flag_zero <= '0';
                                end if;
                                if signed(alu_a) < signed(alu_b) then
                                    flag_sign <= '1';
                                else
                                    flag_sign <= '0';
                                end if;
                            
                            when x"C" =>  -- LOGIC: sub-op in imm[15:14]
                                case uop_imm16(15 downto 14) is
                                    when "00" => v_result := alu_a and alu_b;  -- IAND
                                    when "01" => v_result := alu_a or alu_b;   -- IOR
                                    when "10" => v_result := alu_a xor alu_b;  -- IXOR
                                    when "11" => v_result := not alu_a;        -- INOT
                                    when others => v_result := alu_a;
                                end case;
                            
                            when x"D" =>  -- EXT80: sub-op in imm[15:12]
                                case uop_imm16(15 downto 12) is
                                    when x"0" =>  -- GETEXP: dst[14:0] = src1[78:64]
                                        v_result := (79 downto 15 => '0') & alu_a(78 downto 64);
                                    
                                    when x"1" =>  -- GETMANT: dst[63:0] = src1[63:0]
                                        v_result := (79 downto 64 => '0') & alu_a(63 downto 0);
                                    
                                    when x"2" =>  -- GETSIGN: dst[0] = src1[79]
                                        v_result := (79 downto 1 => '0') & alu_a(79);
                                    
                                    when x"3" =>  -- SETEXP: dst = src1 with exp replaced by src2[14:0]
                                        v_result := alu_a(79) & alu_b(14 downto 0) & alu_a(63 downto 0);
                                    
                                    when x"4" =>  -- SETMANT: dst = src1 with mant replaced by src2[63:0]
                                        v_result := alu_a(79 downto 64) & alu_b(63 downto 0);
                                    
                                    when x"5" =>  -- SETSIGN: dst = src1 with sign = src2[0]
                                        v_result := alu_b(0) & alu_a(78 downto 0);
                                    
                                    when x"6" =>  -- FLIPSIGN: dst = src1 with sign inverted
                                        v_result := (not alu_a(79)) & alu_a(78 downto 0);
                                    
                                    when x"7" =>  -- ISZERO: set flag_zero if src1 is ±0
                                        v_result := alu_a;  -- Pass through
                                        if alu_a(78 downto 0) = (78 downto 0 => '0') then
                                            flag_zero <= '1';
                                        else
                                            flag_zero <= '0';
                                        end if;
                                    
                                    when x"8" =>  -- ISNAN: set flag_zero if src1 is NaN
                                        v_result := alu_a;
                                        -- NaN: exp = 0x7FFF and mant[62:0] != 0
                                        if alu_a(78 downto 64) = "111111111111111" and
                                           alu_a(62 downto 0) /= (62 downto 0 => '0') then
                                            flag_zero <= '1';
                                        else
                                            flag_zero <= '0';
                                        end if;
                                    
                                    when x"9" =>  -- ISINF: set flag_zero if src1 is ±infinity
                                        v_result := alu_a;
                                        -- Inf: exp = 0x7FFF and mant = 0x8000...0
                                        if alu_a(78 downto 64) = "111111111111111" and
                                           alu_a(63 downto 0) = x"8000000000000000" then
                                            flag_zero <= '1';
                                        else
                                            flag_zero <= '0';
                                        end if;
                                    
                                    when x"A" =>  -- SETC2: set cc_c2 flag = src1[0]
                                        v_result := alu_a;
                                        cc_c2_latch <= alu_a(0);
                                    
                                    when x"B" =>  -- FPGETEXP: dst = FP representation of unbiased exponent of src1
                                        -- For FXTRACT: returns exponent as a floating-point number
                                        -- For input 4.0 (exp=16385, unbiased=2), returns 2.0
                                        fpgetexp_exp_biased := unsigned(alu_a(78 downto 64));
                                        
                                        -- Handle special case: zero/denormal input
                                        if fpgetexp_exp_biased = 0 then
                                            -- Return 0.0 for zero/denormal
                                            v_result := (others => '0');
                                        else
                                            -- Unbiased exponent (can be negative)
                                            fpgetexp_exp_unbiased := signed('0' & fpgetexp_exp_biased) - 16383;
                                            
                                            -- Handle sign
                                            if fpgetexp_exp_unbiased < 0 then
                                                fpgetexp_sign := '1';
                                                fpgetexp_exp_abs := unsigned(-fpgetexp_exp_unbiased);
                                            else
                                                fpgetexp_sign := '0';
                                                fpgetexp_exp_abs := unsigned(fpgetexp_exp_unbiased);
                                            end if;
                                            
                                            -- Handle zero exponent (input was 1.0)
                                            if fpgetexp_exp_abs = 0 then
                                                v_result := (others => '0');
                                            else
                                                -- Find highest set bit to determine result exponent
                                                -- exp_abs is a positive integer, we need to convert to FP
                                                -- FP = mantissa * 2^exp where mantissa starts with 1.xxx
                                                fpgetexp_bit_pos := -1;
                                                for i in 15 downto 0 loop
                                                    if fpgetexp_exp_abs(i) = '1' then
                                                        fpgetexp_bit_pos := i;
                                                        exit;
                                                    end if;
                                                end loop;
                                                
                                                if fpgetexp_bit_pos < 0 then
                                                    -- exp_abs is zero
                                                    v_result := (others => '0');
                                                else
                                                    -- Result exponent = bias + bit_pos
                                                    fpgetexp_result_exp := to_unsigned(16383 + fpgetexp_bit_pos, 15);
                                                    
                                                    -- Result mantissa: shift so MSB is in bit 63
                                                    fpgetexp_result_mant := shift_left(resize(fpgetexp_exp_abs, 64), 63 - fpgetexp_bit_pos);
                                                    
                                                    v_result := fpgetexp_sign & std_logic_vector(fpgetexp_result_exp) & 
                                                                std_logic_vector(fpgetexp_result_mant);
                                                    -- synthesis translate_off
                                                    report "FPGETEXP: a=" & to_hstring(alu_a) &
                                                           " exp_unb=" & integer'image(to_integer(fpgetexp_exp_unbiased)) &
                                                           " result=" & to_hstring(v_result);
                                                    -- synthesis translate_on
                                                end if;
                                            end if;
                                        end if;
                                    
                                    when x"C" =>  -- EXPADD: dst = src1 with exp += int_value(src2)
                                        -- For FSCALE: adds the integer value represented by src2
                                        -- to the exponent of src1.
                                        -- src2 should be a truncated FP integer (e.g., 2.0, -3.0)
                                        -- We convert src2 to a signed integer and add to exp(src1)
                                        expadd_b_exp := unsigned(alu_b(78 downto 64));
                                        expadd_b_mant := unsigned(alu_b(63 downto 0));
                                        
                                        -- Handle zero case
                                        if expadd_b_exp = 0 and expadd_b_mant = 0 then
                                            -- B is zero, no change to A
                                            v_result := alu_a;
                                        else
                                            -- Unbiased exponent
                                            expadd_b_exp_unb := safe_to_nat(expadd_b_exp) - 16383;
                                            
                                            -- Convert FP to integer: int = mant >> (63 - exp)
                                            -- The mantissa has implicit 1.xxx format, bit 63 is the integer bit
                                            if expadd_b_exp_unb < 0 then
                                                -- Value is between -1 and 1, rounds to 0 (already truncated)
                                                expadd_b_int_val := (others => '0');
                                            elsif expadd_b_exp_unb > 15 then
                                                -- Overflow - clamp to max
                                                expadd_b_int_val := to_signed(32767, 16);
                                            else
                                                expadd_shift_amt := 63 - expadd_b_exp_unb;
                                                if expadd_shift_amt >= 0 and expadd_shift_amt < 64 then
                                                    expadd_b_int_val := signed(resize(shift_right(expadd_b_mant, expadd_shift_amt), 16));
                                                else
                                                    expadd_b_int_val := signed(resize(expadd_b_mant, 16));
                                                end if;
                                            end if;
                                            
                                            -- Apply sign from B
                                            if alu_b(79) = '1' then
                                                expadd_b_int_val := -expadd_b_int_val;
                                            end if;
                                            
                                            -- Add to A's exponent
                                            expadd_a_exp := unsigned(alu_a(78 downto 64));
                                            expadd_new_exp := signed('0' & expadd_a_exp) + resize(expadd_b_int_val, 17);
                                            
                                            -- Clamp to valid range
                                            if expadd_new_exp < 0 then
                                                expadd_new_exp := (others => '0');
                                            elsif expadd_new_exp > 32767 then
                                                expadd_new_exp := to_signed(32767, 17);
                                            end if;
                                            
                                            -- Build result: sign(A) | new_exp | mant(A)
                                            v_result := alu_a(79) & std_logic_vector(expadd_new_exp(14 downto 0)) & alu_a(63 downto 0);
                                            -- synthesis translate_off
                                            report "EXPADD: a=" & to_hstring(alu_a) &
                                                   " b=" & to_hstring(alu_b) &
                                                   " b_int=" & integer'image(to_integer(expadd_b_int_val)) &
                                                   " result=" & to_hstring(v_result);
                                            -- synthesis translate_on
                                        end if;
                                    
                                    when others =>
                                        v_result := alu_a;
                                end case;
                            
                            when others =>
                                v_result := (others => '0');
                        end case;
                        
                        alu_result <= v_result;  -- For debugging
                        
                        -- Write back to destination (except for ICMP)
                        if uop_opcode /= x"9" then
                            case uop_dst is
                                when x"0" => regs(0) <= v_result;
                                when x"1" => regs(1) <= v_result;
                                when x"2" => regs(2) <= v_result;
                                when x"3" => regs(3) <= v_result;
                                when x"4" => regs(4) <= v_result;
                                when x"5" => regs(5) <= v_result;
                                when x"6" => regs(6) <= v_result;
                                when x"7" => regs(7) <= v_result;
                                when x"A" => output_latch <= v_result;    -- OUTPUT
                                when x"B" => output_b_latch <= v_result;  -- OUTPUT_B
                                when others => null;
                            end case;
                        end if;
                        
                        pc <= pc + 1;
                        state <= FETCH;
                    
                    when EXEC_FPALU =>
                        -- Route based on sub-op:
                        --   ADD(0)/SUB(1)/CMP(4)/FRNDINT(8)/FPTRUNC(9) → external fpu_addsub
                        --   NEG(5)/ABS(6) → inline (single-cycle)
                        --   MUL(2)/DIV(3)/SQRT(7) → fpu_alu pass-through (dead in microcode)
                        case uop_imm16(15 downto 12) is
                            when x"0" | x"1" | x"4" | x"8" | x"9" =>
                                -- Launch external fpu_addsub
                                addsub_start <= '1';
                                addsub_op <= seq_fpu_alu_op;
                                addsub_a <= alu_a;
                                addsub_b <= alu_b;
                                addsub_rmode <= seq_fpu_alu_rmode;
                                state <= EXEC_FPALU_WAIT;

                            when x"5" =>
                                -- NEG: inline flip sign bit
                                v_result := ext80_negate(alu_a);
                                case uop_dst is
                                    when x"0" => regs(0) <= v_result;
                                    when x"1" => regs(1) <= v_result;
                                    when x"2" => regs(2) <= v_result;
                                    when x"3" => regs(3) <= v_result;
                                    when x"4" => regs(4) <= v_result;
                                    when x"5" => regs(5) <= v_result;
                                    when x"6" => regs(6) <= v_result;
                                    when x"7" => regs(7) <= v_result;
                                    when x"A" => output_latch <= v_result;
                                    when x"B" => output_b_latch <= v_result;
                                    when others => null;
                                end case;
                                pc <= pc + 1;
                                state <= FETCH;

                            when x"6" =>
                                -- ABS: inline clear sign bit
                                v_result := ext80_abs(alu_a);
                                case uop_dst is
                                    when x"0" => regs(0) <= v_result;
                                    when x"1" => regs(1) <= v_result;
                                    when x"2" => regs(2) <= v_result;
                                    when x"3" => regs(3) <= v_result;
                                    when x"4" => regs(4) <= v_result;
                                    when x"5" => regs(5) <= v_result;
                                    when x"6" => regs(6) <= v_result;
                                    when x"7" => regs(7) <= v_result;
                                    when x"A" => output_latch <= v_result;
                                    when x"B" => output_b_latch <= v_result;
                                    when others => null;
                                end case;
                                pc <= pc + 1;
                                state <= FETCH;

                            when others =>
                                -- MUL/DIV/SQRT/NOP: fpu_alu pass-through (result = a)
                                -- synthesis translate_off
                                if uop_imm16(15 downto 12) = x"2" or
                                   uop_imm16(15 downto 12) = x"3" or
                                   uop_imm16(15 downto 12) = x"7" then
                                    report "BUG: sequencer FPALU MUL/DIV/SQRT sub-op is dead code"
                                        severity warning;
                                end if;
                                -- synthesis translate_on
                                v_result := seq_fpu_alu_result.value;
                                case uop_dst is
                                    when x"0" => regs(0) <= v_result;
                                    when x"1" => regs(1) <= v_result;
                                    when x"2" => regs(2) <= v_result;
                                    when x"3" => regs(3) <= v_result;
                                    when x"4" => regs(4) <= v_result;
                                    when x"5" => regs(5) <= v_result;
                                    when x"6" => regs(6) <= v_result;
                                    when x"7" => regs(7) <= v_result;
                                    when x"A" => output_latch <= v_result;
                                    when x"B" => output_b_latch <= v_result;
                                    when others => null;
                                end case;
                                pc <= pc + 1;
                                state <= FETCH;
                        end case;

                    when EXEC_FPALU_WAIT =>
                        -- Wait for external fpu_addsub to complete
                        if addsub_done = '1' then
                            v_result := addsub_result.value;

                            -- For CMP, capture comparison flags
                            if uop_imm16(15 downto 12) = x"4" then
                                flag_zero <= addsub_result.c3;  -- Equal
                                flag_sign <= addsub_result.c0;  -- Less than
                            end if;

                            -- Write back (except for CMP which is sub-op 0x4)
                            if uop_imm16(15 downto 12) /= x"4" then
                                case uop_dst is
                                    when x"0" => regs(0) <= v_result;
                                    when x"1" => regs(1) <= v_result;
                                    when x"2" => regs(2) <= v_result;
                                    when x"3" => regs(3) <= v_result;
                                    when x"4" => regs(4) <= v_result;
                                    when x"5" => regs(5) <= v_result;
                                    when x"6" => regs(6) <= v_result;
                                    when x"7" => regs(7) <= v_result;
                                    when x"A" => output_latch <= v_result;
                                    when x"B" => output_b_latch <= v_result;
                                    when others => null;
                                end case;
                            end if;

                            pc <= pc + 1;
                            state <= FETCH;
                        end if;
                    
                    when EXEC_BRANCH =>
                        if uop_opcode = x"B" then  -- LOOP
                            -- Decrement R6 and branch if non-zero
                            regs(6) <= std_logic_vector(unsigned(regs(6)) - 1);
                            if unsigned(regs(6)) /= 1 then  -- Will be non-zero after decrement
                                pc <= resize(unsigned(uop_imm16(UCODE_ROM_ADDR_BITS-1 downto 0)), UCODE_ROM_ADDR_BITS);
                            else
                                pc <= pc + 1;
                            end if;
                        else  -- BRANCH
                            -- Check condition from bits 15:8, branch target in bits 7:0
                            case uop_imm16(15 downto 8) is
                                when x"00" =>  -- ALWAYS
                                    pc <= resize(unsigned(uop_imm16(7 downto 0)), UCODE_ROM_ADDR_BITS);
                                when x"01" =>  -- NEVER (effectively NOP)
                                    pc <= pc + 1;
                                when x"02" =>  -- EQ/Z (flag_zero = 1)
                                    if flag_zero = '1' then
                                        pc <= resize(unsigned(uop_imm16(7 downto 0)), UCODE_ROM_ADDR_BITS);
                                    else
                                        pc <= pc + 1;
                                    end if;
                                when x"03" =>  -- NE/NZ (flag_zero = 0)
                                    if flag_zero = '0' then
                                        pc <= resize(unsigned(uop_imm16(7 downto 0)), UCODE_ROM_ADDR_BITS);
                                    else
                                        pc <= pc + 1;
                                    end if;
                                when x"04" =>  -- LT/NEG (flag_sign = 1)
                                    if flag_sign = '1' then
                                        pc <= resize(unsigned(uop_imm16(7 downto 0)), UCODE_ROM_ADDR_BITS);
                                    else
                                        pc <= pc + 1;
                                    end if;
                                when x"05" =>  -- GE/POS (flag_sign = 0)
                                    if flag_sign = '0' then
                                        pc <= resize(unsigned(uop_imm16(7 downto 0)), UCODE_ROM_ADDR_BITS);
                                    else
                                        pc <= pc + 1;
                                    end if;
                                when others =>
                                    pc <= pc + 1;
                            end case;
                        end if;
                        state <= FETCH;
                    
                    when EXEC_DONE =>
                        -- Output results
                        output <= output_latch;
                        output_b <= output_b_latch;
                        cc_c2 <= cc_c2_latch;
                        done <= '1';
                        state <= IDLE;
                    
                    when others =>
                        state <= IDLE;
                end case;
            end if;
        end if;
    end process;

end architecture rtl;
