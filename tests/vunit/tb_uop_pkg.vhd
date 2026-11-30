-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 uop_pkg Testbench
-- VHDL-2008
-- Tests: Register classification, µop classification, condition evaluation,
--        template expansion, operand resolution

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.uop_pkg.all;

entity tb_uop_pkg is
end entity tb_uop_pkg;

architecture sim of tb_uop_pkg is

    procedure check(
        condition : boolean;
        msg : string
    ) is
    begin
        assert condition
            report "FAIL: " & msg
            severity failure;
    end procedure;

    procedure check_vec(
        actual   : std_logic_vector;
        expected : std_logic_vector;
        msg      : string
    ) is
    begin
        check(actual = expected,
            msg & ": expected " & to_hstring(expected) &
            " got " & to_hstring(actual));
    end procedure;

begin

    ---------------------------------------------------------------------------
    -- Test Process
    ---------------------------------------------------------------------------
    test_proc : process
        variable uop : uop_t;
        variable eflags : std_logic_vector(31 downto 0);
        variable result_op : std_logic_vector(7 downto 0);
        variable result_reg : std_logic_vector(4 downto 0);
    begin

        -----------------------------------------------------------------
        -- Test 1: Register Classification - is_gpr()
        -----------------------------------------------------------------
        report "Test 1: is_gpr()";

        check(is_gpr(UOP_REG_EAX), "EAX is GPR");
        check(is_gpr(UOP_REG_ECX), "ECX is GPR");
        check(is_gpr(UOP_REG_EDX), "EDX is GPR");
        check(is_gpr(UOP_REG_EBX), "EBX is GPR");
        check(is_gpr(UOP_REG_ESP), "ESP is GPR");
        check(is_gpr(UOP_REG_EBP), "EBP is GPR");
        check(is_gpr(UOP_REG_ESI), "ESI is GPR");
        check(is_gpr(UOP_REG_EDI), "EDI is GPR");

        check(not is_gpr(REG_T0), "T0 is not GPR");
        check(not is_gpr(REG_T7), "T7 is not GPR");
        check(not is_gpr(REG_EIP), "EIP is not GPR");
        check(not is_gpr(REG_EFLAGS), "EFLAGS is not GPR");
        check(not is_gpr(REG_IMM), "IMM is not GPR");
        check(not is_gpr(REG_ZERO), "ZERO is not GPR");

        -----------------------------------------------------------------
        -- Test 2: Register Classification - is_temp()
        -----------------------------------------------------------------
        report "Test 2: is_temp()";

        check(is_temp(REG_T0), "T0 is temp");
        check(is_temp(REG_T1), "T1 is temp");
        check(is_temp(REG_T7), "T7 is temp");

        check(not is_temp(UOP_REG_EAX), "EAX is not temp");
        check(not is_temp(REG_EIP), "EIP is not temp");
        check(not is_temp(REG_IMM), "IMM is not temp");

        -----------------------------------------------------------------
        -- Test 3: Register Classification - is_special()
        -----------------------------------------------------------------
        report "Test 3: is_special()";

        check(is_special(REG_EIP), "EIP is special");
        check(is_special(REG_EFLAGS), "EFLAGS is special");
        check(is_special(REG_ES), "ES is special");
        check(is_special(REG_CS), "CS is special");
        check(is_special(REG_GS), "GS is special");

        check(not is_special(UOP_REG_EAX), "EAX is not special");
        check(not is_special(REG_T0), "T0 is not special");
        check(not is_special(REG_IMM), "IMM is not special");

        -----------------------------------------------------------------
        -- Test 4: get_reg_idx()
        -----------------------------------------------------------------
        report "Test 4: get_reg_idx()";

        check(get_reg_idx(UOP_REG_EAX) = "000", "EAX idx = 0");
        check(get_reg_idx(UOP_REG_ECX) = "001", "ECX idx = 1");
        check(get_reg_idx(UOP_REG_EDI) = "111", "EDI idx = 7");
        check(get_reg_idx(REG_T0) = "000", "T0 idx = 0");
        check(get_reg_idx(REG_T7) = "111", "T7 idx = 7");
        check(get_reg_idx(REG_EIP) = "000", "EIP idx = 0");
        check(get_reg_idx(REG_EFLAGS) = "001", "EFLAGS idx = 1");

        -----------------------------------------------------------------
        -- Test 5: µop Classification - is_alu_uop()
        -----------------------------------------------------------------
        report "Test 5: is_alu_uop()";

        uop := make_uop(UOP_ADD, UOP_REG_EAX, UOP_REG_EAX, UOP_REG_EBX, UOP_FLAGS_ARITH,
                        x"00000000", x"00", "00000");
        check(is_alu_uop(uop), "ADD is ALU");

        uop := make_uop(UOP_SUB, UOP_REG_EAX, UOP_REG_EAX, UOP_REG_EBX, UOP_FLAGS_ARITH,
                        x"00000000", x"00", "00000");
        check(is_alu_uop(uop), "SUB is ALU");

        uop := make_uop(UOP_SHL, UOP_REG_EAX, UOP_REG_EAX, UOP_REG_ECX, UOP_FLAGS_SHIFT,
                        x"00000000", x"00", "00000");
        check(is_alu_uop(uop), "SHL is ALU");

        uop := make_uop(UOP_MUL, UOP_REG_EAX, UOP_REG_EAX, UOP_REG_EBX, UOP_FLAGS_ARITH,
                        x"00000000", x"00", "00000");
        check(is_alu_uop(uop), "MUL is ALU");

        uop := make_uop(UOP_LD, UOP_REG_EAX, UOP_REG_EBX, REG_ZERO, UOP_FLAGS_NONE,
                        x"00000000", x"00", "00000");
        check(not is_alu_uop(uop), "LD is not ALU");

        uop := make_uop(UOP_BR, REG_EIP, REG_IMM, REG_ZERO, UOP_FLAGS_NONE,
                        x"00001000", x"00", "00000");
        check(not is_alu_uop(uop), "BR is not ALU");

        -----------------------------------------------------------------
        -- Test 6: µop Classification - is_mem_uop()
        -----------------------------------------------------------------
        report "Test 6: is_mem_uop()";

        uop := make_uop(UOP_LD, UOP_REG_EAX, UOP_REG_EBX, REG_ZERO, UOP_FLAGS_NONE,
                        x"00000000", x"00", "00000");
        check(is_mem_uop(uop), "LD is mem");

        uop := make_uop(UOP_ST, REG_ZERO, UOP_REG_EBX, UOP_REG_EAX, UOP_FLAGS_NONE,
                        x"00000000", x"00", "00000");
        check(is_mem_uop(uop), "ST is mem");

        uop := make_uop(UOP_ADD, UOP_REG_EAX, UOP_REG_EAX, UOP_REG_EBX, UOP_FLAGS_ARITH,
                        x"00000000", x"00", "00000");
        check(not is_mem_uop(uop), "ADD is not mem");

        uop := make_uop(UOP_AGU, REG_T0, UOP_REG_EBX, UOP_REG_ESI, UOP_FLAGS_NONE,
                        x"00000100", x"00", "00000");
        check(not is_mem_uop(uop), "AGU is not mem (address calc only)");

        -----------------------------------------------------------------
        -- Test 7: µop Classification - is_load_uop() / is_store_uop()
        -----------------------------------------------------------------
        report "Test 7: is_load_uop() / is_store_uop()";

        uop := make_uop(UOP_LD, UOP_REG_EAX, UOP_REG_EBX, REG_ZERO, UOP_FLAGS_NONE,
                        x"00000000", x"00", "00000");
        check(is_load_uop(uop), "LD is load");
        check(not is_store_uop(uop), "LD is not store");

        uop := make_uop(UOP_ST, REG_ZERO, UOP_REG_EBX, UOP_REG_EAX, UOP_FLAGS_NONE,
                        x"00000000", x"00", "00000");
        check(is_store_uop(uop), "ST is store");
        check(not is_load_uop(uop), "ST is not load");

        -----------------------------------------------------------------
        -- Test 8: µop Classification - is_branch_uop()
        -----------------------------------------------------------------
        report "Test 8: is_branch_uop()";

        uop := make_uop(UOP_BR, REG_EIP, REG_IMM, REG_ZERO, UOP_FLAGS_NONE,
                        x"00001000", x"00", "00000");
        check(is_branch_uop(uop), "BR is branch");

        uop := make_uop(UOP_BRCC, REG_EIP, REG_IMM, REG_ZERO, UOP_FLAGS_NONE,
                        x"00001000", x"04", "00000");  -- COND_Z in control
        check(is_branch_uop(uop), "BRCC is branch");

        uop := make_uop(UOP_LOOP, REG_EIP, REG_IMM, REG_ZERO, UOP_FLAGS_NONE,
                        x"00001000", x"00", "00000");
        check(is_branch_uop(uop), "LOOP is branch");

        uop := make_uop(UOP_BRCXZ, REG_EIP, REG_IMM, REG_ZERO, UOP_FLAGS_NONE,
                        x"00001000", x"00", "00000");
        check(is_branch_uop(uop), "BRCXZ is branch");

        uop := make_uop(UOP_ADD, UOP_REG_EAX, UOP_REG_EAX, UOP_REG_EBX, UOP_FLAGS_ARITH,
                        x"00000000", x"00", "00000");
        check(not is_branch_uop(uop), "ADD is not branch");

        -----------------------------------------------------------------
        -- Test 8b: µop Classification - is_io_uop()
        -----------------------------------------------------------------
        report "Test 8b: is_io_uop()";

        uop := make_uop(UOP_IN, UOP_REG_EAX, UOP_REG_EDX, REG_ZERO, UOP_FLAGS_NONE,
                        x"00000000", x"00", "00000");
        check(is_io_uop(uop), "IN is IO");

        uop := make_uop(UOP_OUT, REG_ZERO, UOP_REG_EDX, UOP_REG_EAX, UOP_FLAGS_NONE,
                        x"00000000", x"00", "00000");
        check(is_io_uop(uop), "OUT is IO");

        uop := make_uop(UOP_LD, UOP_REG_EAX, UOP_REG_EBX, REG_ZERO, UOP_FLAGS_NONE,
                        x"00000000", x"00", "00000");
        check(not is_io_uop(uop), "LD is not IO");

        -----------------------------------------------------------------
        -- Test 9: µop Classification - is_write_uop()
        -----------------------------------------------------------------
        report "Test 9: is_write_uop()";

        uop := make_uop(UOP_ADD, UOP_REG_EAX, UOP_REG_EAX, UOP_REG_EBX, UOP_FLAGS_ARITH,
                        x"00000000", x"00", "00000");
        check(is_write_uop(uop), "ADD writes result");

        uop := make_uop(UOP_MOV, UOP_REG_EBX, UOP_REG_EAX, REG_ZERO, UOP_FLAGS_NONE,
                        x"00000000", x"00", "00000");
        check(is_write_uop(uop), "MOV writes result");

        uop := make_uop(UOP_LD, UOP_REG_EAX, UOP_REG_EBX, REG_ZERO, UOP_FLAGS_NONE,
                        x"00000000", x"00", "00000");
        check(is_write_uop(uop), "LD writes result");

        uop := make_uop(UOP_CMP, REG_ZERO, UOP_REG_EAX, UOP_REG_EBX, UOP_FLAGS_ARITH,
                        x"00000000", x"00", "00000");
        check(not is_write_uop(uop), "CMP does not write result");

        uop := make_uop(UOP_TEST, REG_ZERO, UOP_REG_EAX, UOP_REG_EBX, UOP_FLAGS_LOGIC,
                        x"00000000", x"00", "00000");
        check(not is_write_uop(uop), "TEST does not write result");

        uop := make_uop(UOP_ST, REG_ZERO, UOP_REG_EBX, UOP_REG_EAX, UOP_FLAGS_NONE,
                        x"00000000", x"00", "00000");
        check(not is_write_uop(uop), "ST does not write result");

        uop := make_uop(UOP_BR, REG_EIP, REG_IMM, REG_ZERO, UOP_FLAGS_NONE,
                        x"00001000", x"00", "00000");
        check(not is_write_uop(uop), "BR does not write result");

        -----------------------------------------------------------------
        -- Test 10: get_branch_cond()
        -----------------------------------------------------------------
        report "Test 10: get_branch_cond()";

        uop := make_uop(UOP_BRCC, REG_EIP, REG_IMM, REG_ZERO, UOP_FLAGS_NONE,
                        x"00001000", x"04", "00000");  -- COND_Z = 0100
        check(get_branch_cond(uop) = COND_Z, "BRCC with COND_Z");

        uop := make_uop(UOP_BRCC, REG_EIP, REG_IMM, REG_ZERO, UOP_FLAGS_NONE,
                        x"00001000", x"0F", "00000");  -- COND_NLE = 1111
        check(get_branch_cond(uop) = COND_NLE, "BRCC with COND_NLE");

        -----------------------------------------------------------------
        -- Test 11: eval_condition() - All 16 conditions
        -----------------------------------------------------------------
        report "Test 11: eval_condition()";

        -- COND_O (OF=1)
        eflags := x"00000800";  -- OF=1
        check(eval_condition(COND_O, eflags), "O with OF=1");
        eflags := x"00000000";
        check(not eval_condition(COND_O, eflags), "O with OF=0");

        -- COND_NO (OF=0)
        eflags := x"00000000";
        check(eval_condition(COND_NO, eflags), "NO with OF=0");
        eflags := x"00000800";
        check(not eval_condition(COND_NO, eflags), "NO with OF=1");

        -- COND_B (CF=1)
        eflags := x"00000001";
        check(eval_condition(COND_B, eflags), "B with CF=1");
        eflags := x"00000000";
        check(not eval_condition(COND_B, eflags), "B with CF=0");

        -- COND_NB (CF=0)
        eflags := x"00000000";
        check(eval_condition(COND_NB, eflags), "NB with CF=0");
        eflags := x"00000001";
        check(not eval_condition(COND_NB, eflags), "NB with CF=1");

        -- COND_Z (ZF=1)
        eflags := x"00000040";
        check(eval_condition(COND_Z, eflags), "Z with ZF=1");
        eflags := x"00000000";
        check(not eval_condition(COND_Z, eflags), "Z with ZF=0");

        -- COND_NZ (ZF=0)
        eflags := x"00000000";
        check(eval_condition(COND_NZ, eflags), "NZ with ZF=0");
        eflags := x"00000040";
        check(not eval_condition(COND_NZ, eflags), "NZ with ZF=1");

        -- COND_BE (CF=1 or ZF=1)
        eflags := x"00000001";  -- CF only
        check(eval_condition(COND_BE, eflags), "BE with CF=1");
        eflags := x"00000040";  -- ZF only
        check(eval_condition(COND_BE, eflags), "BE with ZF=1");
        eflags := x"00000041";  -- Both
        check(eval_condition(COND_BE, eflags), "BE with CF=1 ZF=1");
        eflags := x"00000000";  -- Neither
        check(not eval_condition(COND_BE, eflags), "BE with CF=0 ZF=0");

        -- COND_NBE (CF=0 and ZF=0)
        eflags := x"00000000";
        check(eval_condition(COND_NBE, eflags), "NBE with CF=0 ZF=0");
        eflags := x"00000001";
        check(not eval_condition(COND_NBE, eflags), "NBE with CF=1");
        eflags := x"00000040";
        check(not eval_condition(COND_NBE, eflags), "NBE with ZF=1");

        -- COND_S (SF=1)
        eflags := x"00000080";
        check(eval_condition(COND_S, eflags), "S with SF=1");
        eflags := x"00000000";
        check(not eval_condition(COND_S, eflags), "S with SF=0");

        -- COND_NS (SF=0)
        eflags := x"00000000";
        check(eval_condition(COND_NS, eflags), "NS with SF=0");
        eflags := x"00000080";
        check(not eval_condition(COND_NS, eflags), "NS with SF=1");

        -- COND_P (PF=1)
        eflags := x"00000004";
        check(eval_condition(COND_P, eflags), "P with PF=1");
        eflags := x"00000000";
        check(not eval_condition(COND_P, eflags), "P with PF=0");

        -- COND_NP (PF=0)
        eflags := x"00000000";
        check(eval_condition(COND_NP, eflags), "NP with PF=0");
        eflags := x"00000004";
        check(not eval_condition(COND_NP, eflags), "NP with PF=1");

        -- COND_L (SF!=OF)
        eflags := x"00000080";  -- SF=1, OF=0
        check(eval_condition(COND_L, eflags), "L with SF=1 OF=0");
        eflags := x"00000800";  -- SF=0, OF=1
        check(eval_condition(COND_L, eflags), "L with SF=0 OF=1");
        eflags := x"00000880";  -- SF=1, OF=1
        check(not eval_condition(COND_L, eflags), "L with SF=1 OF=1");
        eflags := x"00000000";  -- SF=0, OF=0
        check(not eval_condition(COND_L, eflags), "L with SF=0 OF=0");

        -- COND_NL (SF=OF)
        eflags := x"00000000";  -- SF=0, OF=0
        check(eval_condition(COND_NL, eflags), "NL with SF=0 OF=0");
        eflags := x"00000880";  -- SF=1, OF=1
        check(eval_condition(COND_NL, eflags), "NL with SF=1 OF=1");
        eflags := x"00000080";  -- SF=1, OF=0
        check(not eval_condition(COND_NL, eflags), "NL with SF!=OF");

        -- COND_LE (ZF=1 or SF!=OF)
        eflags := x"00000040";  -- ZF only
        check(eval_condition(COND_LE, eflags), "LE with ZF=1");
        eflags := x"00000080";  -- SF!=OF
        check(eval_condition(COND_LE, eflags), "LE with SF!=OF");
        eflags := x"00000000";  -- Neither (SF=OF, ZF=0)
        check(not eval_condition(COND_LE, eflags), "LE with ZF=0 SF=OF");

        -- COND_NLE (ZF=0 and SF=OF)
        eflags := x"00000000";  -- ZF=0, SF=0, OF=0
        check(eval_condition(COND_NLE, eflags), "NLE with ZF=0 SF=OF");
        eflags := x"00000880";  -- ZF=0, SF=1, OF=1
        check(eval_condition(COND_NLE, eflags), "NLE with ZF=0 SF=1 OF=1");
        eflags := x"00000040";  -- ZF=1
        check(not eval_condition(COND_NLE, eflags), "NLE with ZF=1");
        eflags := x"00000080";  -- SF!=OF
        check(not eval_condition(COND_NLE, eflags), "NLE with SF!=OF");

        -----------------------------------------------------------------
        -- Test 12: expand_tmpl_opcode()
        -----------------------------------------------------------------
        report "Test 12: expand_tmpl_opcode()";

        -- ALU ops
        result_op := expand_tmpl_opcode("000000");
        check(result_op = UOP_NOP, "TMPL NOP -> UOP_NOP");
        result_op := expand_tmpl_opcode("000010");
        check(result_op = UOP_ADD, "TMPL ADD -> UOP_ADD");
        result_op := expand_tmpl_opcode("001001");
        check(result_op = UOP_CMP, "TMPL CMP -> UOP_CMP");

        -- Shift ops
        result_op := expand_tmpl_opcode("010000");
        check(result_op = UOP_SHL, "TMPL SHL -> UOP_SHL");
        result_op := expand_tmpl_opcode("010111");
        check(result_op = UOP_SHLD, "TMPL SHLD -> UOP_SHLD");
        result_op := expand_tmpl_opcode("011000");
        check(result_op = UOP_SHRD, "TMPL SHRD -> UOP_SHRD");

        -- Mul/div ops
        result_op := expand_tmpl_opcode("011001");
        check(result_op = UOP_MUL, "TMPL MUL -> UOP_MUL");
        result_op := expand_tmpl_opcode("011011");
        check(result_op = UOP_IMUL2, "TMPL IMUL2 -> UOP_IMUL2");

        -- Memory ops
        result_op := expand_tmpl_opcode("100000");
        check(result_op = UOP_LD, "TMPL LD -> UOP_LD");
        result_op := expand_tmpl_opcode("100001");
        check(result_op = UOP_ST, "TMPL ST -> UOP_ST");

        -- Adjust/IO ops (101000-101011)
        result_op := expand_tmpl_opcode("101000");
        check(result_op = UOP_ADJ, "TMPL ADJ -> UOP_ADJ");
        result_op := expand_tmpl_opcode("101001");
        check(result_op = UOP_IN, "TMPL IN -> UOP_IN");
        result_op := expand_tmpl_opcode("101010");
        check(result_op = UOP_OUT, "TMPL OUT -> UOP_OUT");
        result_op := expand_tmpl_opcode("101011");
        check(result_op = UOP_INSTRLEN, "TMPL INSTRLEN -> UOP_INSTRLEN");

        -- Control ops (101100-110011)
        result_op := expand_tmpl_opcode("101100");
        check(result_op = UOP_BR, "TMPL BR -> UOP_BR");
        result_op := expand_tmpl_opcode("101101");
        check(result_op = UOP_BRCC, "TMPL BRCC -> UOP_BRCC");
        result_op := expand_tmpl_opcode("101110");
        check(result_op = UOP_LOOP, "TMPL LOOP -> UOP_LOOP");
        result_op := expand_tmpl_opcode("101111");
        check(result_op = UOP_BRCXZ, "TMPL BRCXZ -> UOP_BRCXZ");

        -- Segment ops (110100-110101)
        result_op := expand_tmpl_opcode("110100");
        check(result_op = UOP_LDSEG, "TMPL LDSEG -> UOP_LDSEG");

        -- Bit test ops (110110-110111)
        result_op := expand_tmpl_opcode("110110");
        check(result_op = UOP_BTR, "TMPL BTR -> UOP_BTR");
        result_op := expand_tmpl_opcode("110111");
        check(result_op = UOP_BTC, "TMPL BTC -> UOP_BTC");

        -- Microcode escape
        result_op := expand_tmpl_opcode("111111");
        check(result_op = UOP_UCODE, "TMPL UCODE -> UOP_UCODE");

        -----------------------------------------------------------------
        -- Test 13: resolve_operand()
        -----------------------------------------------------------------
        report "Test 13: resolve_operand()";

        -- Literal GPRs (0-7)
        result_reg := resolve_operand("0000", "000", "000", "000");
        check(result_reg = UOP_REG_EAX, "OP 0 -> EAX");
        result_reg := resolve_operand("0001", "000", "000", "000");
        check(result_reg = UOP_REG_ECX, "OP 1 -> ECX");
        result_reg := resolve_operand("0111", "000", "000", "000");
        check(result_reg = UOP_REG_EDI, "OP 7 -> EDI");

        -- ModRM.reg (code 8)
        result_reg := resolve_operand("1000", "011", "000", "000");
        check(result_reg = UOP_REG_EBX, "OP 8 + modrm_reg=3 -> EBX");
        result_reg := resolve_operand("1000", "101", "000", "000");
        check(result_reg = UOP_REG_EBP, "OP 8 + modrm_reg=5 -> EBP");

        -- ModRM.rm (code 9)
        result_reg := resolve_operand("1001", "000", "110", "000");
        check(result_reg = UOP_REG_ESI, "OP 9 + modrm_rm=6 -> ESI");
        result_reg := resolve_operand("1001", "000", "100", "000");
        check(result_reg = UOP_REG_ESP, "OP 9 + modrm_rm=4 -> ESP");

        -- Opcode-embedded register (code 10)
        result_reg := resolve_operand("1010", "000", "000", "010");
        check(result_reg = UOP_REG_EDX, "OP 10 + opcode_reg=2 -> EDX");
        result_reg := resolve_operand("1010", "000", "000", "111");
        check(result_reg = UOP_REG_EDI, "OP 10 + opcode_reg=7 -> EDI");

        -- Immediate (code 11)
        result_reg := resolve_operand("1011", "000", "000", "000");
        check(result_reg = REG_IMM, "OP 11 -> IMM");

        -- Displacement (code 12)
        result_reg := resolve_operand("1100", "000", "000", "000");
        check(result_reg = REG_IMM, "OP 12 -> IMM (disp uses imm field)");

        -- Temporaries (codes 13-15)
        result_reg := resolve_operand("1101", "000", "000", "000");
        check(result_reg = REG_T0, "OP 13 -> T0");
        result_reg := resolve_operand("1110", "000", "000", "000");
        check(result_reg = REG_T1, "OP 14 -> T1");
        result_reg := resolve_operand("1111", "000", "000", "000");
        check(result_reg = REG_T2, "OP 15 -> T2");

        -----------------------------------------------------------------
        -- Test 14: Verify constants
        -----------------------------------------------------------------
        report "Test 14: Verify constants";

        -- Register class encoding
        check(REG_CLASS_GPR = "00", "REG_CLASS_GPR");
        check(REG_CLASS_TEMP = "01", "REG_CLASS_TEMP");
        check(REG_CLASS_SPEC = "10", "REG_CLASS_SPEC");
        check(REG_CLASS_MISC = "11", "REG_CLASS_MISC");

        -- Size encoding
        check(UOP_SIZE_8 = "00", "UOP_SIZE_8");
        check(UOP_SIZE_16 = "01", "UOP_SIZE_16");
        check(UOP_SIZE_32 = "10", "UOP_SIZE_32");
        check(UOP_SIZE_64 = "11", "UOP_SIZE_64");

        -- EFLAGS positions (now in pkg_types as FLAG_CF etc.)
        check(work.pkg_types.FLAG_CF = 0, "FLAG_CF");
        check(work.pkg_types.FLAG_PF = 2, "FLAG_PF");
        check(work.pkg_types.FLAG_ZF = 6, "FLAG_ZF");
        check(work.pkg_types.FLAG_SF = 7, "FLAG_SF");
        check(work.pkg_types.FLAG_OF = 11, "FLAG_OF");

        -----------------------------------------------------------------
        report "=== ALL UOP_PKG TESTS PASSED ===";
        std.env.stop(0);
        wait;
    end process;

end architecture sim;
