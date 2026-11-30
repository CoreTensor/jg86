-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-P-2.0
--
-- jg86 Executor (Back-End) — System Coprocessor
-- VHDL-2008
--
-- Receives instructions from uop_core via exec_start/exec_done handshake.
-- Handles system-level operations that require privileged state access
-- (segment registers, control registers, descriptor tables, etc.).
-- Data-path ALU/MOV instructions are handled by the uop pipeline.
--
-- Key responsibilities:
--   - Privileged register access (CR, DR, segment, GDT/LDT/IDT/TSS)
--   - Exception/interrupt entry and stack frame construction
--   - Far control transfers (FAR JMP/CALL, RETF, IRET)
--   - Microcode execution for MUL/IMUL/DIV/IDIV (GROUP3) and GROUP5
--   - System instructions (CPUID, RDTSC, RDMSR/WRMSR, SYSENTER/SYSEXIT)
--   - CMPXCHG8B, BOUND, LAR/LSL/ARPL, VERR/VERW

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

use work.pkg_types.all;
use work.jg86_axi4_pkg.all;
use work.decode_pkg.all;
use work.frontend_pkg.all;

entity executor is
    generic (
        G_CORE_ID   : natural := 0;
        G_NUM_CORES : natural := 1;
        G_DEBUG     : boolean := false
    );
    port (
        clk             : in  std_logic;
        rst             : in  std_logic;

        ---------------------------------------------------------------------------
        -- Executor Request/Response (from uop_core via cpu_core)
        ---------------------------------------------------------------------------
        exec_req_valid   : in  std_logic;                    -- Request valid
        exec_req_ready   : out std_logic;                    -- Ready to accept
        exec_req_payload : in  decoded_instr_t;              -- Decoded instruction
        exec_resp_valid  : out std_logic;                    -- Response valid
        exec_resp_ready  : in  std_logic;                    -- Response accepted
        exec_resp_status : out std_logic_vector(1 downto 0); -- Status (00=OK)
        pipe_empty       : in  std_logic;                    -- uop pipeline is empty

        ---------------------------------------------------------------------------
        -- Flush/Redirect to Decoder
        ---------------------------------------------------------------------------
        flush           : out std_logic;                    -- Flush decoder pipeline
        redirect_eip    : out word_t;                       -- New EIP after branch
        redirect_valid  : out std_logic;                    -- Redirect valid

        ---------------------------------------------------------------------------
        -- Register File Interface (2R2W)
        ---------------------------------------------------------------------------
        rf_rd_addr_a    : out reg_addr_t;
        rf_rd_data_a    : in  word_t;
        rf_rd_addr_b    : out reg_addr_t;
        rf_rd_data_b    : in  word_t;
        rf_wr_en        : out std_logic;
        rf_wr_addr      : out reg_addr_t;
        rf_wr_data      : out word_t;
        rf_wr2_en       : out std_logic;
        rf_wr2_addr     : out reg_addr_t;
        rf_wr2_data     : out word_t;

        ---------------------------------------------------------------------------
        -- EIP/EFLAGS Interface
        ---------------------------------------------------------------------------
        eip_out         : in  word_t;
        eip_in          : out word_t;
        eip_we          : out std_logic;
        eflags_out      : in  word_t;
        eflags_in       : out word_t;
        eflags_we       : out std_logic;

        ---------------------------------------------------------------------------
        -- ALU Interface
        ---------------------------------------------------------------------------
        alu_op          : out alu_op_t;
        alu_a           : out word_t;
        alu_b           : out word_t;
        alu_cf_in       : out std_logic;
        alu_op_size     : out std_logic_vector(1 downto 0);
        alu_result      : in  word_t;
        alu_result_hi   : in  word_t;          -- High result for MUL/IMUL, remainder for DIV/IDIV
        alu_cf_out      : in  std_logic;
        alu_zf_out      : in  std_logic;
        alu_sf_out      : in  std_logic;
        alu_of_out      : in  std_logic;
        alu_pf_out      : in  std_logic;
        alu_af_out      : in  std_logic;

        ---------------------------------------------------------------------------
        -- Registered Multiply Interface
        ---------------------------------------------------------------------------
        mul_start       : out std_logic;
        mul_done        : in  std_logic;
        mul_result      : in  word_t;
        mul_result_hi   : in  word_t;

        ---------------------------------------------------------------------------
        -- Registered Divide Interface
        ---------------------------------------------------------------------------
        div_start       : out std_logic;
        div_done        : in  std_logic;
        div_result      : in  word_t;
        div_result_hi   : in  word_t;
        div_error_in    : in  std_logic;

        ---------------------------------------------------------------------------
        -- Microcode ROM Interface
        ---------------------------------------------------------------------------
        ucode_addr      : out ucode_addr_t;
        ucode_data      : in  uinstr_t;

        ---------------------------------------------------------------------------
        -- Memory Interface (AXI4)
        ---------------------------------------------------------------------------
        axi_mem_out     : out axi4_master_out_t;
        axi_mem_in      : in  axi4_slave_out_t;
        mem_grant       : in  std_logic;          -- Bus grant from arbiter
        bus_lock_hold   : out std_logic;          -- Hold bus lock across multi-txn atomics (CMPXCHG8B)

        ---------------------------------------------------------------------------
        -- Segment Register File Interface
        ---------------------------------------------------------------------------
        seg_rd_addr     : out seg_addr_t;
        seg_rd_sel      : in  std_logic_vector(15 downto 0);
        seg_rd_base     : in  word_t;
        seg_rd_limit    : in  std_logic_vector(19 downto 0);
        seg_wr_en       : out std_logic;
        seg_wr_addr     : out seg_addr_t;
        seg_wr_sel      : out std_logic_vector(15 downto 0);
        cs_selector     : in  std_logic_vector(15 downto 0);  -- CS selector (direct access)

        ---------------------------------------------------------------------------
        -- Control Register Interface
        ---------------------------------------------------------------------------
        cr_rd_addr      : out cr_addr_t;
        cr_rd_data      : in  word_t;
        cr_wr_en        : out std_logic;
        cr_wr_addr      : out cr_addr_t;
        cr_wr_data      : out word_t;

        ---------------------------------------------------------------------------
        -- Debug Register Interface
        ---------------------------------------------------------------------------
        dr_rd_addr      : out dr_addr_t;
        dr_rd_data      : in  word_t;
        dr_wr_en        : out std_logic;
        dr_wr_addr      : out dr_addr_t;
        dr_wr_data      : out word_t;

        ---------------------------------------------------------------------------
        -- Descriptor Table Registers
        ---------------------------------------------------------------------------
        gdtr_wr         : out dtr_write_t;
        gdtr_rd         : in  dtr_read_t;
        idtr_wr         : out dtr_write_t;
        idtr_rd         : in  dtr_read_t;

        ---------------------------------------------------------------------------
        -- Segment Descriptor Write
        ---------------------------------------------------------------------------
        seg_wr_desc_en  : out std_logic;
        seg_wr_desc     : out seg_desc_t;

        ---------------------------------------------------------------------------
        -- CPU Mode
        ---------------------------------------------------------------------------
        cpu_mode        : in  std_logic;
        cs_db           : in  std_logic;

        ---------------------------------------------------------------------------
        -- FPU Control Signals (from CR0)
        ---------------------------------------------------------------------------
        cr_em           : in  std_logic;   -- CR0.EM: FPU emulation
        cr_ts           : in  std_logic;   -- CR0.TS: Task switched

        ---------------------------------------------------------------------------
        -- FPU Response Interface (for #MF check in FWAIT)
        ---------------------------------------------------------------------------
        fpu_resp        : in  fpu_resp_t;  -- FPU state including error flag

        ---------------------------------------------------------------------------
        -- Exception Interface
        ---------------------------------------------------------------------------
        exc_info        : in  exception_info_t;
        exc_pending     : in  std_logic;
        exc_clear       : out std_logic;
        -- Exception generation outputs
        db_error        : out std_logic;           -- #DB: Debug
        of_error        : out std_logic;           -- #OF: Overflow (INTO)
        br_error        : out std_logic;           -- #BR: BOUND Range Exceeded
        mf_error        : out std_logic;           -- #MF: x87 FPU Error
        gp_error        : out std_logic;           -- #GP: General Protection
        gp_error_code   : out word_t;
        ud_error        : out std_logic;           -- #UD: Invalid Opcode (runtime)
        nm_error        : out std_logic;           -- #NM: Device Not Available
        ss_error        : out std_logic;           -- #SS: Stack Segment Fault
        ss_error_code   : out word_t;
        np_error        : out std_logic;           -- #NP: Segment Not Present
        np_error_code   : out word_t;
        ts_error        : out std_logic;           -- #TS: Invalid TSS
        ts_error_code   : out word_t;
        iret_done       : out std_logic;           -- IRET completed (clears handling state)

        ---------------------------------------------------------------------------
        -- LDTR/TR Interface
        ---------------------------------------------------------------------------
        ldtr_wr         : out sys_seg_access_t;
        ldtr_rd         : in  sys_seg_read_t;
        tr_wr           : out sys_seg_access_t;
        tr_rd           : in  sys_seg_read_t;

        ---------------------------------------------------------------------------
        -- INVLPG Interface
        ---------------------------------------------------------------------------
        invlpg_req      : out std_logic;
        invlpg_linear   : out word_t;

        ---------------------------------------------------------------------------
        -- Performance Counter Interface (for uop pipeline RDTSC/RDPMC)
        ---------------------------------------------------------------------------
        tsc_out          : out std_logic_vector(63 downto 0);
        pmc0_out         : out std_logic_vector(39 downto 0);
        pmc1_out         : out std_logic_vector(39 downto 0);

        ---------------------------------------------------------------------------
        -- Cache Control Interface
        ---------------------------------------------------------------------------
        dcache_flush_all : out std_logic;                 -- INVD/WBINVD: invalidate all D-cache
        icache_flush_all : out std_logic;                 -- INVD/WBINVD: invalidate all I-cache
        dcache_inv_line  : out std_logic;                 -- CLFLUSH: invalidate D-cache line
        icache_inv_line  : out std_logic;                 -- CLFLUSH: invalidate I-cache line
        cache_inv_addr   : out word_t;                    -- Address for line invalidation
        wb_drain_req     : out std_logic;                 -- WBINVD/MFENCE/SFENCE: drain write buffer
        wb_empty         : in  std_logic;                 -- Write buffer is empty

        ---------------------------------------------------------------------------
        -- CLFLUSH Broadcast (multi-core)
        ---------------------------------------------------------------------------
        clflush_bcast_req  : out std_logic;              -- CLFLUSH broadcast request
        clflush_bcast_addr : out word_t;                 -- CLFLUSH address to broadcast
        clflush_bcast_ack  : in  std_logic := '1';       -- Broadcast acknowledged

        ---------------------------------------------------------------------------
        -- Memory Operand Size (for alignment controller)
        ---------------------------------------------------------------------------
        mem_op_size      : out std_logic_vector(1 downto 0); -- "00"=byte, "01"=word, "10"=dword

        ---------------------------------------------------------------------------
        -- External Interrupt Interface
        ---------------------------------------------------------------------------
        intr            : in  std_logic;                      -- Maskable interrupt request (active high)
        intr_vector     : in  std_logic_vector(7 downto 0);   -- Interrupt vector (0-255)
        nmi             : in  std_logic;                      -- Non-maskable interrupt (edge-triggered)
        intr_ack        : out std_logic;                      -- Interrupt acknowledged

        ---------------------------------------------------------------------------
        -- Status
        ---------------------------------------------------------------------------
        halted          : out std_logic;
        tf_trap         : out std_logic; -- Pulsed in BE_TF_TRAP (for DR6.BS)
        efer_nxe        : out std_logic  -- EFER.NXE (for NX enforcement)
    );
end entity executor;

architecture rtl of executor is
    constant EFER_NXE_BIT : natural := 11;  -- NXE bit position in EFER

    ---------------------------------------------------------------------------
    -- Back-End FSM States
    ---------------------------------------------------------------------------
    type backend_state_t is (
        BE_IDLE,            -- Waiting for decoded instruction
        BE_DECODE_INSTR,    -- Decode instruction from FIFO
        BE_UCODE_FETCH,     -- Fetch microcode instruction (wait for ROM)
        BE_UCODE_LATCH,     -- Latch microcode from ROM
        BE_UCODE_EXEC,      -- Execute microcode instruction
        BE_MEM_READ,        -- Memory read (uses mem_waiting for wait)
        BE_MEM_WRITE,       -- Memory write (uses mem_waiting for wait)
        BE_EXC_ENTRY,       -- Exception entry: latch info, check CPL
        BE_INT_SETUP,       -- Software INT setup: set vector, save state, start IDT read
        BE_EXC_IDT_WAIT,    -- Wait for IDT read response
        BE_EXC_IDT_READ2,   -- Read IDT descriptor (high 4 bytes)
        BE_EXC_IDT_WAIT2,   -- Wait for second IDT read
        -- Privilege switch states (only used when CPL changes)
        BE_EXC_TSS_RD_ESP_WAIT, -- Wait for TSS ESP read
        BE_EXC_TSS_RD_SS_WAIT,  -- Wait for TSS SS read
        BE_EXC_PUSH_OLD_SS, -- Push old SS (on CPL change)
        BE_EXC_PUSH_OLD_SS_WAIT, -- Wait for old SS push
        BE_EXC_PUSH_OLD_ESP,-- Push old ESP (on CPL change)
        BE_EXC_PUSH_OLD_ESP_WAIT, -- Wait for old ESP push
        BE_EXC_PUSH_EFLAGS, -- Push EFLAGS
        BE_EXC_PUSH_EFLAGS_WAIT, -- Wait for EFLAGS push
        BE_EXC_PUSH_GAP_CS, -- One-cycle gap before pushing CS
        BE_EXC_PUSH_CS,     -- Push CS
        BE_EXC_PUSH_CS_WAIT, -- Wait for CS push
        BE_EXC_PUSH_GAP_EIP, -- One-cycle gap before pushing EIP
        BE_EXC_PUSH_EIP,    -- Push EIP
        BE_EXC_PUSH_EIP_WAIT, -- Wait for EIP push
        BE_EXC_PUSH_ERROR,  -- Push error code (if applicable)
        BE_EXC_PUSH_ERROR_WAIT, -- Wait for error code push
        BE_EXC_LOAD_CS_EIP, -- Load new CS:EIP from IDT
        BE_EXC_DONE,        -- Clear IF, transition to IDLE
        -- IRET states
        BE_IRET_POP_EIP,    -- Pop EIP from stack
        BE_IRET_POP_EIP_WAIT, -- Wait for EIP pop
        BE_IRET_POP_CS,     -- Pop CS from stack
        BE_IRET_POP_CS_WAIT,  -- Wait for CS pop
        BE_IRET_POP_EFLAGS, -- Pop EFLAGS from stack
        BE_IRET_POP_EFLAGS_WAIT, -- Wait for EFLAGS pop
        BE_IRET_POP_ESP,    -- Pop ESP from stack (CPL change)
        BE_IRET_POP_ESP_WAIT, -- Wait for ESP pop
        BE_IRET_POP_SS,     -- Pop SS from stack (CPL change)
        BE_IRET_POP_SS_WAIT,  -- Wait for SS pop
        BE_IRET_LOAD_SS,    -- Write SS to segment file (CPL change)
        BE_IRET_DONE,       -- Complete IRET
        BE_CPUID,           -- CPUID: return CPU ID and features
        BE_CPUID_WRITE_CD,  -- CPUID: write ECX/EDX in second cycle
        BE_RDMSR,           -- RDMSR: read model-specific register
        BE_WRMSR,           -- WRMSR: write model-specific register
        BE_SYSENTER,        -- SYSENTER: fast system call entry
        BE_SYSEXIT,         -- SYSEXIT: fast system call exit
        BE_FAR_JMP,         -- FAR JMP: handle far jump
        BE_FAR_CALL_PUSH_CS,    -- FAR CALL: push CS to stack
        BE_FAR_CALL_PUSH_CS_WAIT, -- FAR CALL: wait for CS push
        BE_FAR_CALL_PUSH_EIP,   -- FAR CALL: push EIP to stack
        BE_FAR_CALL_PUSH_EIP_WAIT, -- FAR CALL: wait for EIP push
        BE_FAR_CALL_RD_SEL,     -- FAR CALL: read selector from instruction
        BE_FAR_CALL_RD_SEL_WAIT, -- FAR CALL: wait for selector read
        BE_RETF_POP_EIP,        -- RETF: pop return EIP from stack
        BE_RETF_POP_EIP_WAIT,   -- RETF: wait for EIP pop
        BE_RETF_POP_CS,         -- RETF: pop return CS from stack
        BE_RETF_POP_CS_WAIT,    -- RETF: wait for CS pop
        BE_BOUND_RD1,       -- BOUND: read lower bound from memory
        BE_BOUND_RD1_WAIT,  -- BOUND: wait for lower bound read
        BE_BOUND_RD2,       -- BOUND: read upper bound from memory
        BE_BOUND_RD2_WAIT,  -- BOUND: wait for upper bound read
        BE_BOUND_CHECK,     -- BOUND: check register against bounds
        BE_LXS_RD,          -- LxS: read far pointer from memory (offset)
        BE_LXS_RD_WAIT,     -- LxS: wait for memory read
        BE_LXS_SEG_RD,      -- LxS: read segment selector
        BE_LXS_SEG_WAIT,    -- LxS: wait for segment read
        BE_AGU_SETUP,       -- AGU: wait for register file read
        BE_AGU_LATCH,       -- AGU: latch base/index register values
        BE_CMPXCHG8B_RD1,   -- CMPXCHG8B: read low dword of m64
        BE_CMPXCHG8B_RD1_WAIT, -- CMPXCHG8B: wait for low dword read
        BE_CMPXCHG8B_RD2,   -- CMPXCHG8B: read high dword of m64
        BE_CMPXCHG8B_RD2_WAIT, -- CMPXCHG8B: wait for high dword read, compare
        BE_CMPXCHG8B_WR1,   -- CMPXCHG8B: write low dword (ECX:EBX)
        BE_CMPXCHG8B_WR1_WAIT, -- CMPXCHG8B: wait for low dword write
        BE_CMPXCHG8B_WR2,   -- CMPXCHG8B: write high dword
        BE_CMPXCHG8B_WR2_WAIT, -- CMPXCHG8B: wait for high dword write
        BE_INVLPG,          -- INVLPG: invalidate TLB entry
        BE_SxDT_WR1,        -- SGDT/SIDT: write first dword (limit | base[15:0])
        BE_SxDT_WR1_WAIT,   -- SGDT/SIDT: wait for first write
        BE_SxDT_WR2,        -- SGDT/SIDT: write second word (base[31:16])
        BE_SxDT_WR2_WAIT,   -- SGDT/SIDT: wait for second write
        BE_SMSW,            -- SMSW: store machine status word (CR0[15:0])
        BE_LMSW,            -- LMSW: load machine status word (CR0[15:0])
        BE_MOV_TO_SEG,      -- MOV Sreg, r/m16: write GPR to segment register
        BE_HALT,            -- CPU halted
        -- GROUP6: SLDT/STR/LLDT/LTR (0F 00)
        BE_SYS_SEG_STORE_SETUP, -- SLDT/STR: read dest register for 16-bit merge
        BE_SYS_SEG_STORE,       -- SLDT/STR: store selector to register
        BE_SYS_SEG_STORE_MEM,   -- SLDT/STR: store selector to memory
        BE_SYS_SEG_STORE_MEM_WAIT, -- SLDT/STR: wait for memory write
        BE_GRP6_CHECK,      -- LLDT/LTR/VERX/LARLSL: privilege check and selector fetch
        BE_GRP6_RD_SEL,     -- LLDT/LTR/VERX/LARLSL: read selector from memory
        BE_GRP6_RD_SEL_WAIT,-- LLDT/LTR/VERX/LARLSL: wait for selector read
        -- Shared GDT/LDT descriptor read chain
        BE_GRP6_GDT_RD1,    -- GRP6: compute addr, check limits, read low dword
        BE_GRP6_GDT_RD1_WAIT,-- GRP6: wait for low dword
        BE_GRP6_GDT_RD2,    -- GRP6: read high dword of descriptor
        BE_GRP6_GDT_RD2_WAIT,-- GRP6: wait for high dword, dispatch to VALIDATE
        -- Per-instruction VALIDATE/COMMIT (not shared)
        BE_LLDT_VALIDATE,   -- LLDT: validate descriptor type and P bit
        BE_LLDT_COMMIT,     -- LLDT: write to LDTR
        BE_LTR_VALIDATE,    -- LTR: validate descriptor (TSS type, not busy)
        BE_LTR_SET_BUSY,    -- LTR: write busy bit back to GDT
        BE_LTR_SET_BUSY_WAIT,-- LTR: wait for busy bit write
        BE_LTR_COMMIT,      -- LTR: write to TR
        BE_VERX_VALIDATE,   -- VERR/VERW: validate and set ZF
        BE_LARLSL_COMMIT,   -- LAR/LSL: validate and commit result
        -- ARPL states (adjust RPL field)
        BE_ARPL,            -- ARPL register form: compare and adjust RPL
        BE_ARPL_MEM_RD,     -- ARPL memory form: read selector from memory
        BE_ARPL_MEM_RD_WAIT,-- ARPL memory form: wait for read
        BE_ARPL_MEM_WR,     -- ARPL memory form: write adjusted selector
        BE_ARPL_MEM_WR_WAIT,-- ARPL memory form: wait for write
        -- Segment Accessed bit writeback (for MOV Sreg)
        BE_SEG_SET_ACCESSED,     -- Write Accessed bit to GDT descriptor
        BE_SEG_SET_ACCESSED_WAIT,-- Wait for Accessed bit write
        BE_TF_TRAP,         -- TF (Trap Flag) single-step trap: raise #DB
        BE_TF_WAIT,         -- TF trap: wait one cycle for exception_ctrl latch
        BE_MUL_WAIT,        -- Wait for registered multiply result
        BE_DIV_WAIT         -- Wait for registered divide result
    );

    -- State Group Transitions:
    --
    -- CORE:
    --   IDLE → DECODE_INSTR → (dispatch to group below)
    --   UCODE_FETCH → UCODE_LATCH → UCODE_EXEC → (MEM_READ/MEM_WRITE or loop)
    --   MEM_READ → IDLE (on ack)    MEM_WRITE → IDLE (on ack)
    --
    -- EXCEPTION ENTRY (EXC_ENTRY → EXC_DONE):
    --   EXC_ENTRY → INT_SETUP → EXC_IDT_WAIT → EXC_IDT_READ2 → EXC_IDT_WAIT2
    --   CPL change: → EXC_TSS_RD_ESP_WAIT → EXC_TSS_RD_SS_WAIT
    --               → EXC_PUSH_OLD_SS → _WAIT → EXC_PUSH_OLD_ESP → _WAIT
    --   Always:     → EXC_PUSH_EFLAGS → _WAIT → EXC_PUSH_GAP_CS
    --               → EXC_PUSH_CS → _WAIT → EXC_PUSH_GAP_EIP
    --               → EXC_PUSH_EIP → _WAIT
    --   Error code: → EXC_PUSH_ERROR → _WAIT
    --   Finish:     → EXC_LOAD_CS_EIP → EXC_DONE → IDLE
    --
    -- IRET:  IRET_POP_EIP → _WAIT → POP_CS → _WAIT → POP_EFLAGS → _WAIT
    --        CPL change: → POP_ESP → _WAIT → POP_SS → _WAIT → LOAD_SS
    --        → IRET_DONE → IDLE
    --
    -- FAR JMP:   FAR_JMP → IDLE
    -- FAR CALL:  FAR_CALL_PUSH_CS → _WAIT → PUSH_EIP → _WAIT
    --            → RD_SEL → _WAIT → IDLE
    -- RETF:      RETF_POP_EIP → _WAIT → POP_CS → _WAIT → IDLE
    --
    -- BOUND:     BOUND_RD1 → _WAIT → RD2 → _WAIT → CHECK → IDLE
    -- LxS:       LXS_RD → _WAIT → SEG_RD → _WAIT → IDLE
    -- CMPXCHG8B: _RD1 → _WAIT → _RD2 → _WAIT → _WR1 → _WAIT → _WR2 → _WAIT → IDLE
    -- SxDT:      SxDT_WR1 → _WAIT → WR2 → _WAIT → IDLE
    --
    -- GRP6 (LLDT/LTR/VERX/LARLSL):
    --   SYS_SEG_STORE_SETUP → _STORE or _STORE_MEM → _WAIT → IDLE (SLDT/STR)
    --   GRP6_CHECK → GRP6_RD_SEL → _WAIT → GDT_RD1 → _WAIT → GDT_RD2 → _WAIT
    --   → LLDT_VALIDATE → _COMMIT → IDLE
    --   → LTR_VALIDATE → SET_BUSY → _WAIT → _COMMIT → IDLE
    --   → VERX_VALIDATE → IDLE    → LARLSL_COMMIT → IDLE
    --
    -- ARPL:      ARPL → IDLE (reg)   ARPL_MEM_RD → _WAIT → _WR → _WAIT → IDLE
    -- SEG ACCESS: SEG_SET_ACCESSED → _WAIT → IDLE
    -- TF TRAP:   TF_TRAP → TF_WAIT → IDLE
    -- MISC:      CPUID → CPUID_WRITE_CD → IDLE
    --            RDMSR/WRMSR/SYSENTER/SYSEXIT/INVLPG/SMSW/LMSW/MOV_TO_SEG → IDLE
    --            AGU_SETUP → AGU_LATCH → IDLE
    --            HALT → (waits for interrupt)

    signal state : backend_state_t := BE_IDLE;

    ---------------------------------------------------------------------------
    -- Current Instruction (from FIFO)
    ---------------------------------------------------------------------------
    signal curr_instr : decoded_instr_t := DECODED_INSTR_RESET;

    ---------------------------------------------------------------------------
    -- Microcode State
    ---------------------------------------------------------------------------
    signal upc       : ucode_addr_t := (others => '0');
    signal uinstr_r  : uinstr_t := (others => '0');

    ---------------------------------------------------------------------------
    -- Memory State (consolidated into mem_txn_t records)
    ---------------------------------------------------------------------------
    signal mem_pending  : std_logic := '0';
    signal mem_txn      : mem_txn_t := MEM_TXN_RESET;  -- Current transaction request
    signal mem_data_r   : word_t := (others => '0');
    signal locked_op_r  : std_logic := '0';           -- Current instruction needs exclusive access
    signal bus_lock_hold_r : std_logic := '0';        -- Hold bus lock across multi-transaction atomics

    ---------------------------------------------------------------------------
    -- Microcode Temp Registers (dword-only, explicit slot access)
    ---------------------------------------------------------------------------
    -- SLOT_T0 and SLOT_T1 in microcode src_a/src_b/dst fields
    -- Used for GDT descriptor fetch, LGDT/LIDT, and other multi-step sequences
    signal t0_r : word_t := (others => '0');  -- Microcode temp register 0
    signal t1_r : word_t := (others => '0');  -- Microcode temp register 1
    signal t2_r : word_t := (others => '0');  -- Temp for CMPXCHG8B base address
    signal cmpxchg8b_match_r : std_logic := '0';  -- CMPXCHG8B: EDX:EAX matched memory

    -- Resolved microcode source data (muxes temps, mem_data, regfile)
    signal ucode_src_a_data : word_t := (others => '0');  -- Data for microcode src_a slot
    signal ucode_src_b_data : word_t := (others => '0');  -- Data for microcode src_b slot

    ---------------------------------------------------------------------------
    -- Memory Acknowledge (from AXI)
    ---------------------------------------------------------------------------
    signal mem_ack   : std_logic := '0';
    signal mem_rdata : word_t := (others => '0');
    signal mem_rdata_aligned : word_t := (others => '0');  -- Byte-lane extracted/justified read data

    ---------------------------------------------------------------------------
    -- AXI Response Watchdog
    ---------------------------------------------------------------------------
    constant AXI_TIMEOUT_CYCLES : natural := 4096;  -- Max cycles to wait for AXI response
    signal axi_watchdog_cnt : natural range 0 to AXI_TIMEOUT_CYCLES := 0;

    ---------------------------------------------------------------------------
    -- Registered AXI interface signals (clean handshaking)
    ---------------------------------------------------------------------------
    signal mem_pending_prev : std_logic := '0';           -- For edge detection
    signal use_fresh_addr   : std_logic := '0';           -- Use mem_txn directly after ack
    signal mem_txn_latch    : mem_txn_t := MEM_TXN_RESET; -- Latched on txn start

    ---------------------------------------------------------------------------
    -- Effective Address
    ---------------------------------------------------------------------------
    signal eff_addr  : word_t := (others => '0');
    signal eff_addr_16 : std_logic := '0';  -- Effective address size: '1'=16-bit, '0'=32-bit

    ---------------------------------------------------------------------------
    -- Address Generation Unit (AGU)
    ---------------------------------------------------------------------------
    signal agu_rd_base   : word_t := (others => '0');  -- Base register value (latched)
    signal agu_rd_index  : word_t := (others => '0');  -- Index register value (latched)
    signal agu_base      : word_t := (others => '0');   -- Base component (combinational)
    signal agu_scaled    : word_t := (others => '0');   -- Scaled index (combinational)
    signal agu_eff_addr  : word_t := (others => '0');   -- Effective address (before segment)
    signal agu_linear    : word_t := (others => '0');   -- Linear address (with segment base)
    signal agu_next_state: backend_state_t := BE_IDLE; -- State to go to after AGU setup
    signal is_sidt       : std_logic := '0';           -- '1' for SIDT, '0' for SGDT

    ---------------------------------------------------------------------------
    -- Stack State
    ---------------------------------------------------------------------------
    signal stack_data_r : word_t := (others => '0');

    ---------------------------------------------------------------------------
    -- Segment loading state (for protected mode)
    ---------------------------------------------------------------------------
    -- Segment write control record
    type seg_wr_ctrl_t is record
        sel               : std_logic_vector(15 downto 0);
        addr              : seg_addr_t;
        en                : std_logic;
        desc_en           : std_logic;
        desc              : seg_desc_t;
        gdt_hi_addr       : word_t;
        accessed_writeback: std_logic;
    end record seg_wr_ctrl_t;
    constant SEG_WR_CTRL_RESET : seg_wr_ctrl_t := (
        sel => (others => '0'), addr => SEG_DS, en => '0',
        desc_en => '0', desc => SEG_DESC_RESET,
        gdt_hi_addr => (others => '0'), accessed_writeback => '0'
    );
    signal seg_wr_r : seg_wr_ctrl_t := SEG_WR_CTRL_RESET;
    -- FAR transfer temporary state record
    type far_transfer_t is record
        off : word_t;
        esp : word_t;
    end record far_transfer_t;
    constant FAR_TRANSFER_RESET : far_transfer_t := (off => (others => '0'), esp => (others => '0'));
    signal far_r : far_transfer_t := FAR_TRANSFER_RESET;

    ---------------------------------------------------------------------------
    -- Branch/Redirect State
    ---------------------------------------------------------------------------
    signal flush_r        : std_logic := '0';
    signal redirect_eip_r : word_t := (others => '0');
    signal redirect_valid_r : std_logic := '0';

    ---------------------------------------------------------------------------
    -- Control Outputs
    ---------------------------------------------------------------------------
    signal exec_resp_valid_r  : std_logic := '0';
    signal exec_resp_status_r : std_logic_vector(1 downto 0) := "00";
    signal exec_req_ready_r   : std_logic := '0';
    signal exec_req_fire      : std_logic := '0';
    signal exec_active_r      : std_logic := '0';  -- Set when exec_req fires, cleared on return to BE_IDLE
    signal exec_instr_lat     : decoded_instr_t := DECODED_INSTR_RESET;
    signal rf_wr_en_r     : std_logic := '0';
    signal rf_wr_addr_r   : reg_addr_t := (others => '0');
    signal rf_wr_data_r   : word_t := (others => '0');
    signal rf_wr2_en_r    : std_logic := '0';
    signal rf_wr2_addr_r  : reg_addr_t := (others => '0');
    signal rf_wr2_data_r  : word_t := (others => '0');
    signal eip_we_r       : std_logic := '0';
    signal eip_in_r       : word_t := (others => '0');
    signal eflags_we_r    : std_logic := '0';
    signal eflags_in_r    : word_t := (others => '0');
    signal halted_r       : std_logic := '0';
    signal mul_start_r    : std_logic := '0';
    signal mul_is_signed_r: std_logic := '0';
    signal div_start_r    : std_logic := '0';
    -- Exception IDT/entry state record
    type exc_idt_state_t is record
        clear       : std_logic;
        vector      : std_logic_vector(7 downto 0);
        has_error   : std_logic;
        error_code  : word_t;
        idt_lo      : word_t;
        idt_hi      : word_t;
        saved_eip   : word_t;
        saved_cs    : std_logic_vector(15 downto 0);
        saved_eflags: word_t;
    end record exc_idt_state_t;
    constant EXC_IDT_STATE_RESET : exc_idt_state_t := (
        clear => '0', vector => (others => '0'), has_error => '0',
        error_code => (others => '0'), idt_lo => (others => '0'),
        idt_hi => (others => '0'), saved_eip => (others => '0'),
        saved_cs => (others => '0'), saved_eflags => (others => '0')
    );
    signal exc_idt_r : exc_idt_state_t := EXC_IDT_STATE_RESET;
    -- Exception error flags and codes consolidated into record
    signal exc_err_r      : exception_error_t := EXCEPTION_ERROR_CLEAR;
    -- Exception privilege-switch state record
    type exc_cpl_state_t is record
        cpl_change : std_logic;
        old_ss     : std_logic_vector(15 downto 0);
        old_esp    : word_t;
        new_ss     : std_logic_vector(15 downto 0);
        new_esp    : word_t;
        target_dpl : std_logic_vector(1 downto 0);
    end record exc_cpl_state_t;
    constant EXC_CPL_STATE_RESET : exc_cpl_state_t := (
        cpl_change => '0', old_ss => (others => '0'), old_esp => (others => '0'),
        new_ss => (others => '0'), new_esp => (others => '0'), target_dpl => "00"
    );
    signal exc_cpl_r : exc_cpl_state_t := EXC_CPL_STATE_RESET;

    -- Interrupt/trap state record
    type interrupt_state_t is record
        nmi_pending  : std_logic;
        nmi_prev     : std_logic;
        nmi_blocked  : std_logic;
        intr_ack     : std_logic;
        tf_pending   : std_logic;
    end record interrupt_state_t;
    constant INTERRUPT_STATE_RESET : interrupt_state_t := (
        nmi_pending => '0', nmi_prev => '0', nmi_blocked => '0',
        intr_ack => '0', tf_pending => '0'
    );
    signal int_r : interrupt_state_t := INTERRUPT_STATE_RESET;

    -- IRET state record
    type iret_state_t is record
        new_eip    : word_t;
        new_cs     : std_logic_vector(15 downto 0);
        new_eflags : word_t;
        new_esp    : word_t;
        new_ss     : std_logic_vector(15 downto 0);
        cpl_change : std_logic;
        done       : std_logic;
    end record iret_state_t;
    constant IRET_STATE_RESET : iret_state_t := (
        new_eip => (others => '0'), new_cs => (others => '0'),
        new_eflags => (others => '0'), new_esp => (others => '0'),
        new_ss => (others => '0'), cpl_change => '0', done => '0'
    );
    signal iret_r : iret_state_t := IRET_STATE_RESET;

    -- GDTR/IDTR write signals consolidated into records
    signal gdtr_wr_r      : dtr_write_t := DTR_WRITE_RESET;
    signal idtr_wr_r      : dtr_write_t := DTR_WRITE_RESET;

    -- Control Register access record
    type cr_access_t is record
        wr_en   : std_logic;
        wr_addr : std_logic_vector(2 downto 0);
        wr_data : word_t;
        rd_addr : std_logic_vector(2 downto 0);
    end record cr_access_t;
    constant CR_ACCESS_RESET : cr_access_t := (
        wr_en => '0', wr_addr => (others => '0'),
        wr_data => (others => '0'), rd_addr => (others => '0')
    );
    signal cr_r : cr_access_t := CR_ACCESS_RESET;

    -- Debug Register access record
    type dr_access_t is record
        wr_en   : std_logic;
        wr_addr : std_logic_vector(2 downto 0);
        wr_data : word_t;
        rd_addr : std_logic_vector(2 downto 0);
    end record dr_access_t;
    constant DR_ACCESS_RESET : dr_access_t := (
        wr_en => '0', wr_addr => (others => '0'),
        wr_data => (others => '0'), rd_addr => (others => '0')
    );
    signal dr_r : dr_access_t := DR_ACCESS_RESET;

    signal mem_waiting    : std_logic := '0';  -- Memory wait-state collapse flag

    -- INVLPG state record
    type invlpg_t is record
        req    : std_logic;
        linear : word_t;
    end record invlpg_t;
    constant INVLPG_RESET : invlpg_t := (req => '0', linear => (others => '0'));
    signal invlpg_r : invlpg_t := INVLPG_RESET;

    -- GROUP6 state record
    type grp6_instr_t is (GRP6_LLDT, GRP6_LTR, GRP6_VERX, GRP6_LARLSL);
    type grp6_state_t is record
        sel       : std_logic_vector(15 downto 0);
        desc_lo   : word_t;
        desc_hi   : word_t;
        gdt_addr  : word_t;
        dst_upper : std_logic_vector(15 downto 0);
        is_verw   : std_logic;
        is_lsl    : std_logic;
        is_str    : std_logic;
        instr     : grp6_instr_t;
    end record grp6_state_t;
    constant GRP6_STATE_RESET : grp6_state_t := (
        sel => (others => '0'), desc_lo => (others => '0'),
        desc_hi => (others => '0'), gdt_addr => (others => '0'),
        dst_upper => (others => '0'), is_verw => '0', is_lsl => '0',
        is_str => '0', instr => GRP6_LLDT
    );
    signal grp6_r : grp6_state_t := GRP6_STATE_RESET;
    -- LDTR/TR access (type now in pkg_types)
    signal ldtr_r : sys_seg_access_t := SYS_SEG_ACCESS_RESET;
    signal tr_r   : sys_seg_access_t := SYS_SEG_ACCESS_RESET;

    -- Performance counters record
    type perf_counters_t is record
        tsc  : std_logic_vector(63 downto 0);
        pmc0 : std_logic_vector(39 downto 0);
        pmc1 : std_logic_vector(39 downto 0);
    end record perf_counters_t;
    constant PERF_COUNTERS_RESET : perf_counters_t := (
        tsc => (others => '0'), pmc0 => (others => '0'), pmc1 => (others => '0')
    );
    signal perf_r : perf_counters_t := PERF_COUNTERS_RESET;

    -- SYSENTER MSR state record
    type msr_sysenter_t is record
        cs  : word_t;
        esp : word_t;
        eip : word_t;
    end record msr_sysenter_t;
    constant MSR_SYSENTER_RESET : msr_sysenter_t := (
        cs => (others => '0'), esp => (others => '0'), eip => (others => '0')
    );
    signal msr_sysenter_r : msr_sysenter_t := MSR_SYSENTER_RESET;
    signal msr_efer_r     : word_t := (others => '0');

    ---------------------------------------------------------------------------
    -- Microcode Field Extraction
    ---------------------------------------------------------------------------
    signal ui_alu_op     : std_logic_vector(4 downto 0) := (others => '0');
    signal ui_src_a      : reg_addr_t := (others => '0');
    signal ui_src_b      : reg_addr_t := (others => '0');
    signal ui_dst        : reg_addr_t := (others => '0');

    signal ui_dst_we     : std_logic := '0';
    signal ui_use_imm    : std_logic := '0';
    signal ui_mem_rd     : std_logic := '0';
    signal ui_mem_wr     : std_logic := '0';
    signal ui_upd_flags  : std_logic := '0';
    signal ui_end_instr  : std_logic := '0';
    signal ui_next_ua    : std_logic_vector(10 downto 0) := (others => '0');
    signal ui_result_sel : std_logic_vector(1 downto 0) := (others => '0');
    signal ui_special    : std_logic_vector(4 downto 0) := (others => '0');

    -- Stack operation size: 2 for 16-bit, 4 for 32-bit
    signal stack_size : unsigned(2 downto 0) := (others => '0');

    -- Writeback data selection based on result_sel
    signal writeback_data : word_t := (others => '0');
    signal writeback_merged : word_t := (others => '0');  -- Operand-size aware writeback

    -- Operand resolution (like sequencer)
    signal resolved_op1 : reg_addr_t := (others => '0');
    signal resolved_op2 : reg_addr_t := (others => '0');
    signal resolved_dst : reg_addr_t := (others => '0');
    signal resolved_src_a : reg_addr_t := (others => '0');
    signal resolved_src_b : reg_addr_t := (others => '0');

    -- Look-ahead resolved destination for BE_UCODE_LATCH state
    signal resolved_dst_lookahead : reg_addr_t := (others => '0');

    -- String/BOUND ops use t0_r/t1_r for temp storage (mutually exclusive paths)
    -- t0_r: MOVS data, CMPS [ESI], BOUND lower bound
    -- t1_r: MOVS/CMPS ESI save, BOUND upper bound


begin

    ---------------------------------------------------------------------------
    -- Exception Outputs (from consolidated exception_error_t record)
    ---------------------------------------------------------------------------
    db_error      <= exc_err_r.db;       -- #DB: Debug exception
    of_error      <= exc_err_r.of_exc;   -- #OF: Overflow (INTO)
    br_error      <= exc_err_r.br;       -- #BR: BOUND range exceeded
    mf_error      <= exc_err_r.mf;       -- #MF: x87 FPU error
    gp_error      <= exc_err_r.gp;       -- #GP: General protection fault
    gp_error_code <= exc_err_r.gp_code;
    nm_error      <= exc_err_r.nm;       -- #NM: FPU not available
    ss_error      <= exc_err_r.ss;       -- #SS: Stack segment fault
    ss_error_code <= exc_err_r.ss_code;
    np_error      <= exc_err_r.np;       -- #NP: Segment not present
    np_error_code <= exc_err_r.np_code;
    ud_error      <= exc_err_r.ud;       -- #UD: Invalid opcode (runtime)
    ts_error      <= exc_err_r.ts;       -- #TS: Invalid TSS
    ts_error_code <= exc_err_r.ts_code;
    iret_done     <= iret_r.done;      -- IRET completion signal to exception_ctrl

    -- Performance counter outputs for uop pipeline RDTSC/RDPMC
    tsc_out  <= perf_r.tsc;
    pmc0_out <= perf_r.pmc0;
    pmc1_out <= perf_r.pmc1;

    ---------------------------------------------------------------------------
    -- AXI4 Acknowledge (gated by mem_grant to ignore responses meant for others)
    ---------------------------------------------------------------------------
    mem_ack   <= (axi_mem_in.rvalid and mem_grant) when mem_txn_latch.is_write = '0' else
                 (axi_mem_in.bvalid and mem_grant);
    mem_rdata <= axi_mem_in.rdata;

    ---------------------------------------------------------------------------
    -- Memory alignment is centralized in mem_align_ctrl.
    -- It returns right-justified read data for all sizes.
    ---------------------------------------------------------------------------
    mem_rdata_aligned <= mem_rdata;

    ---------------------------------------------------------------------------
    -- AXI4 Output Generation (Registered for clean handshaking)
    -- Address/data is latched on transaction start (rising edge of mem_pending)
    -- This prevents glitches when mem_txn.addr changes while mem_pending='1'
    ---------------------------------------------------------------------------
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' then
                mem_pending_prev <= '0';
                use_fresh_addr <= '0';
                mem_txn_latch.addr <= (others => '0');
                mem_txn_latch.wdata <= (others => '0');
                mem_txn_latch.wstrb <= "1111";
                mem_txn_latch.is_write <= '0';
                mem_txn_latch.exclusive <= '0';
            else
                mem_pending_prev <= mem_pending;

                -- When mem_ack='1' and mem_pending='1', the state machine is setting
                -- up the NEXT request (back-to-back). The new mem_txn.addr won't be
                -- available until AFTER this clock edge, so we set use_fresh_addr
                -- to indicate that on the NEXT clock we should use mem_txn.addr
                -- directly instead of the latched value (which will be stale).
                if mem_ack = '1' and mem_pending = '1' then
                    use_fresh_addr <= '1';
                else
                    use_fresh_addr <= '0';
                end if;

                -- Latch transaction parameters on rising edge of mem_pending
                -- OR when transaction type changes (read->write or write->read)
                -- OR when mem_ack just arrived (back-to-back request starting immediately)
                -- This handles read-modify-write sequences where mem_pending
                -- stays '1' but we transition from read to write.
                -- Also handles sequential reads (like IDT low/high dword reads) where
                -- mem_pending stays '1' and mem_ack indicates the previous completed.
                -- Note: when mem_ack='1' AND mem_pending='1', the state machine is
                -- simultaneously completing one request and starting another, so we
                -- need to re-latch the new parameters.
                if mem_pending = '1' and (mem_pending_prev = '0' or
                                          mem_txn.is_write /= mem_txn_latch.is_write or
                                          mem_ack = '1') then
                    mem_txn_latch.addr <= mem_txn.addr;
                    mem_txn_latch.wdata <= mem_txn.wdata;
                    mem_txn_latch.wstrb <= mem_txn.wstrb;
                    mem_txn_latch.is_write <= mem_txn.is_write;
                    mem_txn_latch.exclusive <= mem_txn.exclusive;
                end if;
            end if;
        end if;
    end process;

    -- Combinational AXI output using latched values
    -- IMPORTANT: Suppress arvalid when mem_ack='1' to prevent spurious re-requests
    -- on the cycle when we're completing a transaction
    process(all)
    begin
        axi_mem_out <= AXI4_MASTER_OUT_INIT;
        -- Always keep rready high to accept responses
        axi_mem_out.rready <= '1';
        axi_mem_out.bready <= '1';

        if mem_pending = '1' and mem_ack = '0' then
            -- Transaction in progress and not completing this cycle
            if mem_pending_prev = '1' and use_fresh_addr = '0' then
                -- Continuation: use latched values
                -- (But NOT if use_fresh_addr='1', which means we just got an ack
                -- and the state machine has set up new address in mem_txn)
                if mem_txn_latch.is_write = '0' then
                    axi_mem_out.arvalid <= '1';
                    axi_mem_out.araddr <= (63 downto 32 => '0') & mem_txn_latch.addr;
                    axi_mem_out.arlock <= mem_txn_latch.exclusive;
                else
                    axi_mem_out.awvalid <= '1';
                    axi_mem_out.awaddr <= (63 downto 32 => '0') & mem_txn_latch.addr;
                    axi_mem_out.awlock <= mem_txn_latch.exclusive;
                    axi_mem_out.wvalid <= '1';
                    axi_mem_out.wdata <= mem_txn_latch.wdata;
                    axi_mem_out.wstrb <= mem_txn_latch.wstrb;
                    axi_mem_out.wlast <= '1';
                end if;
            else
                -- Transaction starting OR back-to-back after ack: use current values
                -- (use_fresh_addr='1' means we got ack last clock and state machine
                -- has the new request ready in mem_txn)
                if mem_txn.is_write = '0' then
                    axi_mem_out.arvalid <= '1';
                    axi_mem_out.araddr <= (63 downto 32 => '0') & mem_txn.addr;
                    axi_mem_out.arlock <= mem_txn.exclusive;
                else
                    axi_mem_out.awvalid <= '1';
                    axi_mem_out.awaddr <= (63 downto 32 => '0') & mem_txn.addr;
                    axi_mem_out.awlock <= mem_txn.exclusive;
                    axi_mem_out.wvalid <= '1';
                    axi_mem_out.wdata <= mem_txn.wdata;
                    axi_mem_out.wstrb <= mem_txn.wstrb;
                    axi_mem_out.wlast <= '1';
                end if;
            end if;
        end if;
        -- When mem_ack='1', we suppress arvalid/awvalid to prevent re-request
    end process;

    ---------------------------------------------------------------------------
    -- AXI Response Watchdog
    -- Counts cycles while mem_pending='1' without receiving mem_ack.
    -- Fires assertion in simulation if AXI slave never responds.
    ---------------------------------------------------------------------------
    process(clk)
    begin
        if rising_edge(clk) then
            if rst = '1' or mem_pending = '0' or mem_ack = '1' then
                axi_watchdog_cnt <= 0;
            elsif mem_pending = '1' then
                if axi_watchdog_cnt < AXI_TIMEOUT_CYCLES then
                    axi_watchdog_cnt <= axi_watchdog_cnt + 1;
                end if;
            end if;
            -- synthesis translate_off
            assert axi_watchdog_cnt < AXI_TIMEOUT_CYCLES
                report "EXECUTOR AXI WATCHDOG: no response after " &
                       integer'image(AXI_TIMEOUT_CYCLES) & " cycles" &
                       " addr=" & to_hstring(mem_txn_latch.addr) &
                       " is_write=" & std_logic'image(mem_txn_latch.is_write)
                severity failure;
            -- synthesis translate_on
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- Microcode Field Extraction (from latched uinstr_r, NOT from combinational ucode_data)
    -- Note: IMM and MEM_SZ fields removed in 48-bit compression (dead code)
    ---------------------------------------------------------------------------
    ui_alu_op    <= uinstr_r(UINSTR_ALU_OP_HI downto UINSTR_ALU_OP_LO);
    ui_src_a     <= uinstr_r(UINSTR_SRC_A_HI downto UINSTR_SRC_A_LO);
    ui_src_b     <= uinstr_r(UINSTR_SRC_B_HI downto UINSTR_SRC_B_LO);
    ui_dst       <= uinstr_r(UINSTR_DST_HI downto UINSTR_DST_LO);
    ui_dst_we    <= uinstr_r(UINSTR_DST_WE);
    ui_use_imm   <= uinstr_r(UINSTR_USE_IMM);
    ui_mem_rd    <= uinstr_r(UINSTR_MEM_RD);
    ui_mem_wr    <= uinstr_r(UINSTR_MEM_WR);
    ui_upd_flags <= uinstr_r(UINSTR_UPD_FLAGS);
    ui_end_instr  <= uinstr_r(UINSTR_END_INSTR);
    ui_next_ua    <= uinstr_r(UINSTR_NEXT_UA_HI downto UINSTR_NEXT_UA_LO);
    ui_result_sel <= uinstr_r(UINSTR_RESULT_SEL_HI downto UINSTR_RESULT_SEL_LO);
    ui_special    <= uinstr_r(UINSTR_SPECIAL_HI downto UINSTR_SPECIAL_LO);

    -- Writeback data mux based on result_sel
    -- RESULT_ADDR uses curr_instr.eff_addr (decoder-computed effective address)
    writeback_data <= alu_result                 when ui_result_sel = RESULT_ALU else
                      mem_data_r                 when ui_result_sel = RESULT_MEM else
                      curr_instr.imm32           when ui_result_sel = RESULT_IMM else
                      curr_instr.eff_addr;

    -- Operand-size aware writeback using apply_write_mask from frontend_pkg
    -- The mask is computed in the decoder and handles byte/word/dword merging
    -- When use_imm='1' and 16-bit, the destination is read on port B (port A has source for alu_a)
    writeback_merged <= apply_write_mask(rf_rd_data_b, writeback_data, curr_instr.dst_write_mask)
                            when curr_instr.op_typ /= OP_TYP_DWORD and ui_use_imm = '1' and ui_dst_we = '1' else
                        apply_write_mask(rf_rd_data_a, writeback_data, curr_instr.dst_write_mask);

    -- Drive mem_txn.exclusive from locked_op_r for AXI4 exclusive access
    -- This signal is latched along with other transaction parameters
    mem_txn.exclusive <= locked_op_r;

    -- Bus lock hold: stays asserted across multiple transactions for CMPXCHG8B
    -- This must be respected by the interconnect to block other masters
    bus_lock_hold <= bus_lock_hold_r;

    ---------------------------------------------------------------------------
    -- Operand Resolution (from operand_class + ModR/M)
    ---------------------------------------------------------------------------
    -- Resolves SLOT_OP1/SLOT_OP2 to actual register addresses
    -- Uses pre-computed dst_reg_addr/src_reg_addr from decoder for byte ops
    process(all)
    begin
        -- Default: use pre-computed addresses from decoder
        -- dst_reg_addr already handles byte reg 4-7 -> 0-3 mapping
        resolved_op1 <= curr_instr.dst_reg_addr;
        resolved_op2 <= curr_instr.src_reg_addr;

        -- For operand classes that don't use the dst/src pattern, override
        case curr_instr.dec_entry(DEC_OPD_CLASS_HI downto DEC_OPD_CLASS_LO) is
            when OPC_REG_RM =>
                -- dst=reg, src=r/m: resolved_op1=dst, resolved_op2=src
                -- Decoder sets dst_reg_addr=modrm_reg, src_reg_addr=modrm_rm (with byte mapping)
                null;  -- Use defaults

            when OPC_RM_REG =>
                -- dst=r/m, src=reg: resolved_op1=dst, resolved_op2=src
                -- Decoder sets dst_reg_addr=modrm_rm, src_reg_addr=modrm_reg (with byte mapping)
                null;  -- Use defaults

            when OPC_ACC_IMM =>
                -- dst=EAX/AL, src=imm: resolved_op2 unused
                resolved_op2 <= (others => '0');

            when OPC_RM_IMM =>
                -- dst=r/m, src=imm: resolved_op2 unused
                resolved_op2 <= (others => '0');

            when OPC_REG_ONLY =>
                -- dst=opcode[2:0]: resolved_op2 unused
                -- Decoder sets dst_reg_addr with byte mapping
                resolved_op2 <= (others => '0');

            when others =>
                resolved_op1 <= (others => '0');
                resolved_op2 <= (others => '0');
        end case;
    end process;

    -- Resolve microcode slots to actual registers
    resolved_dst <= resolved_op1 when ui_dst = SLOT_OP1 else
                    resolved_op2 when ui_dst = SLOT_OP2 else
                    REG_ESP      when ui_dst = SLOT_ESP else
                    ui_dst;

    resolved_src_a <= resolved_op1 when ui_src_a = SLOT_OP1 else
                      resolved_op2 when ui_src_a = SLOT_OP2 else
                      REG_ESP      when ui_src_a = SLOT_ESP else
                      ui_src_a;

    resolved_src_b <= resolved_op1 when ui_src_b = SLOT_OP1 else
                      resolved_op2 when ui_src_b = SLOT_OP2 else
                      REG_ESP      when ui_src_b = SLOT_ESP else
                      ui_src_b;

    -- Look-ahead resolved_dst using ucode_data (for BE_UCODE_LATCH state)
    -- This is needed because uinstr_r hasn't been latched yet in BE_UCODE_LATCH
    resolved_dst_lookahead <= resolved_op1 when ucode_data(UINSTR_DST_HI downto UINSTR_DST_LO) = SLOT_OP1 else
                              resolved_op2 when ucode_data(UINSTR_DST_HI downto UINSTR_DST_LO) = SLOT_OP2 else
                              REG_ESP      when ucode_data(UINSTR_DST_HI downto UINSTR_DST_LO) = SLOT_ESP else
                              ucode_data(UINSTR_DST_HI downto UINSTR_DST_LO);

    ---------------------------------------------------------------------------
    -- Microcode Source Data Resolution
    ---------------------------------------------------------------------------
    -- Mux actual data values for microcode operands based on slot type
    -- For register slots, use rf_rd_data; for temps, use temp registers
    -- For mem/imm slots, use mem_data_r/imm32
    ucode_src_a_data <= t0_r when ui_src_a = SLOT_T0 else
                        t1_r when ui_src_a = SLOT_T1 else
                        mem_data_r    when ui_src_a = SLOT_MEM else
                        curr_instr.imm32 when ui_src_a = SLOT_IMM else
                        rf_rd_data_a;  -- Default: register file data

    ucode_src_b_data <= t0_r when ui_src_b = SLOT_T0 else
                        t1_r when ui_src_b = SLOT_T1 else
                        mem_data_r    when ui_src_b = SLOT_MEM else
                        curr_instr.imm32 when ui_src_b = SLOT_IMM else
                        rf_rd_data_b;  -- Default: register file data

    ---------------------------------------------------------------------------
    -- Output Assignments
    ---------------------------------------------------------------------------
    exec_req_ready  <= exec_req_ready_r;
    exec_resp_valid <= exec_resp_valid_r;
    exec_resp_status<= exec_resp_status_r;
    flush           <= flush_r;
    redirect_eip    <= redirect_eip_r;
    redirect_valid  <= redirect_valid_r;
    rf_wr_en        <= rf_wr_en_r;
    rf_wr_addr      <= rf_wr_addr_r;
    rf_wr_data      <= rf_wr_data_r;
    rf_wr2_en       <= rf_wr2_en_r;
    rf_wr2_addr     <= rf_wr2_addr_r;
    rf_wr2_data     <= rf_wr2_data_r;
    eip_we          <= eip_we_r;
    eip_in          <= eip_in_r;
    eflags_we       <= eflags_we_r;
    eflags_in       <= eflags_in_r;
    halted          <= halted_r;
    intr_ack        <= int_r.intr_ack;
    tf_trap         <= '1' when state = BE_TF_TRAP else '0';
    efer_nxe        <= msr_efer_r(EFER_NXE_BIT);
    exc_clear       <= exc_idt_r.clear;
    ucode_addr      <= upc;
    mul_start       <= mul_start_r;
    div_start       <= div_start_r;

    -- Request/response handshake
    exec_req_fire <= exec_req_valid and exec_req_ready_r;
    exec_resp_status_r <= "00";

    exec_req_ready_r <= '1' when
        (state = BE_IDLE and flush_r = '0' and exec_resp_valid_r = '0' and
         not (int_r.tf_pending = '1' and eflags_out(FLAG_TF) = '1') and
         not (int_r.nmi_pending = '1' and int_r.nmi_blocked = '0' and pipe_empty = '1') and
         not (intr = '1' and eflags_out(FLAG_IF) = '1' and pipe_empty = '1') and
         exc_pending = '0')
        else '0';

    -- Segment register write outputs (directly from registered signals)
    seg_wr_en       <= seg_wr_r.en;
    seg_wr_addr     <= seg_wr_r.addr;
    seg_wr_sel      <= seg_wr_r.sel;
    -- cr_wr_en/addr/data are driven by _r signals (see below), not here
    gdtr_wr         <= gdtr_wr_r;
    idtr_wr         <= idtr_wr_r;
    seg_wr_desc_en  <= seg_wr_r.desc_en;
    seg_wr_desc     <= seg_wr_r.desc;
    ldtr_wr         <= ldtr_r;
    tr_wr           <= tr_r;
    invlpg_req      <= invlpg_r.req;
    invlpg_linear   <= invlpg_r.linear;
    -- NOTE: Cache control signals (dcache_flush_all, icache_flush_all, dcache_inv_line,
    -- icache_inv_line, cache_inv_addr, wb_drain_req) are driven from the main process
    -- to avoid multiple driver issues. They are cleared each cycle and set only in
    -- specific states like CMPXCHG8B.
    ---------------------------------------------------------------------------
    -- ALU Interface
    ---------------------------------------------------------------------------
    alu_op          <= alu_op_decode(ui_alu_op);
    alu_a           <= -- For byte ops with high-byte destination (AH/CH/DH/BH), extract bits 15:8
                       -- This is needed for CMP AH,imm and similar ops where the ALU needs the high byte
                       x"000000" & rf_rd_data_a(15 downto 8) when
                           curr_instr.op_typ = OP_TYP_BYTE and
                           curr_instr.dst_write_mask = "0010" else
                       rf_rd_data_a;
    alu_b           <= rf_rd_data_b when ui_use_imm = '0' else
                       curr_instr.imm32;
    alu_cf_in       <= eflags_out(0);    -- CF is bit 0
    -- Operand size directly from decode ROM (op_typ: "00"=byte, "01"=word, "10"=dword)
    alu_op_size     <= curr_instr.op_typ;

    -- Memory operand size for alignment controller
    -- SGDT/SIDT: WR1 is DWORD (limit+base[15:0]), WR2 is WORD (base[31:16])
    -- LGDT/LIDT: Force DWORD reads for microcode memory ops (modrm_reg 010=LGDT, 011=LIDT)
    mem_op_size     <= OP_TYP_WORD when state = BE_SxDT_WR2 or state = BE_SxDT_WR2_WAIT or
                                        state = BE_LXS_SEG_RD or state = BE_LXS_SEG_WAIT or
                                        -- FAR JMP/CALL selector read is always WORD (16-bit)
                                        state = BE_FAR_JMP or
                                        state = BE_FAR_CALL_RD_SEL or
                                        state = BE_FAR_CALL_RD_SEL_WAIT else
                       OP_TYP_DWORD when state = BE_SxDT_WR1 or state = BE_SxDT_WR1_WAIT else
                       OP_TYP_DWORD when state = BE_MEM_READ and
                                         curr_instr.instr_id = INSTR_GROUP7 and
                                         (curr_instr.modrm_reg = "010" or
                                          curr_instr.modrm_reg = "011") else
                       -- GDT/LDT descriptor reads are always DWORD regardless of
                       -- operand size prefix (far transfers, MOV Sreg, IRET)
                       OP_TYP_DWORD when state = BE_MEM_READ and
                                         curr_instr.desc_load = '1' else
                       -- GDT/LDT descriptor reads that bypass BE_MEM_READ
                       -- (GROUP6, LAR, LSL) must also force DWORD
                       OP_TYP_DWORD when state = BE_GRP6_GDT_RD1 or
                                         state = BE_GRP6_GDT_RD1_WAIT or
                                         state = BE_GRP6_GDT_RD2 or
                                         state = BE_GRP6_GDT_RD2_WAIT or
                                         state = BE_LTR_SET_BUSY or
                                         state = BE_LTR_SET_BUSY_WAIT else
                       curr_instr.op_typ;

    -- Effective address size: '1' = 16-bit addressing, '0' = 32-bit addressing
    -- Real mode (CS.D=0): default 16-bit; Protected mode (CS.D=1): default 32-bit
    -- Address prefix (67h) toggles the default
    eff_addr_16 <= (not cs_db) xor curr_instr.prefix_addr_sz;

    -- Stack operation size: 2 for 16-bit operands (WORD), 4 for 32-bit (DWORD)
    -- Used by PUSH, POP, CALL, RET
    stack_size <= to_unsigned(2, 3) when curr_instr.op_typ = OP_TYP_WORD else
                  to_unsigned(4, 3);

    ---------------------------------------------------------------------------
    -- Address Generation Unit (AGU) Combinational Logic
    -- Computes linear address from: base + (index * scale) + displacement + segment_base
    ---------------------------------------------------------------------------
    process(all)
        variable scale_shift : natural range 0 to 3;
        variable tmp_base    : word_t;
        variable tmp_scaled  : word_t;
        variable tmp_eff     : word_t;
    begin
        -- Base component
        if curr_instr.addr_has_base = '1' then
            tmp_base := agu_rd_base;
        else
            tmp_base := (others => '0');
        end if;
        agu_base <= tmp_base;

        -- Index component (with scaling from SIB)
        if curr_instr.addr_has_index = '1' then
            scale_shift := safe_to_nat(unsigned(curr_instr.sib_scale));
            tmp_scaled := std_logic_vector(shift_left(unsigned(agu_rd_index), scale_shift));
        else
            tmp_scaled := (others => '0');
        end if;
        agu_scaled <= tmp_scaled;

        -- Effective address = base + scaled_index + displacement
        -- Use eff_addr signal (set at decode, can be incremented by microcode)
        tmp_eff := std_logic_vector(
            unsigned(tmp_base) + unsigned(tmp_scaled) + unsigned(eff_addr)
        );

        -- 16-bit addressing: mask to 16 bits
        if eff_addr_16 = '1' then
            tmp_eff(31 downto 16) := (others => '0');
        end if;
        agu_eff_addr <= tmp_eff;

        -- Linear address = segment_base + effective_address
        agu_linear <= std_logic_vector(unsigned(seg_rd_base) + unsigned(tmp_eff));
    end process;

    ---------------------------------------------------------------------------
    -- Register Read Addresses
    -- State-specific overrides take priority over sub-dword merge.
    -- For byte/word ops (dst_we='1'), read destination register for merge:
    --   port A when use_imm='0', port B when use_imm='1'.
    -- In BE_UCODE_LATCH, use ucode_data (lookahead) since uinstr_r not yet latched.
    ---------------------------------------------------------------------------
    rf_addr_mux_proc : process(all)
    begin
        -- Defaults: use resolved source operands from micro-op
        rf_rd_addr_a <= resolved_src_a;
        rf_rd_addr_b <= resolved_src_b;

        -- Sub-dword merge: read destination register for byte/word read-modify-write
        if curr_instr.op_typ /= OP_TYP_DWORD and ui_dst_we = '1' then
            if ui_use_imm = '0' then
                rf_rd_addr_a <= resolved_dst;
            else
                rf_rd_addr_b <= resolved_dst;
            end if;
        end if;

        -- State-specific overrides (highest priority, last-assignment-wins)
        case state is
            when BE_AGU_SETUP | BE_AGU_LATCH =>
                rf_rd_addr_a <= curr_instr.addr_base_reg;
                rf_rd_addr_b <= curr_instr.addr_index_reg;

            when BE_LMSW | BE_MOV_TO_SEG | BE_GRP6_CHECK =>
                rf_rd_addr_a <= curr_instr.modrm_rm;

            when BE_ARPL =>
                rf_rd_addr_a <= curr_instr.modrm_rm;
                rf_rd_addr_b <= curr_instr.modrm_reg;

            when BE_ARPL_MEM_RD_WAIT =>
                rf_rd_addr_b <= curr_instr.modrm_reg;

            when BE_RDMSR =>
                rf_rd_addr_a <= REG_ECX;

            when BE_WRMSR =>
                rf_rd_addr_a <= REG_ECX;
                rf_rd_addr_b <= REG_EAX;

            when BE_SYSEXIT =>
                rf_rd_addr_a <= REG_ECX;
                rf_rd_addr_b <= REG_EDX;

            when BE_CPUID | BE_CPUID_WRITE_CD =>
                rf_rd_addr_a <= REG_EAX;

            when BE_CMPXCHG8B_RD2_WAIT =>
                rf_rd_addr_a <= REG_EAX;
                rf_rd_addr_b <= REG_EDX;

            when BE_CMPXCHG8B_WR1 =>
                rf_rd_addr_a <= REG_EBX;

            when BE_CMPXCHG8B_WR1_WAIT =>
                rf_rd_addr_a <= REG_EBX;
                rf_rd_addr_b <= REG_ECX;

            when BE_CMPXCHG8B_WR2 | BE_CMPXCHG8B_WR2_WAIT =>
                rf_rd_addr_b <= REG_ECX;

            when BE_BOUND_RD1 =>
                rf_rd_addr_a <= curr_instr.modrm_reg;

            when BE_EXC_IDT_WAIT2 |
                 BE_EXC_TSS_RD_ESP_WAIT | BE_EXC_TSS_RD_SS_WAIT |
                 BE_EXC_PUSH_OLD_SS | BE_EXC_PUSH_OLD_SS_WAIT |
                 BE_EXC_PUSH_OLD_ESP | BE_EXC_PUSH_OLD_ESP_WAIT |
                 BE_EXC_PUSH_EFLAGS | BE_EXC_PUSH_EFLAGS_WAIT |
                 BE_EXC_PUSH_CS | BE_EXC_PUSH_CS_WAIT |
                 BE_EXC_PUSH_EIP | BE_EXC_PUSH_EIP_WAIT |
                 BE_EXC_PUSH_ERROR | BE_EXC_PUSH_ERROR_WAIT |
                 BE_IRET_POP_EIP | BE_IRET_POP_EIP_WAIT |
                 BE_IRET_POP_CS | BE_IRET_POP_CS_WAIT |
                 BE_IRET_POP_EFLAGS | BE_IRET_POP_EFLAGS_WAIT |
                 BE_IRET_POP_ESP | BE_IRET_POP_ESP_WAIT |
                 BE_IRET_POP_SS | BE_IRET_POP_SS_WAIT |
                 BE_FAR_CALL_PUSH_CS | BE_FAR_CALL_PUSH_CS_WAIT |
                 BE_FAR_CALL_PUSH_EIP | BE_FAR_CALL_PUSH_EIP_WAIT |
                 BE_FAR_CALL_RD_SEL | BE_FAR_CALL_RD_SEL_WAIT |
                 BE_RETF_POP_EIP | BE_RETF_POP_EIP_WAIT |
                 BE_RETF_POP_CS | BE_RETF_POP_CS_WAIT =>
                rf_rd_addr_a <= REG_ESP;

            when BE_LXS_RD_WAIT | BE_LXS_SEG_RD | BE_LXS_SEG_WAIT =>
                rf_rd_addr_a <= curr_instr.modrm_reg;

            when BE_SYS_SEG_STORE_SETUP =>
                rf_rd_addr_b <= curr_instr.modrm_rm;

            when BE_LARLSL_COMMIT =>
                rf_rd_addr_b <= curr_instr.modrm_reg;

            when BE_SMSW =>
                rf_rd_addr_b <= curr_instr.modrm_rm;

            when BE_UCODE_LATCH =>
                if curr_instr.op_typ /= OP_TYP_DWORD and
                   ucode_data(UINSTR_DST_WE) = '1' then
                    if ucode_data(UINSTR_USE_IMM) = '0' then
                        rf_rd_addr_a <= resolved_dst_lookahead;
                    else
                        rf_rd_addr_b <= resolved_dst_lookahead;
                    end if;
                end if;

            when others =>
                null;  -- sub-dword merge from above applies
        end case;
    end process;
    cr_rd_addr   <= cr_r.rd_addr;
    cr_wr_en     <= cr_r.wr_en;
    cr_wr_addr   <= cr_r.wr_addr;
    cr_wr_data   <= cr_r.wr_data;
    dr_rd_addr   <= dr_r.rd_addr;
    dr_wr_en     <= dr_r.wr_en;
    dr_wr_addr   <= dr_r.wr_addr;
    dr_wr_data   <= dr_r.wr_data;
    -- seg_rd_addr: Select which segment to read
    -- During exception privilege check, need to read SS for old SS:ESP
    seg_rd_addr  <= SEG_SS when state = BE_EXC_IDT_WAIT2 else
                    curr_instr.segment when curr_instr.segment /= SEG_NONE else SEG_DS;

    ---------------------------------------------------------------------------
    -- Main FSM
    ---------------------------------------------------------------------------
    process(clk)
        variable call_ret_addr_v : word_t;  -- Temporary for CALL return address
        variable mul_merge_v    : word_t;  -- Merge source for MUL writeback
        -- LAR/LSL 16-bit merge temporaries
        variable lsl_full_v    : std_logic_vector(31 downto 0);
        variable lar_full_v    : std_logic_vector(31 downto 0);
        -- FXAM instruction temporaries
        variable fxam_unpacked_v : ext80_unpacked_t;
        variable fxam_class_v    : ext80_class_t;
        variable fxam_c3_v, fxam_c2_v, fxam_c0_v : std_logic;

        procedure advance_eip is
        begin
            eip_we_r <= '1';
            eip_in_r <= std_logic_vector(unsigned(curr_instr.eip) +
                        unsigned(curr_instr.instr_len));
        end procedure;

        procedure raise_gp(code : word_t) is
        begin
            exc_err_r.gp <= '1';
            exc_err_r.gp_code <= code;
            state <= BE_IDLE;
        end procedure;

        procedure raise_ud is
        begin
            exc_err_r.ud <= '1';
            state <= BE_IDLE;
        end procedure;

        procedure raise_ts(code : word_t) is
        begin
            exc_err_r.ts <= '1';
            exc_err_r.ts_code <= code;
            state <= BE_IDLE;
        end procedure;

        procedure raise_np(code : word_t) is
        begin
            exc_err_r.np <= '1';
            exc_err_r.np_code <= code;
            state <= BE_IDLE;
        end procedure;

        procedure set_zf(val : std_logic) is
        begin
            eflags_we_r <= '1';
            eflags_in_r <= eflags_out(31 downto 7) & val & eflags_out(5 downto 0);
        end procedure;

        -- Exception stack push: decrement ESP, write value, advance state.
        -- Real mode: 16-bit push (-2, "0011" strobe); Prot mode: 32-bit push (-4, "1111").
        -- Updates t0_r with new ESP for chained pushes.
        procedure exc_push(esp_src : word_t; value : word_t; next_st : backend_state_t) is
        begin
            rf_wr2_en_r <= '1';
            rf_wr2_addr_r <= REG_ESP;
            if cpu_mode = '0' then
                rf_wr2_data_r <= esp_src(31 downto 16) &
                                 std_logic_vector(unsigned(esp_src(15 downto 0)) - 2);
                t0_r <= esp_src(31 downto 16) &
                        std_logic_vector(unsigned(esp_src(15 downto 0)) - 2);
                mem_txn.addr <= x"0000" & std_logic_vector(unsigned(esp_src(15 downto 0)) - 2);
                mem_txn.wdata <= x"0000" & value(15 downto 0);
                mem_txn.wstrb <= "0011";
            else
                rf_wr2_data_r <= std_logic_vector(unsigned(esp_src) - 4);
                t0_r <= std_logic_vector(unsigned(esp_src) - 4);
                mem_txn.addr <= std_logic_vector(unsigned(esp_src) - 4);
                mem_txn.wdata <= value;
                mem_txn.wstrb <= "1111";
            end if;
            mem_txn.is_write <= '1';
            mem_pending <= '1';
            state <= next_st;
        end procedure;

        -- Save CS/EFLAGS, flush pipeline, start IDT/IVT read for given vector
        procedure start_idt_read(vector : std_logic_vector(7 downto 0)) is
        begin
            exc_idt_r.saved_cs <= cs_selector;
            exc_idt_r.saved_eflags <= eflags_out;
            flush_r <= '1';
            if cpu_mode = '0' then
                mem_txn.addr(9 downto 2) <= vector;
                mem_txn.addr(1 downto 0) <= "00";
                mem_txn.addr(31 downto 10) <= (others => '0');
            else
                mem_txn.addr <= std_logic_vector(unsigned(idtr_rd.base) +
                           (unsigned(vector) & "000"));
            end if;
            mem_txn.is_write <= '0';
            mem_txn.wstrb <= "0000";
            mem_pending <= '1';
            state <= BE_EXC_IDT_WAIT;
        end procedure;

        -- Parse descriptor from t0_r/t1_r, commit to segment file, update EIP, flush
        procedure commit_desc_and_jump is
        begin
            seg_wr_r.desc_en <= '1';
            seg_wr_r.desc.base <= t1_r(31 downto 24) &
                                  t1_r(7 downto 0) &
                                  t0_r(31 downto 16);
            seg_wr_r.desc.seg_limit <= t1_r(19 downto 16) &
                                       t0_r(15 downto 0);
            seg_wr_r.desc.rights <= t1_r(15 downto 8);
            seg_wr_r.desc.flags <= t1_r(23 downto 20);
            seg_wr_r.desc.selector <= seg_wr_r.sel;
            eip_we_r <= '1';
            eip_in_r <= far_r.off;
            flush_r <= '1';
            redirect_valid_r <= '1';
            redirect_eip_r <= far_r.off;
        end procedure;
    begin
        if rising_edge(clk) then
            if rst = '1' then
                state <= BE_IDLE;
                curr_instr <= DECODED_INSTR_RESET;
                upc <= (others => '0');
                uinstr_r <= (others => '0');
                mem_pending <= '0';
                mem_txn.is_write <= '0';
                mem_txn.addr <= (others => '0');
                mem_txn.wdata <= (others => '0');
                mem_data_r <= (others => '0');
                -- Note: mem_txn.exclusive is driven by concurrent statement (mem_txn.exclusive <= locked_op_r)
                locked_op_r <= '0';
                t0_r <= (others => '0');
                t1_r <= (others => '0');
                cmpxchg8b_match_r <= '0';
                eff_addr <= (others => '0');
                stack_data_r <= (others => '0');
                flush_r <= '0';
                redirect_eip_r <= (others => '0');
                redirect_valid_r <= '0';
                exec_resp_valid_r <= '0';
                exec_active_r <= '0';
                exec_instr_lat <= DECODED_INSTR_RESET;
                rf_wr_en_r <= '0';
                rf_wr_addr_r <= (others => '0');
                rf_wr_data_r <= (others => '0');
                rf_wr2_en_r <= '0';
                rf_wr2_addr_r <= (others => '0');
                rf_wr2_data_r <= (others => '0');
                eip_we_r <= '0';
                eip_in_r <= (others => '0');
                eflags_we_r <= '0';
                eflags_in_r <= (others => '0');
                halted_r <= '0';
                exc_idt_r.clear <= '0';
                exc_err_r <= EXCEPTION_ERROR_CLEAR;
                iret_r.done <= '0';
                gdtr_wr_r <= DTR_WRITE_RESET;
                idtr_wr_r <= DTR_WRITE_RESET;
                cr_r.wr_en <= '0';
                cr_r.wr_addr <= (others => '0');
                cr_r.wr_data <= (others => '0');
                cr_r.rd_addr <= (others => '0');
                dr_r.wr_en <= '0';
                dr_r.wr_addr <= (others => '0');
                dr_r.wr_data <= (others => '0');
                dr_r.rd_addr <= (others => '0');
                -- INVLPG signals
                invlpg_r.req <= '0';
                invlpg_r.linear <= (others => '0');
                -- GROUP6 (SLDT/STR/LLDT/LTR/VERR/VERW) signals
                grp6_r.sel <= (others => '0');
                grp6_r.desc_lo <= (others => '0');
                grp6_r.desc_hi <= (others => '0');
                grp6_r.gdt_addr <= (others => '0');
                grp6_r.dst_upper <= (others => '0');
                grp6_r.is_verw <= '0';
                grp6_r.is_lsl <= '0';
                ldtr_r.wr_sel <= '0';
                ldtr_r.sel_in <= (others => '0');
                ldtr_r.wr_desc <= '0';
                ldtr_r.desc_out <= SEG_DESC_RESET;
                tr_r.wr_sel <= '0';
                tr_r.sel_in <= (others => '0');
                tr_r.wr_desc <= '0';
                tr_r.desc_out <= SEG_DESC_RESET;
                perf_r.tsc <= (others => '0');
                perf_r.pmc0 <= (others => '0');
                perf_r.pmc1 <= (others => '0');
                -- Segment loading signals
                seg_wr_r.en <= '0';
                seg_wr_r.sel <= (others => '0');
                seg_wr_r.addr <= SEG_DS;
                seg_wr_r.desc_en <= '0';
                seg_wr_r.desc <= SEG_DESC_RESET;
                seg_wr_r.gdt_hi_addr <= (others => '0');
                seg_wr_r.accessed_writeback <= '0';
                far_r.off <= (others => '0');
                far_r.esp <= (others => '0');
                -- AGU signals
                agu_rd_base <= (others => '0');
                agu_rd_index <= (others => '0');
                agu_next_state <= BE_IDLE;
                mul_start_r <= '0';
                mul_is_signed_r <= '0';
                div_start_r <= '0';

            else
                -- Clear single-cycle signals
                rf_wr_en_r <= '0';
                rf_wr2_en_r <= '0';
                eip_we_r <= '0';
                eflags_we_r <= '0';
                flush_r <= '0';
                redirect_valid_r <= '0';
                exc_idt_r.clear <= '0';
                exc_err_r <= EXCEPTION_ERROR_CLEAR;
                iret_r.done <= '0';
                mul_start_r <= '0';
                div_start_r <= '0';
                gdtr_wr_r.wr_en <= '0';
                idtr_wr_r.wr_en <= '0';
                cr_r.wr_en <= '0';
                dr_r.wr_en <= '0';
                seg_wr_r.en <= '0';
                seg_wr_r.desc_en <= '0';
                -- Cache control signals (cleared each cycle, set only in specific states)
                dcache_flush_all <= '0';
                icache_flush_all <= '0';
                dcache_inv_line  <= '0';
                icache_inv_line  <= '0';
                cache_inv_addr   <= (others => '0');
                wb_drain_req     <= '0';
                clflush_bcast_req  <= '0';
                clflush_bcast_addr <= (others => '0');
                -- Clear INVLPG request each cycle (it pulses for one cycle)
                invlpg_r.req <= '0';
                -- Clear GROUP6 (LDTR/TR) write enables each cycle (pulse for one cycle)
                ldtr_r.wr_sel <= '0';
                ldtr_r.wr_desc <= '0';
                tr_r.wr_sel <= '0';
                tr_r.wr_desc <= '0';
                -- Increment TSC every cycle
                perf_r.tsc <= std_logic_vector(unsigned(perf_r.tsc) + 1);
                -- Increment PMCs every cycle (count clocks, not events)
                perf_r.pmc0 <= std_logic_vector(unsigned(perf_r.pmc0) + 1);
                perf_r.pmc1 <= std_logic_vector(unsigned(perf_r.pmc1) + 1);

                -- Clear response when accepted
                if exec_resp_valid_r = '1' and exec_resp_ready = '1' then
                    exec_resp_valid_r <= '0';
                end if;

                case state is
                    ---------------------------------------------------------
                        -- BE_IDLE: Wait for instruction from FIFO
                    ---------------------------------------------------------
                    when BE_IDLE =>
                        halted_r <= '0';
                        int_r.intr_ack <= '0';  -- Clear ack pulse

                        -- Signal completion when returning from instruction execution
                        if exec_active_r = '1' then
                            exec_resp_valid_r <= '1';
                            exec_active_r <= '0';
                        end if;

                        -- NMI edge detection
                        if nmi = '1' and int_r.nmi_prev = '0' then
                            int_r.nmi_pending <= '1';
                        end if;
                        int_r.nmi_prev <= nmi;

                        -- Priority order for checks (Intel Vol 3A, Table 6-2):
                        -- 1. TF trap from previous instruction (debug exception)
                        -- 2. NMI
                        -- 3. Maskable interrupts (if IF=1)
                        -- 4. Other pending exceptions
                        -- 5. Fetch next instruction

                        -- TF (single-step) trap: fires after instruction completes with TF=1
                        -- Check BEFORE NMI/INTR since trap is from previous instruction
                        if int_r.tf_pending = '1' and eflags_out(FLAG_TF) = '1' then
                            int_r.tf_pending <= '0';
                            state <= BE_TF_TRAP;
                        elsif int_r.nmi_pending = '1' and int_r.nmi_blocked = '0' and pipe_empty = '1' then
                            -- NMI: only take if not blocked (per Intel SDM vol 3)
                            -- NMI is blocked from entry until IRET to prevent reentrancy
                            -- pipe_empty ensures precise interrupts (all prior uops committed)
                            int_r.tf_pending <= '0';  -- Clear on any interrupt
                            int_r.nmi_pending <= '0';
                            int_r.nmi_blocked <= '1';  -- Block further NMIs until IRET
                            exc_idt_r.vector <= std_logic_vector(to_unsigned(EXC_NMI, 8));
                            exc_idt_r.has_error <= '0';
                            state <= BE_INT_SETUP;
                        elsif intr = '1' and eflags_out(FLAG_IF) = '1' and pipe_empty = '1' then
                            int_r.tf_pending <= '0';  -- Clear on any interrupt
                            exc_idt_r.vector <= intr_vector;
                            exc_idt_r.has_error <= '0';
                            int_r.intr_ack <= '1';
                            state <= BE_INT_SETUP;
                        elsif exc_pending = '1' then
                            -- Exception pending - handle it
                            int_r.tf_pending <= '0';  -- Clear on exception
                            state <= BE_EXC_ENTRY;
                        elsif exec_req_fire = '1' then
                            -- Instruction from sequencer via handshake
                            int_r.tf_pending <= '0';  -- Clear for next instruction
                            exec_instr_lat <= exec_req_payload;
                            exec_active_r <= '1';
                            state <= BE_DECODE_INSTR;
                        end if;

                    ---------------------------------------------------------
                        -- BE_DECODE_INSTR: Latch instruction, decode routing
                    -- Uses canonical instr_id for dispatch (ISA-agnostic)
                    ---------------------------------------------------------
                    when BE_DECODE_INSTR =>
                        curr_instr <= exec_instr_lat;
                        eff_addr <= exec_instr_lat.eff_addr;  -- Latch for microcode sequences
                        if exec_instr_lat.eff_addr_valid = '0' then
                            eff_addr <= (others => '0');
                        end if;

                        -- TF trap: mark that we're executing an instruction
                        -- Will be checked in BE_IDLE after instruction completes
                        -- Only set if no exception already pending in decoded instruction
                        if exec_instr_lat.exc_pending = '0' then
                            int_r.tf_pending <= '1';
                        end if;

                        -- Set locked operation flag for LOCK prefix or CMPXCHG8B
                        -- This enables AXI4 exclusive access for atomic RMW operations
                        if exec_instr_lat.prefix_lock = '1' then
                            locked_op_r <= '1';
                        elsif exec_instr_lat.instr_id = INSTR_CMPXCHG8B_ID then
                            -- CMPXCHG8B is always atomic (64-bit compare-and-swap)
                            locked_op_r <= '1';
                        else
                            locked_op_r <= '0';
                        end if;

                        -- synthesis translate_off
                        if G_DEBUG then
                            report "BE_DECODE: instr_id=" & to_hstring(exec_instr_lat.instr_id) &
                                   " eip=" & to_hstring(exec_instr_lat.eip);
                        end if;
                        -- synthesis translate_on

                        -- Check for exception in decoded instruction
                        if exec_instr_lat.exc_pending = '1' then
                            state <= BE_EXC_ENTRY;

                        -- Dispatch based on canonical instruction ID
                        elsif exec_instr_lat.instr_id = INSTR_HLT then
                            -- Update EIP past HLT instruction
                            eip_we_r <= '1';
                            eip_in_r <= std_logic_vector(unsigned(exec_instr_lat.eip) +
                                        unsigned(exec_instr_lat.instr_len));
                            -- Flush pipeline to prevent younger uops from executing past HLT
                            flush_r <= '1';
                            state <= BE_HALT;

                        elsif exec_instr_lat.instr_id = INSTR_FAR_JMP then
                            -- FAR JMP: need to load CS descriptor in protected mode
                            -- Instruction format: [prefix] + opcode (1) + offset (2/4) + selector (2)
                            -- imm32 contains the offset, selector follows immediately
                            -- Selector addr = EIP + prefix_bytes + 1 (opcode) + offset_size
                            -- prefix_bytes = 1 if 66 prefix present, else 0
                            -- offset_size = 2 if is_word_op, else 4
                            far_r.off <= exec_instr_lat.imm32;
                            seg_wr_r.addr <= SEG_CS;
                            -- Compute selector address based on operand size
                            if exec_instr_lat.op_typ = OP_TYP_WORD then
                                -- 16-bit offset (2 bytes)
                                if exec_instr_lat.prefix_op_sz = '1' then
                                    -- 66 prefix present: EIP + 1 (prefix) + 1 (opcode) + 2 (offset) = EIP + 4
                                    mem_txn.addr <= std_logic_vector(unsigned(exec_instr_lat.eip) + 4);
                                else
                                    -- No prefix: EIP + 1 (opcode) + 2 (offset) = EIP + 3
                                    mem_txn.addr <= std_logic_vector(unsigned(exec_instr_lat.eip) + 3);
                                end if;
                            else
                                -- 32-bit offset (4 bytes)
                                if exec_instr_lat.prefix_op_sz = '1' then
                                    -- 66 prefix present: EIP + 1 (prefix) + 1 (opcode) + 4 (offset) = EIP + 6
                                    mem_txn.addr <= std_logic_vector(unsigned(exec_instr_lat.eip) + 6);
                                else
                                    -- No prefix: EIP + 1 (opcode) + 4 (offset) = EIP + 5
                                    mem_txn.addr <= std_logic_vector(unsigned(exec_instr_lat.eip) + 5);
                                end if;
                            end if;
                            -- synthesis translate_off
                            if G_DEBUG then
                                report "FAR JMP setup: eip=" & to_hstring(exec_instr_lat.eip) &
                                       " op_typ=" & to_hstring(exec_instr_lat.op_typ) &
                                       " prefix_op_sz=" & std_logic'image(exec_instr_lat.prefix_op_sz) &
                                       " imm32=" & to_hstring(exec_instr_lat.imm32);
                            end if;
                            -- synthesis translate_on
                            mem_pending <= '1';
                            mem_txn.is_write <= '0';
                            state <= BE_FAR_JMP;

                        elsif exec_instr_lat.instr_id = INSTR_FAR_CALL then
                            -- FAR CALL: push CS:EIP, then load new CS:EIP
                            -- First push CS (current code segment selector) to stack
                            far_r.off <= exec_instr_lat.imm32;
                            seg_wr_r.addr <= SEG_CS;
                            -- synthesis translate_off
                            if G_DEBUG then
                                report "FAR CALL setup: eip=" & to_hstring(exec_instr_lat.eip) &
                                       " op_typ=" & to_hstring(exec_instr_lat.op_typ) &
                                       " prefix_op_sz=" & std_logic'image(exec_instr_lat.prefix_op_sz) &
                                       " imm32=" & to_hstring(exec_instr_lat.imm32);
                            end if;
                            -- synthesis translate_on
                            -- Go to FAR_CALL_PUSH_CS to push CS first (will read ESP next cycle)
                            state <= BE_FAR_CALL_PUSH_CS;

                        elsif exec_instr_lat.instr_id = INSTR_GROUP6 then
                            -- Group 6: SLDT/STR/LLDT/LTR/VERR/VERW (0F 00)
                            -- synthesis translate_off
                            if G_DEBUG then
                                report "INSTR_GROUP6: modrm_reg=" & to_hstring("00000" & exec_instr_lat.modrm_reg) &
                                       " eff_addr=" & to_hstring(exec_instr_lat.eff_addr) &
                                       " modrm_is_reg=" & std_logic'image(exec_instr_lat.modrm_is_reg);
                            end if;
                            -- synthesis translate_on
                            case exec_instr_lat.modrm_reg is
                                when "000" | "001" =>
                                    -- SLDT/STR: store LDTR/TR selector to r/m16
                                    grp6_r.is_str <= exec_instr_lat.modrm_reg(0);
                                    if exec_instr_lat.modrm_is_reg = '1' then
                                        -- Register form: read dest for 16-bit merge, then write
                                        state <= BE_SYS_SEG_STORE_SETUP;
                                    else
                                        -- Memory form: write selector to memory
                                        if exec_instr_lat.addr_has_base = '1' or exec_instr_lat.addr_has_index = '1' then
                                            agu_next_state <= BE_SYS_SEG_STORE_MEM;
                                            state <= BE_AGU_SETUP;
                                        else
                                            state <= BE_SYS_SEG_STORE_MEM;
                                        end if;
                                    end if;
                                when "010" =>
                                    -- LLDT: load LDTR from r/m16 (CPL=0 only, protected mode only)
                                    grp6_r.instr <= GRP6_LLDT;
                                    state <= BE_GRP6_CHECK;
                                when "011" =>
                                    -- LTR: load TR from r/m16 (CPL=0 only, protected mode only)
                                    grp6_r.instr <= GRP6_LTR;
                                    state <= BE_GRP6_CHECK;
                                when "100" =>
                                    -- VERR: verify segment readable
                                    grp6_r.instr <= GRP6_VERX;
                                    grp6_r.is_verw <= '0';
                                    state <= BE_GRP6_CHECK;
                                when "101" =>
                                    -- VERW: verify segment writable
                                    grp6_r.instr <= GRP6_VERX;
                                    grp6_r.is_verw <= '1';
                                    state <= BE_GRP6_CHECK;
                                when others =>
                                    -- Undefined (/6, /7) - raise #UD
                                    raise_ud;
                            end case;

                        elsif exec_instr_lat.instr_id = INSTR_GROUP7 then
                            -- Group 7: SGDT/SIDT/LGDT/LIDT/SMSW/LMSW/INVLPG
                            -- synthesis translate_off
                            if G_DEBUG then
                                report "INSTR_GROUP7: modrm_reg=" & to_hstring("00000" & exec_instr_lat.modrm_reg) &
                                       " eff_addr=" & to_hstring(exec_instr_lat.eff_addr);
                            end if;
                            -- synthesis translate_on
                            case exec_instr_lat.modrm_reg is
                                when "000" | "001" =>
                                    -- SGDT/SIDT: store GDT/IDT to memory
                                    is_sidt <= exec_instr_lat.modrm_reg(0);
                                    if exec_instr_lat.addr_has_base = '1' or exec_instr_lat.addr_has_index = '1' then
                                        agu_next_state <= BE_SxDT_WR1;
                                        state <= BE_AGU_SETUP;
                                    else
                                        state <= BE_SxDT_WR1;
                                    end if;
                                when "010" =>
                                    -- LGDT: load GDT from memory via microcode
                                    upc <= std_logic_vector(to_unsigned(16#320#, 11));  -- LGDT sequence
                                    state <= BE_UCODE_FETCH;
                                when "011" =>
                                    -- LIDT: load IDT from memory via microcode
                                    upc <= std_logic_vector(to_unsigned(16#328#, 11));  -- LIDT sequence
                                    state <= BE_UCODE_FETCH;
                                when "100" =>
                                    -- SMSW: Store Machine Status Word (CR0[15:0])
                                    -- synthesis translate_off
                                    if G_DEBUG then report "SMSW: modrm_is_reg=" & std_logic'image(exec_instr_lat.modrm_is_reg); end if;
                                    -- synthesis translate_on
                                    cr_r.rd_addr <= "000";  -- CR0
                                    state <= BE_SMSW;
                                when "110" =>
                                    -- LMSW: Load Machine Status Word (CR0[15:0])
                                    -- synthesis translate_off
                                    if G_DEBUG then report "LMSW: modrm_is_reg=" & std_logic'image(exec_instr_lat.modrm_is_reg); end if;
                                    -- synthesis translate_on
                                    state <= BE_LMSW;
                                when "111" =>
                                    -- INVLPG: Invalidate TLB Entry (memory operand only)
                                    -- The linear address to invalidate is the effective address
                                    -- Note: mod=11 (register operand) is #UD per Intel, but handled via microcode
                                    -- synthesis translate_off
                                    if G_DEBUG then report "INVLPG: eff_addr=" & to_hstring(exec_instr_lat.eff_addr); end if;
                                    -- synthesis translate_on
                                    if exec_instr_lat.modrm_is_reg = '0' then
                                        -- Memory operand: compute linear address via AGU if needed
                                        if exec_instr_lat.addr_has_base = '1' or exec_instr_lat.addr_has_index = '1' then
                                            agu_next_state <= BE_INVLPG;
                                            state <= BE_AGU_SETUP;
                                        else
                                            state <= BE_INVLPG;
                                        end if;
                                    else
                                        -- Register operand (mod=11) - fall through to microcode/NOP
                                        upc <= "010" & "00110" & exec_instr_lat.modrm_reg;
                                        state <= BE_UCODE_FETCH;
                                    end if;
                                when others =>
                                    -- Other Group 7: dispatch to 0x230 + modrm_reg
                                    upc <= "010" & "00110" & exec_instr_lat.modrm_reg;
                                    state <= BE_UCODE_FETCH;
                            end case;

                        elsif exec_instr_lat.instr_id = INSTR_LXS then
                            -- LxS: Load far pointer (LES/LDS/LFS/LGS/LSS)
                            -- Need AGU to compute memory address first
                            agu_next_state <= BE_LXS_RD;
                            state <= BE_AGU_SETUP;

                        elsif exec_instr_lat.instr_id = INSTR_CPUID then
                            -- CPUID: return CPU identification and feature bits
                            state <= BE_CPUID;

                        elsif exec_instr_lat.instr_id = INSTR_FWAIT then
                            -- FWAIT/WAIT: check for pending FPU exceptions
                            if fpu_resp.error = '1' then
                                -- Pending unmasked FPU exception: raise #MF
                                exc_err_r.mf <= '1';
                                state <= BE_EXC_ENTRY;
                            else
                                -- No pending exception: advance EIP
                                eip_we_r <= '1';
                                eip_in_r <= std_logic_vector(unsigned(exec_instr_lat.eip) +
                                            unsigned(exec_instr_lat.instr_len));
                                state <= BE_IDLE;
                            end if;

                        elsif exec_instr_lat.instr_id = INSTR_RDMSR then
                            -- RDMSR: read model-specific register (ECX=MSR addr, returns EDX:EAX)
                            state <= BE_RDMSR;

                        elsif exec_instr_lat.instr_id = INSTR_WRMSR then
                            -- WRMSR: write model-specific register (ECX=MSR addr, EDX:EAX=value)
                            state <= BE_WRMSR;

                        elsif exec_instr_lat.instr_id = INSTR_SYSENTER then
                            -- SYSENTER: fast system call entry
                            state <= BE_SYSENTER;

                        elsif exec_instr_lat.instr_id = INSTR_SYSEXIT then
                            -- SYSEXIT: fast system call exit
                            state <= BE_SYSEXIT;

                        elsif exec_instr_lat.instr_id = INSTR_CMPXCHG8B_ID then
                            -- CMPXCHG8B m64: Compare and Exchange 8 Bytes
                            -- Compare EDX:EAX with m64
                            -- If equal: ZF=1, store ECX:EBX to m64
                            -- If not equal: ZF=0, load m64 to EDX:EAX
                            -- Memory-only instruction (no register form)
                            -- Assert bus_lock_hold for atomic 64-bit operation across 4 transactions
                            bus_lock_hold_r <= '1';
                            if exec_instr_lat.addr_has_base = '1' or exec_instr_lat.addr_has_index = '1' then
                                agu_next_state <= BE_CMPXCHG8B_RD1;
                                state <= BE_AGU_SETUP;
                            else
                                state <= BE_CMPXCHG8B_RD1;
                            end if;

                        elsif exec_instr_lat.instr_id = INSTR_LAR_ID then
                            -- LAR r, r/m16: Load Access Rights
                            grp6_r.instr <= GRP6_LARLSL;
                            grp6_r.is_lsl <= '0';
                            state <= BE_GRP6_CHECK;

                        elsif exec_instr_lat.instr_id = INSTR_LSL_ID then
                            -- LSL r, r/m16: Load Segment Limit
                            grp6_r.instr <= GRP6_LARLSL;
                            grp6_r.is_lsl <= '1';
                            state <= BE_GRP6_CHECK;

                        elsif exec_instr_lat.instr_id = INSTR_ARPL_ID then
                            -- ARPL r/m16, r16: Adjust RPL Field of Segment Selector
                            if exec_instr_lat.modrm_is_reg = '1' then
                                -- Register form
                                state <= BE_ARPL;
                            else
                                -- Memory form: read selector from memory
                                if exec_instr_lat.addr_has_base = '1' or exec_instr_lat.addr_has_index = '1' then
                                    agu_next_state <= BE_ARPL_MEM_RD;
                                    state <= BE_AGU_SETUP;
                                else
                                    state <= BE_ARPL_MEM_RD;
                                end if;
                            end if;

                        elsif exec_instr_lat.instr_id = INSTR_BOUND then
                            -- BOUND: check if reg is within bounds [mem]:[mem+opsize]
                            -- Memory operand required (register-only form is invalid)
                            if exec_instr_lat.modrm_is_reg = '1' then
                                -- #UD for register operand - decoder should have caught this
                                -- For now, just halt
                                state <= BE_EXC_ENTRY;
                            else
                                -- Start reading lower bound from memory
                                state <= BE_BOUND_RD1;
                            end if;

                        elsif exec_instr_lat.instr_id = INSTR_RETF then
                            -- RETF: far return - pop EIP, CS from stack
                            -- rf_rd_addr_a = ESP (set in combinational logic)
                            -- synthesis translate_off
                            if G_DEBUG then report "RETF dispatch: ESP will be read"; end if;
                            -- synthesis translate_on
                            state <= BE_RETF_POP_EIP;

                        elsif exec_instr_lat.instr_id = INSTR_IRET then
                            -- IRET: return from interrupt
                            -- Pop EIP, CS, EFLAGS (and ESP, SS if CPL change)
                            state <= BE_IRET_POP_EIP;

                        elsif exec_instr_lat.instr_id = INSTR_INT then
                            -- INT3/INT imm8/INTO/INT1: software interrupt
                            -- ucode_addr[7:0] contains opcode: CC=INT3, CD=INT imm8, CE=INTO, F1=INT1
                            -- synthesis translate_off
                            if G_DEBUG then
                                report "INT dispatch: opcode=" & to_hstring(exec_instr_lat.ucode_addr(7 downto 0)) &
                                       " imm=" & to_hstring(exec_instr_lat.imm32(7 downto 0)) &
                                       " OF=" & std_logic'image(eflags_out(FLAG_OF));
                            end if;
                            -- synthesis translate_on
                            case exec_instr_lat.ucode_addr(7 downto 0) is
                                when x"CC" =>
                                    -- INT3: breakpoint, vector 3
                                    exc_idt_r.vector <= std_logic_vector(to_unsigned(EXC_BP, 8));
                                    exc_idt_r.has_error <= '0';
                                    state <= BE_INT_SETUP;
                                when x"CD" =>
                                    -- INT imm8: vector from immediate byte
                                    exc_idt_r.vector <= exec_instr_lat.imm32(7 downto 0);
                                    exc_idt_r.has_error <= '0';
                                    state <= BE_INT_SETUP;
                                when x"CE" =>
                                    -- INTO: overflow interrupt, vector 4 (only if OF=1)
                                    if eflags_out(FLAG_OF) = '1' then
                                        exc_idt_r.vector <= std_logic_vector(to_unsigned(EXC_OF, 8));
                                        exc_idt_r.has_error <= '0';
                                        state <= BE_INT_SETUP;
                                    else
                                        -- OF=0: no interrupt, just advance EIP
                                        eip_we_r <= '1';
                                        eip_in_r <= std_logic_vector(unsigned(exec_instr_lat.eip) +
                                                    unsigned(exec_instr_lat.instr_len));
                                        state <= BE_IDLE;
                                    end if;
                                when x"F1" =>
                                    -- INT1/ICEBP: debug trap, vector 1
                                    exc_idt_r.vector <= std_logic_vector(to_unsigned(EXC_DB, 8));
                                    exc_idt_r.has_error <= '0';
                                    state <= BE_INT_SETUP;
                                when others =>
                                    -- Unknown INT opcode, treat as NOP
                                    eip_we_r <= '1';
                                    eip_in_r <= std_logic_vector(unsigned(exec_instr_lat.eip) +
                                                unsigned(exec_instr_lat.instr_len));
                                    state <= BE_IDLE;
                            end case;

                        else
                            -- Route by dec_op_class for INSTR_UCODE instructions
                            case exec_instr_lat.dec_entry(DEC_OP_CLASS_HI downto DEC_OP_CLASS_LO) is
                                when OP_GROUP3 =>
                                    -- Group 3 /4-/7: MUL, IMUL, DIV, IDIV (via microcode)
                                    upc <= "010" & "00100" & exec_instr_lat.modrm_reg;
                                    if exec_instr_lat.addr_has_base = '1' or exec_instr_lat.addr_has_index = '1' then
                                        agu_next_state <= BE_UCODE_FETCH;
                                        state <= BE_AGU_SETUP;
                                    else
                                        state <= BE_UCODE_FETCH;
                                    end if;

                                when OP_GROUP5 =>
                                    -- Group 5 /2-/7: CALL, CALLF, JMP, JMPF, PUSH (via microcode)
                                    upc <= exec_instr_lat.ucode_addr;
                                    if exec_instr_lat.addr_has_base = '1' or exec_instr_lat.addr_has_index = '1' then
                                        agu_next_state <= BE_UCODE_FETCH;
                                        state <= BE_AGU_SETUP;
                                    else
                                        state <= BE_UCODE_FETCH;
                                    end if;

                                when OP_MOV_SEG =>
                                    -- Only 8E register form (MOV Sreg, r/m16) reaches executor;
                                    -- 8C register form now handled by uop pipeline (SEQ_STSEG_REG)
                                    state <= BE_MOV_TO_SEG;

                                when others =>
                                    -- All other INSTR_UCODE ops: use pre-computed microcode address
                                    -- synthesis translate_off
                                    if G_DEBUG then
                                        report "Executor op_class fallthrough: " &
                                            to_hstring("000" & exec_instr_lat.dec_entry(DEC_OP_CLASS_HI downto DEC_OP_CLASS_LO));
                                    end if;
                                    -- synthesis translate_on
                                    upc <= exec_instr_lat.ucode_addr;
                                    if exec_instr_lat.addr_has_base = '1' or exec_instr_lat.addr_has_index = '1' then
                                        agu_next_state <= BE_UCODE_FETCH;
                                        state <= BE_AGU_SETUP;
                                    else
                                        state <= BE_UCODE_FETCH;
                                    end if;
                            end case;
                        end if;

                    ---------------------------------------------------------
                    -- BE_LXS_RD: LDS/LES/LFS/LGS/LSS - Phase 1: Read offset from memory
                    -- Memory address is in agu_linear (set by AGU)
                    ---------------------------------------------------------
                    when BE_LXS_RD =>
                        -- Read offset (word or dword depending on operand size)
                        mem_txn.addr <= agu_linear;
                        mem_pending <= '1';
                        mem_txn.is_write <= '0';
                        state <= BE_LXS_RD_WAIT;

                    ---------------------------------------------------------
                    -- BE_LXS_RD_WAIT: Wait for offset read, then read segment
                    ---------------------------------------------------------
                    when BE_LXS_RD_WAIT =>
                        if mem_ack = '1' then
                            mem_pending <= '0';
                            -- Save offset in t0_r
                            t0_r <= mem_rdata_aligned;
                            -- Now read segment selector (always 16-bit, right after offset)
                            if curr_instr.op_typ = OP_TYP_WORD then
                                -- 16-bit mode: offset was 2 bytes, segment at +2
                                mem_txn.addr <= std_logic_vector(unsigned(agu_linear) + 2);
                            else
                                -- 32-bit mode: offset was 4 bytes, segment at +4
                                mem_txn.addr <= std_logic_vector(unsigned(agu_linear) + 4);
                            end if;
                            mem_pending <= '1';
                            mem_txn.is_write <= '0';
                            state <= BE_LXS_SEG_RD;
                        end if;

                    ---------------------------------------------------------
                    -- BE_LXS_SEG_RD: Issue segment read (same cycle transition)
                    ---------------------------------------------------------
                    when BE_LXS_SEG_RD =>
                        -- Wait for segment read
                        state <= BE_LXS_SEG_WAIT;

                    ---------------------------------------------------------
                    -- BE_LXS_SEG_WAIT: Wait for segment read, then complete
                    ---------------------------------------------------------
                    when BE_LXS_SEG_WAIT =>
                        if mem_ack = '1' then
                            mem_pending <= '0';
                            -- t0_r has offset, mem_rdata_aligned has segment

                            -- Write offset to destination register
                            rf_wr_en_r <= '1';
                            rf_wr_addr_r <= curr_instr.modrm_reg;
                            if curr_instr.op_typ = OP_TYP_WORD then
                                -- 16-bit: merge with upper bits
                                rf_wr_data_r <= rf_rd_data_a(31 downto 16) & t0_r(15 downto 0);
                            else
                                -- 32-bit: full dword
                                rf_wr_data_r <= t0_r;
                            end if;

                            -- Write segment to appropriate segment register
                            -- Determine which segment based on opcode:
                            -- C4 = LES, C5 = LDS, 0F B2 = LSS, 0F B4 = LFS, 0F B5 = LGS
                            seg_wr_r.en <= '1';
                            case curr_instr.ucode_addr(7 downto 0) is
                                when x"C4" =>  -- LES
                                    seg_wr_r.addr <= SEG_ES;
                                when x"C5" =>  -- LDS
                                    seg_wr_r.addr <= SEG_DS;
                                when x"B2" =>  -- LSS (0F B2)
                                    seg_wr_r.addr <= SEG_SS;
                                when x"B4" =>  -- LFS (0F B4)
                                    seg_wr_r.addr <= SEG_FS;
                                when x"B5" =>  -- LGS (0F B5)
                                    seg_wr_r.addr <= SEG_GS;
                                when others =>
                                    seg_wr_r.addr <= SEG_ES;  -- Default (shouldn't happen)
                            end case;
                            seg_wr_r.sel <= mem_rdata_aligned(15 downto 0);

                            -- Update EIP
                            advance_eip;
                            state <= BE_IDLE;
                        end if;

                    ---------------------------------------------------------
                    -- BE_CPUID: Return CPU identification and feature information
                    -- Input: EAX = leaf number (in rf_rd_data_a)
                    -- Output: EAX, EBX, ECX, EDX
                    ---------------------------------------------------------
                    when BE_CPUID =>
                        case rf_rd_data_a is
                            when x"00000000" =>
                                -- Leaf 0: Maximum supported leaf + vendor string
                                rf_wr_en_r <= '1';
                                rf_wr_addr_r <= REG_EAX;
                                rf_wr_data_r <= CPUID_MAX_LEAF;

                                rf_wr2_en_r <= '1';
                                rf_wr2_addr_r <= REG_EBX;
                                rf_wr2_data_r <= CPUID_VENDOR_EBX;

                                t0_r <= CPUID_VENDOR_ECX;
                                t1_r <= CPUID_VENDOR_EDX;

                            when x"00000001" =>
                                -- Leaf 1: Version info + feature flags
                                rf_wr_en_r <= '1';
                                rf_wr_addr_r <= REG_EAX;
                                rf_wr_data_r <= CPUID_VERSION;

                                -- Leaf 1 EBX: [31:24]=Initial APIC ID, [23:16]=Max APIC IDs,
                                --             [15:8]=CLFLUSH line size (in 8-byte units), [7:0]=Brand Index
                                rf_wr2_en_r <= '1';
                                rf_wr2_addr_r <= REG_EBX;
                                rf_wr2_data_r <= std_logic_vector(to_unsigned(G_CORE_ID, 8))
                                               & std_logic_vector(to_unsigned(G_NUM_CORES, 8))
                                               & x"08"
                                               & x"00";

                                t0_r <= CPUID_EXT_FEAT;
                                if G_NUM_CORES > 1 then
                                    t1_r <= CPUID_FEATURES or CPUID_FEAT_HTT;
                                else
                                    t1_r <= CPUID_FEATURES;
                                end if;

                            when x"80000000" =>
                                -- Extended Leaf 0x80000000: max extended leaf + vendor string
                                rf_wr_en_r <= '1';
                                rf_wr_addr_r <= REG_EAX;
                                rf_wr_data_r <= CPUID_EXT_MAX_LEAF;

                                rf_wr2_en_r <= '1';
                                rf_wr2_addr_r <= REG_EBX;
                                rf_wr2_data_r <= CPUID_VENDOR_EBX;

                                t0_r <= CPUID_VENDOR_ECX;
                                t1_r <= CPUID_VENDOR_EDX;

                            when x"80000001" =>
                                -- Extended Leaf 0x80000001: extended feature flags (NX)
                                rf_wr_en_r <= '1';
                                rf_wr_addr_r <= REG_EAX;
                                rf_wr_data_r <= (others => '0');

                                rf_wr2_en_r <= '1';
                                rf_wr2_addr_r <= REG_EBX;
                                rf_wr2_data_r <= (others => '0');

                                t0_r <= (others => '0');      -- ECX
                                t1_r <= CPUID_EXT_FEAT_EDX;   -- EDX

                            when others =>
                                -- Unsupported leaf: return leaf 1 data (QEMU behavior)
                                rf_wr_en_r <= '1';
                                rf_wr_addr_r <= REG_EAX;
                                rf_wr_data_r <= CPUID_MAX_LEAF;

                                rf_wr2_en_r <= '1';
                                rf_wr2_addr_r <= REG_EBX;
                                rf_wr2_data_r <= (others => '0');

                                t0_r <= CPUID_EXT_FEAT;
                                t1_r <= CPUID_FEATURES;
                        end case;

                        -- Update EIP
                        advance_eip;

                        state <= BE_CPUID_WRITE_CD;

                    when BE_CPUID_WRITE_CD =>
                        -- Write ECX and EDX from t0_r and t1_r
                        rf_wr_en_r <= '1';
                        rf_wr_addr_r <= REG_ECX;
                        rf_wr_data_r <= t0_r;

                        rf_wr2_en_r <= '1';
                        rf_wr2_addr_r <= REG_EDX;
                        rf_wr2_data_r <= t1_r;

                        state <= BE_IDLE;

                    ---------------------------------------------------------
                    -- BE_RDMSR: Read Model-Specific Register
                    -- Input: ECX = MSR address (in rf_rd_data_a)
                    -- Output: EDX:EAX = MSR value
                    ---------------------------------------------------------
                    when BE_RDMSR =>
                        rf_wr_en_r <= '1';
                        rf_wr_addr_r <= REG_EAX;
                        rf_wr2_en_r <= '1';
                        rf_wr2_addr_r <= REG_EDX;

                        -- Select MSR based on ECX value
                        case rf_rd_data_a is
                            when x"00000010" =>
                                -- IA32_TSC: 64-bit timestamp counter
                                rf_wr_data_r <= perf_r.tsc(31 downto 0);
                                rf_wr2_data_r <= perf_r.tsc(63 downto 32);

                            when x"0000001B" =>
                                -- IA32_APIC_BASE: LAPIC base address (read-only)
                                -- Bit 11 = APIC Global Enable, Bit 8 = BSP flag
                                -- Bits [31:12] = base address 0xFEE00000
                                if G_CORE_ID = 0 then
                                    rf_wr_data_r <= x"FEE00900";  -- Base + EN + BSP
                                else
                                    rf_wr_data_r <= x"FEE00800";  -- Base + EN
                                end if;
                                rf_wr2_data_r <= (others => '0');

                            when x"00000174" =>
                                -- IA32_SYSENTER_CS (32-bit)
                                rf_wr_data_r <= msr_sysenter_r.cs;
                                rf_wr2_data_r <= (others => '0');

                            when x"00000175" =>
                                -- IA32_SYSENTER_ESP (32-bit)
                                rf_wr_data_r <= msr_sysenter_r.esp;
                                rf_wr2_data_r <= (others => '0');

                            when x"00000176" =>
                                -- IA32_SYSENTER_EIP (32-bit)
                                rf_wr_data_r <= msr_sysenter_r.eip;
                                rf_wr2_data_r <= (others => '0');

                            when MSR_EFER =>
                                -- IA32_EFER (NXE in bit 11)
                                rf_wr_data_r <= msr_efer_r;
                                rf_wr2_data_r <= (others => '0');

                            when others =>
                                -- Unknown MSR: return 0
                                rf_wr_data_r <= (others => '0');
                                rf_wr2_data_r <= (others => '0');
                        end case;

                        -- Advance EIP
                        advance_eip;
                        state <= BE_IDLE;

                    ---------------------------------------------------------
                    -- BE_WRMSR: Write Model-Specific Register
                    -- Input: ECX = MSR address (in rf_rd_data_a)
                    --        EAX = low 32 bits (in rf_rd_data_b)
                    -- Note: EDX (high 32 bits) ignored for 32-bit MSRs
                    ---------------------------------------------------------
                    when BE_WRMSR =>
                        -- Select MSR based on ECX value and write
                        case rf_rd_data_a is
                            when x"00000174" =>
                                -- IA32_SYSENTER_CS (32-bit)
                                msr_sysenter_r.cs <= rf_rd_data_b;

                            when x"00000175" =>
                                -- IA32_SYSENTER_ESP (32-bit)
                                msr_sysenter_r.esp <= rf_rd_data_b;

                            when x"00000176" =>
                                -- IA32_SYSENTER_EIP (32-bit)
                                msr_sysenter_r.eip <= rf_rd_data_b;

                            when MSR_EFER =>
                                -- IA32_EFER (low 32 bits, EDX ignored)
                                msr_efer_r <= rf_rd_data_b;

                            when others =>
                                -- Unknown MSR: ignore write (per x86 behavior)
                                null;
                        end case;

                        -- Advance EIP
                        advance_eip;
                        state <= BE_IDLE;

                    ---------------------------------------------------------
                    -- BE_SYSENTER: Fast system call entry (to ring 0)
                    -- CS = SYSENTER_CS (flat code segment, CPL=0)
                    -- EIP = SYSENTER_EIP
                    -- SS = SYSENTER_CS + 8 (flat stack segment, CPL=0)
                    -- ESP = SYSENTER_ESP
                    -- IF and VM flags cleared
                    ---------------------------------------------------------
                    when BE_SYSENTER =>
                        -- Set EIP from MSR
                        eip_we_r <= '1';
                        eip_in_r <= msr_sysenter_r.eip;

                        -- Flush pipeline and redirect to new EIP
                        flush_r <= '1';
                        redirect_valid_r <= '1';
                        redirect_eip_r <= msr_sysenter_r.eip;

                        -- Set ESP from MSR via rf_wr
                        rf_wr_en_r <= '1';
                        rf_wr_addr_r <= REG_ESP;
                        rf_wr_data_r <= msr_sysenter_r.esp;

                        -- Write CS selector and descriptor (ring 0 flat code segment)
                        seg_wr_r.en <= '1';
                        seg_wr_r.addr <= SEG_CS;
                        seg_wr_r.sel <= msr_sysenter_r.cs(15 downto 0);
                        seg_wr_r.desc_en <= '1';
                        seg_wr_r.desc.selector <= msr_sysenter_r.cs(15 downto 0);
                        seg_wr_r.desc.base <= (others => '0');  -- Flat segment
                        seg_wr_r.desc.seg_limit <= (others => '1');  -- 4GB limit
                        seg_wr_r.desc.rights <= SYSENTER_CS_RIGHTS;
                        seg_wr_r.desc.flags <= SYSENTER_CS_FLAGS;

                        -- Clear IF and VM in EFLAGS
                        eflags_we_r <= '1';
                        eflags_in_r <= eflags_out and EFLAGS_CLEAR_IF_VM;

                        state <= BE_IDLE;

                    ---------------------------------------------------------
                    -- BE_SYSEXIT: Fast system call exit (to ring 3)
                    -- CS = SYSENTER_CS + 16 (flat code segment, CPL=3)
                    -- EIP = EDX
                    -- SS = SYSENTER_CS + 24 (flat stack segment, CPL=3)
                    -- ESP = ECX
                    -- Input: ECX via rf_rd_data_a, EDX via rf_rd_data_b
                    ---------------------------------------------------------
                    when BE_SYSEXIT =>
                        -- Set EIP from EDX (via rf_rd_data_b)
                        eip_we_r <= '1';
                        eip_in_r <= rf_rd_data_b;

                        -- Flush pipeline and redirect to new EIP
                        flush_r <= '1';
                        redirect_valid_r <= '1';
                        redirect_eip_r <= rf_rd_data_b;

                        -- Set ESP from ECX (via rf_rd_data_a)
                        rf_wr_en_r <= '1';
                        rf_wr_addr_r <= REG_ESP;
                        rf_wr_data_r <= rf_rd_data_a;

                        -- Write CS selector and descriptor (ring 3 flat code segment)
                        seg_wr_r.en <= '1';
                        seg_wr_r.addr <= SEG_CS;
                        seg_wr_r.sel <= std_logic_vector(unsigned(msr_sysenter_r.cs(15 downto 0)) + 16) or x"0003";
                        seg_wr_r.desc_en <= '1';
                        seg_wr_r.desc.selector <= std_logic_vector(unsigned(msr_sysenter_r.cs(15 downto 0)) + 16) or x"0003";
                        seg_wr_r.desc.base <= (others => '0');  -- Flat segment
                        seg_wr_r.desc.seg_limit <= (others => '1');  -- 4GB limit
                        seg_wr_r.desc.rights <= SYSEXIT_CS_RIGHTS;
                        seg_wr_r.desc.flags <= SYSENTER_CS_FLAGS;

                        state <= BE_IDLE;

                    ---------------------------------------------------------
                    ---------------------------------------------------------
                    -- BE_CMPXCHG8B_RD1: CMPXCHG8B - read low dword of m64
                    -- Operation: Compare EDX:EAX with m64
                    --            If equal: ZF=1, store ECX:EBX to m64
                    --            If not equal: ZF=0, load m64 to EDX:EAX
                    ---------------------------------------------------------
                    when BE_CMPXCHG8B_RD1 =>
                        -- Wait for write buffer to drain before reading
                        -- This ensures atomic operation sees all prior stores
                        t2_r <= agu_linear;  -- Always latch address
                        if wb_empty = '1' then
                            -- Issue read for low dword (at base address)
                            mem_txn.addr <= agu_linear;
                            mem_pending <= '1';
                            mem_txn.is_write <= '0';
                            state <= BE_CMPXCHG8B_RD1_WAIT;
                            -- synthesis translate_off
                            if G_DEBUG then
                                report "CMPXCHG8B_RD1: addr=" & to_hstring(agu_linear) &
                                       " locked_op_r=" & std_logic'image(locked_op_r);
                            end if;
                            -- synthesis translate_on
                        else
                            -- Request drain and wait
                            wb_drain_req <= '1';
                        end if;

                    ---------------------------------------------------------
                    -- BE_CMPXCHG8B_RD1_WAIT: Wait for low dword, store in t0
                    ---------------------------------------------------------
                    when BE_CMPXCHG8B_RD1_WAIT =>
                        -- synthesis translate_off
                        if G_DEBUG then
                            report "CMPXCHG8B_RD1_WAIT: mem_ack=" & std_logic'image(mem_ack) &
                                   " mem_pending=" & std_logic'image(mem_pending) &
                                   " mem_grant=" & std_logic'image(mem_grant);
                        end if;
                        -- synthesis translate_on
                        if mem_ack = '1' then
                            -- DON'T clear mem_pending - keep it '1' for back-to-back request
                            -- The AXI output already suppresses arvalid when mem_ack='1',
                            -- and the mem_txn_latch updates when is_write changes or ack='1'
                            -- Store low dword in t0_r (will compare with EAX)
                            t0_r <= mem_rdata_aligned;
                            -- Pre-set address for RD2 so it's available next clock
                            -- (avoids 1-clock latency in address pipeline)
                            mem_txn.addr <= std_logic_vector(unsigned(t2_r) + 4);
                            state <= BE_CMPXCHG8B_RD2;
                            -- synthesis translate_off
                            if G_DEBUG then report "CMPXCHG8B_RD1_WAIT: got low=" & to_hstring(mem_rdata_aligned); end if;
                            -- synthesis translate_on
                        end if;

                    ---------------------------------------------------------
                    -- BE_CMPXCHG8B_RD2: Read high dword of m64 (addr + 4)
                    ---------------------------------------------------------
                    when BE_CMPXCHG8B_RD2 =>
                        -- Issue read for high dword (address already set in RD1_WAIT)
                        -- mem_pending is already '1' from RD1, just update is_write
                        mem_txn.is_write <= '0';
                        state <= BE_CMPXCHG8B_RD2_WAIT;
                        -- synthesis translate_off
                        if G_DEBUG then
                            report "CMPXCHG8B_RD2: addr=" & to_hstring(std_logic_vector(unsigned(t2_r) + 4)) &
                                   " t2_r=" & to_hstring(t2_r);
                        end if;
                        -- synthesis translate_on

                    ---------------------------------------------------------
                    -- BE_CMPXCHG8B_RD2_WAIT: Wait for high dword, compare EDX:EAX
                    -- t0_r = low dword from memory
                    -- mem_rdata_aligned = high dword from memory
                    -- rf_rd_data_a = EAX, rf_rd_data_b = EDX (need to set up reg reads)
                    ---------------------------------------------------------
                    when BE_CMPXCHG8B_RD2_WAIT =>
                        if mem_ack = '1' then
                            -- Store high dword in t1_r
                            t1_r <= mem_rdata_aligned;

                            -- synthesis translate_off
                            if G_DEBUG then
                                report "CMPXCHG8B_RD2_WAIT: high=" & to_hstring(mem_rdata_aligned) &
                                       " t0_r=" & to_hstring(t0_r) &
                                       " EAX=" & to_hstring(rf_rd_data_a) &
                                       " EDX=" & to_hstring(rf_rd_data_b);
                            end if;
                            -- synthesis translate_on

                            -- Compare EDX:EAX with m64 (t1_r:t0_r)
                            -- rf_rd_data_a = EAX, rf_rd_data_b = EDX
                            if t0_r = rf_rd_data_a and mem_rdata_aligned = rf_rd_data_b then
                                -- Equal: ZF=1, store ECX:EBX to m64
                                cmpxchg8b_match_r <= '1';
                                set_zf('1');  -- Set ZF
                                -- Pre-set address for WR1 (avoids 1-clock latency)
                                -- Keep mem_pending='1' for back-to-back write
                                mem_txn.addr <= t2_r;  -- Base address for low dword write
                                state <= BE_CMPXCHG8B_WR1;
                                -- synthesis translate_off
                                if G_DEBUG then report "CMPXCHG8B: MATCH -> WR1"; end if;
                                -- synthesis translate_on
                            else
                                -- Not equal: ZF=0, load m64 to EDX:EAX
                                -- Clear mem_pending since no more memory operations
                                mem_pending <= '0';
                                set_zf('0');  -- Clear ZF
                                -- Write low dword to EAX
                                rf_wr_en_r <= '1';
                                rf_wr_addr_r <= REG_EAX;
                                rf_wr_data_r <= t0_r;
                                cmpxchg8b_match_r <= '0';
                                state <= BE_CMPXCHG8B_WR1;
                                -- synthesis translate_off
                                if G_DEBUG then report "CMPXCHG8B: NO MATCH -> WR1"; end if;
                                -- synthesis translate_on
                            end if;
                        end if;

                    ---------------------------------------------------------
                    -- BE_CMPXCHG8B_WR1: Write low dword or EDX
                    -- cmpxchg8b_match_r = '1' if match (write EBX to memory)
                    -- cmpxchg8b_match_r = '0' if no-match (write t1_r to EDX)
                    ---------------------------------------------------------
                    when BE_CMPXCHG8B_WR1 =>
                        -- synthesis translate_off
                        if G_DEBUG then
                            report "CMPXCHG8B_WR1: match=" & std_logic'image(cmpxchg8b_match_r) &
                                   " EBX=" & to_hstring(rf_rd_data_a);
                        end if;
                        -- synthesis translate_on
                        if cmpxchg8b_match_r = '1' then
                            -- Equal case: write EBX to memory
                            -- rf_rd_data_a = EBX here
                            -- Address already set in RD2_WAIT (t2_r = base address)
                            -- mem_pending is already '1' from RD2_WAIT, set is_write for write
                            mem_txn.is_write <= '1';
                            mem_txn.wdata <= rf_rd_data_a;  -- EBX (low dword of ECX:EBX)
                            mem_txn.wstrb <= "1111";
                            state <= BE_CMPXCHG8B_WR1_WAIT;
                            -- synthesis translate_off
                            if G_DEBUG then report "CMPXCHG8B_WR1: MATCH - writing low to mem"; end if;
                            -- synthesis translate_on
                        else
                            -- Not equal case: write high dword (t1_r) to EDX
                            -- mem_pending already cleared in RD2_WAIT no-match case
                            rf_wr_en_r <= '1';
                            rf_wr_addr_r <= REG_EDX;
                            rf_wr_data_r <= t1_r;
                            -- Done - release bus lock, update EIP
                            bus_lock_hold_r <= '0';
                            advance_eip;
                            state <= BE_IDLE;
                            -- synthesis translate_off
                            if G_DEBUG then report "CMPXCHG8B_WR1: NO MATCH - done"; end if;
                            -- synthesis translate_on
                        end if;

                    ---------------------------------------------------------
                    -- BE_CMPXCHG8B_WR1_WAIT: Wait for low dword write (equal case)
                    ---------------------------------------------------------
                    when BE_CMPXCHG8B_WR1_WAIT =>
                        if mem_ack = '1' then
                            -- Invalidate cache line at low dword address
                            dcache_inv_line <= '1';
                            cache_inv_addr  <= t2_r;
                            -- DON'T clear mem_pending - keep '1' for back-to-back WR2
                            -- Pre-set address AND data for WR2 (avoids 1-clock latency)
                            -- Data must be set here because use_fresh_addr mechanism uses
                            -- mem_txn directly on next clock, but registered assignments
                            -- from WR2 state won't be available yet.
                            mem_txn.addr <= std_logic_vector(unsigned(t2_r) + 4);
                            mem_txn.wdata <= rf_rd_data_b;  -- ECX (high dword)
                            mem_txn.wstrb <= "1111";
                            state <= BE_CMPXCHG8B_WR2;
                            -- synthesis translate_off
                            if G_DEBUG then report "CMPXCHG8B_WR1_WAIT: ack received, INV cache at " & to_hstring(t2_r) & " ECX=" & to_hstring(rf_rd_data_b) & " -> WR2"; end if;
                            -- synthesis translate_on
                        end if;

                    ---------------------------------------------------------
                    -- BE_CMPXCHG8B_WR2: Write high dword (ECX) to memory
                    ---------------------------------------------------------
                    when BE_CMPXCHG8B_WR2 =>
                        -- Write ECX (rf_rd_data_b) to addr + 4
                        -- Address already set in WR1_WAIT
                        -- mem_pending is already '1', just set write params
                        mem_txn.is_write <= '1';
                        mem_txn.wdata <= rf_rd_data_b;  -- ECX (high dword of ECX:EBX)
                        mem_txn.wstrb <= "1111";
                        state <= BE_CMPXCHG8B_WR2_WAIT;
                        -- synthesis translate_off
                        if G_DEBUG then
                            report "CMPXCHG8B_WR2: rf_rd_data_b=" & to_hstring(rf_rd_data_b) &
                                   " addr=" & to_hstring(mem_txn.addr);
                        end if;
                        -- synthesis translate_on

                    ---------------------------------------------------------
                    -- BE_CMPXCHG8B_WR2_WAIT: Wait for high dword write, done
                    ---------------------------------------------------------
                    when BE_CMPXCHG8B_WR2_WAIT =>
                        if mem_ack = '1' then
                            -- Invalidate cache line at high dword address
                            dcache_inv_line <= '1';
                            cache_inv_addr  <= std_logic_vector(unsigned(t2_r) + 4);
                            mem_pending <= '0';
                            -- Release bus lock, update EIP
                            bus_lock_hold_r <= '0';
                            advance_eip;
                            state <= BE_IDLE;
                            -- synthesis translate_off
                            if G_DEBUG then report "CMPXCHG8B_WR2_WAIT: ack received, INV cache at " & to_hstring(std_logic_vector(unsigned(t2_r) + 4)) & " -> IDLE"; end if;
                            -- synthesis translate_on
                        end if;

                    ---------------------------------------------------------
                    -- BE_INVLPG: Invalidate TLB Entry
                    -- Linear address is in agu_linear (after AGU) or eff_addr
                    -- Asserts invlpg_req for one cycle with the address
                    ---------------------------------------------------------
                    when BE_INVLPG =>
                        -- Assert INVLPG request with the linear address
                        invlpg_r.req <= '1';
                        invlpg_r.linear <= agu_linear;

                        -- Update EIP and return to IDLE
                        advance_eip;
                        state <= BE_IDLE;

                    ---------------------------------------------------------
                    -- BE_BOUND_RD1: Start reading lower bound from memory
                    -- curr_instr.eff_addr contains effective address of bounds
                    -- rf_rd_addr_a = modrm_reg (the register to check)
                    ---------------------------------------------------------
                    when BE_BOUND_RD1 =>
                        -- Latch register value to check
                        t1_r <= rf_rd_data_a;
                        -- Issue memory read for lower bound
                        mem_txn.addr <= curr_instr.eff_addr;
                        mem_pending <= '1';
                        mem_txn.is_write <= '0';
                        state <= BE_BOUND_RD1_WAIT;

                    ---------------------------------------------------------
                    -- BE_BOUND_RD1_WAIT: Wait for lower bound read
                    ---------------------------------------------------------
                    when BE_BOUND_RD1_WAIT =>
                        if mem_ack = '1' then
                            -- Latch lower bound
                            t0_r <= mem_rdata;
                            mem_pending <= '0';
                            state <= BE_BOUND_RD2;
                        end if;

                    ---------------------------------------------------------
                    -- BE_BOUND_RD2: Read upper bound from memory
                    -- Upper bound is at eff_addr + operand_size
                    ---------------------------------------------------------
                    when BE_BOUND_RD2 =>
                        -- Issue memory read for upper bound
                        if curr_instr.op_typ = OP_TYP_WORD then
                            mem_txn.addr <= std_logic_vector(unsigned(curr_instr.eff_addr) + 2);
                        else
                            mem_txn.addr <= std_logic_vector(unsigned(curr_instr.eff_addr) + 4);
                        end if;
                        mem_pending <= '1';
                        mem_txn.is_write <= '0';
                        state <= BE_BOUND_RD2_WAIT;

                    ---------------------------------------------------------
                    -- BE_BOUND_RD2_WAIT: Wait for upper bound read
                    ---------------------------------------------------------
                    when BE_BOUND_RD2_WAIT =>
                        if mem_ack = '1' then
                            t1_r <= mem_rdata_aligned;
                            mem_pending <= '0';
                            state <= BE_BOUND_CHECK;
                        end if;

                    ---------------------------------------------------------
                    -- BE_BOUND_CHECK: Compare register against bounds
                    -- Raise #BR if value < lower OR value > upper
                    -- Use signed comparison for BOUND
                    ---------------------------------------------------------
                    when BE_BOUND_CHECK =>
                        -- t0_r has lower bound, t1_r has upper bound
                        if curr_instr.op_typ = OP_TYP_WORD then
                            -- 16-bit signed comparison
                            if signed(rf_rd_data_a(15 downto 0)) < signed(t0_r(15 downto 0)) or
                               signed(rf_rd_data_a(15 downto 0)) > signed(t1_r(15 downto 0)) then
                                -- Out of bounds: raise #BR exception
                                exc_err_r.br <= '1';
                                state <= BE_EXC_ENTRY;
                            else
                                -- In bounds: continue execution
                                advance_eip;
                                state <= BE_IDLE;
                            end if;
                        else
                            -- 32-bit signed comparison
                            if signed(rf_rd_data_a) < signed(t0_r) or
                               signed(rf_rd_data_a) > signed(t1_r) then
                                -- Out of bounds: raise #BR exception
                                exc_err_r.br <= '1';
                                state <= BE_EXC_ENTRY;
                            else
                                -- In bounds: continue execution
                                advance_eip;
                                state <= BE_IDLE;
                            end if;
                        end if;

                    ---------------------------------------------------------
                    -- BE_AGU_SETUP: Wait for register file read
                    -- rf_rd_addr_a = addr_base_reg, rf_rd_addr_b = addr_index_reg
                    -- (set combinatorially from curr_instr which was just updated)
                    -- Wait one cycle for read to complete
                    ---------------------------------------------------------
                    when BE_AGU_SETUP =>
                        -- Wait for register file read to settle
                        state <= BE_AGU_LATCH;

                    ---------------------------------------------------------
                    -- BE_AGU_LATCH: Latch base/index register values
                    -- rf_rd_data_a/b now have correct values
                    ---------------------------------------------------------
                    when BE_AGU_LATCH =>
                        -- Latch register file read data for AGU
                        agu_rd_base <= rf_rd_data_a;
                        agu_rd_index <= rf_rd_data_b;
                        -- Proceed to the next state (agu_linear now valid)
                        state <= agu_next_state;

                    ---------------------------------------------------------
                    -- BE_UCODE_FETCH: Wait for microcode ROM latency
                    -- ROM has 1-cycle latency: address set in cycle N, data valid in cycle N+2
                    -- Cycle N: BE_DECODE_INSTR sets upc (registered)
                    -- Cycle N+1: BE_UCODE_FETCH - upc now valid, ROM sees address
                    -- Cycle N+2: BE_UCODE_LATCH - ROM output (ucode_data) now valid
                    ---------------------------------------------------------
                    when BE_UCODE_FETCH =>
                        -- Wait one cycle for ROM to produce valid output
                        state <= BE_UCODE_LATCH;

                    ---------------------------------------------------------
                    -- BE_UCODE_LATCH: Latch valid microcode from ROM
                    ---------------------------------------------------------
                    when BE_UCODE_LATCH =>
                        -- Now ROM output is valid, latch it
                        uinstr_r <= ucode_data;
                        state <= BE_UCODE_EXEC;

                    ---------------------------------------------------------
                    -- BE_UCODE_EXEC: Execute microcode instruction
                    ---------------------------------------------------------
                    when BE_UCODE_EXEC =>
                        -- synthesis translate_off
                        if G_DEBUG then
                            report "BE_UCODE_EXEC: eip=" & to_hstring(curr_instr.eip) &
                                   " agu_linear=" & to_hstring(agu_linear) &
                                   " ui_mem_rd=" & std_logic'image(ui_mem_rd) &
                                   " alu_a=" & to_hstring(alu_a) &
                                   " alu_b=" & to_hstring(alu_b) &
                                   " rf_rd_data_a=" & to_hstring(rf_rd_data_a);
                        end if;
                        -- synthesis translate_on
                        -- Check for memory operations
                        if ui_mem_rd = '1' then
                            -- Memory read - transition to BE_MEM_READ (collapsed wait state)
                            state <= BE_MEM_READ;

                        elsif ui_mem_wr = '1' then
                            -- Memory write - transition to BE_MEM_WRITE (collapsed wait state)
                            state <= BE_MEM_WRITE;

                        elsif ui_alu_op = "10101" or ui_alu_op = "10110" then
                            -- MUL/IMUL: start registered multiply, wait for result
                            mul_start_r <= '1';
                            mul_is_signed_r <= ui_alu_op(1);  -- ALU_IMUL="10110" bit1='1', ALU_MUL="10101" bit1='0'
                            state <= BE_MUL_WAIT;

                        elsif ui_alu_op = "10111" or ui_alu_op = "11000" then
                            -- DIV/IDIV: start registered divider, wait for result
                            div_start_r <= '1';
                            state <= BE_DIV_WAIT;

                        else
                            -- ALU operation, register move, or immediate load
                            if ui_dst_we = '1' then
                                -- Route writeback to temp registers or register file based on dst slot
                                if ui_dst = SLOT_T0 then
                                    t0_r <= writeback_merged;
                                elsif ui_dst = SLOT_T1 then
                                    t1_r <= writeback_merged;
                                else
                                    -- Write to register file
                                    rf_wr_en_r <= '1';
                                    rf_wr_addr_r <= resolved_dst;
                                    -- 8-bit MUL/DIV pack result into AX (AL=quot/prod_lo, AH=rem/prod_hi)
                                    -- Override write mask from byte to word to write both AL and AH
                                    if curr_instr.op_typ = OP_TYP_BYTE and
                                       (ui_alu_op = "10101" or ui_alu_op = "10110" or
                                        ui_alu_op = "10111" or ui_alu_op = "11000") then
                                        rf_wr_data_r <= apply_write_mask(rf_rd_data_a, writeback_data, "0011");
                                    else
                                        rf_wr_data_r <= writeback_merged;
                                    end if;
                                end if;
                            end if;

                            -- MUL/IMUL/DIV/IDIV: also write EDX with high result/remainder
                            -- ALU_MUL="10101", ALU_IMUL="10110", ALU_DIV="10111", ALU_IDIV="11000"
                            -- For byte ops: result goes to AX (low=AL, high=AH), no EDX write
                            -- For word/dword ops: write high part to EDX (for 16-bit, upper EDX is undefined)
                            -- Note: IMUL3 (3-operand form) uses ALU_IMUL but with use_imm='1'
                            -- and should NOT write to EDX - only the destination register.
                            -- Similarly, IMUL r,r/m (2-op form) doesn't write EDX.
                            -- Only Group3 forms (1-operand MUL/IMUL/DIV/IDIV) write to EDX.
                            if (ui_alu_op = "10101" or ui_alu_op = "10111" or ui_alu_op = "11000") or
                               (ui_alu_op = "10110" and ui_use_imm = '0') then  -- IMUL but not IMUL3
                                if curr_instr.op_typ /= OP_TYP_BYTE then
                                    rf_wr2_en_r <= '1';
                                    rf_wr2_addr_r <= REG_EDX;
                                    rf_wr2_data_r <= alu_result_hi;
                                    -- synthesis translate_off
                                    if G_DEBUG then
                                        report "MUL/DIV EDX write: eip=" & to_hstring(curr_instr.eip) &
                                               " alu_result=" & to_hstring(alu_result) &
                                               " alu_result_hi=" & to_hstring(alu_result_hi) &
                                               " writeback_merged=" & to_hstring(writeback_merged) &
                                               " resolved_dst=" & to_hstring("0" & resolved_dst) &
                                               " op_typ=" & to_hstring("00" & curr_instr.op_typ);
                                    end if;
                                    -- synthesis translate_on
                                end if;
                            end if;

                            -- Update flags if requested
                            if ui_upd_flags = '1' then
                                eflags_we_r <= '1';
                                eflags_in_r <= eflags_out;
                                eflags_in_r(0) <= alu_cf_out;  -- CF
                                eflags_in_r(2) <= alu_pf_out;  -- PF
                                eflags_in_r(4) <= alu_af_out;  -- AF
                                eflags_in_r(6) <= alu_zf_out;  -- ZF
                                eflags_in_r(7) <= alu_sf_out;  -- SF
                                eflags_in_r(11) <= alu_of_out; -- OF
                                -- synthesis translate_off
                                if G_DEBUG then
                                    report "UPD_FLAGS: eip=" & to_hstring(curr_instr.eip) &
                                           " alu_zf=" & std_logic'image(alu_zf_out) &
                                           " alu_result=" & to_hstring(alu_result) &
                                           " alu_a=" & to_hstring(alu_a) &
                                           " alu_b=" & to_hstring(alu_b);
                                end if;
                                -- synthesis translate_on
                            end if;

                            -- Handle microcode special operations
                            case ui_special is
                                when UCODE_SPECIAL_LATCH_T0 =>
                                    -- Copy mem_data_r to t0_r
                                    t0_r <= mem_data_r;
                                when UCODE_SPECIAL_LATCH_T1 =>
                                    -- Copy mem_data_r to t1_r
                                    t1_r <= mem_data_r;
                                when UCODE_SPECIAL_ADDR_INC4 =>
                                    -- Increment effective address by 4
                                    eff_addr <= std_logic_vector(unsigned(eff_addr) + 4);
                                    -- Capture GDT high dword address for Accessed bit writeback
                                    seg_wr_r.gdt_hi_addr <= std_logic_vector(unsigned(eff_addr) + 4);
                                when UCODE_SPECIAL_LGDT =>
                                    -- Write GDTR: limit = t0_r[15:0], base = mem_data_r[15:0] & t0_r[31:16]
                                    gdtr_wr_r.wr_en <= '1';
                                    gdtr_wr_r.limit <= t0_r(15 downto 0);
                                    gdtr_wr_r.base <= mem_data_r(15 downto 0) & t0_r(31 downto 16);
                                when UCODE_SPECIAL_LIDT =>
                                    -- Write IDTR: limit = t0_r[15:0], base = mem_data_r[15:0] & t0_r[31:16]
                                    idtr_wr_r.wr_en <= '1';
                                    idtr_wr_r.limit <= t0_r(15 downto 0);
                                    idtr_wr_r.base <= mem_data_r(15 downto 0) & t0_r(31 downto 16);
                                when UCODE_SPECIAL_GDT_ADDR =>
                                    -- Compute GDT descriptor address: gdtr_base + (selector[15:3] << 3)
                                    -- Selector is in t0_r[15:0]
                                    eff_addr <= std_logic_vector(unsigned(gdtr_rd.base) +
                                                (resize(unsigned(t0_r(15 downto 3)), 32) sll 3));
                                when UCODE_SPECIAL_DESC_COMMIT =>
                                    -- Commit parsed descriptor to CS (with EIP/flush)
                                    -- t0_r = low dword, t1_r = high dword
                                    -- Parse: base = temp1[31:24] & temp1[7:0] & temp0[31:16]
                                    --        limit = temp1[19:16] & temp0[15:0]
                                    --        rights = temp1[15:8], flags = temp1[23:20]
                                    --
                                    -- Present bit check first:
                                    -- - rights[7] (P) = t1_r[15]: must be 1
                                    if t1_r(15) = '0' then
                                        -- Segment not present: raise #NP
                                        exc_err_r.np <= '1';
                                        exc_err_r.np_code <= x"0000" & seg_wr_r.sel;
                                        -- synthesis translate_off
                                        if G_DEBUG then
                                            report "DESC_COMMIT #NP: segment not present" &
                                                   " sel=" & to_hstring(seg_wr_r.sel);
                                        end if;
                                        -- synthesis translate_on
                                    -- Conforming segment check (for code segments):
                                    -- - rights[4] (S) = t1_r[12]: 1 for code/data, 0 for system
                                    -- - rights[3] (E) = t1_r[11]: 1 for code segment
                                    -- - rights[2] (C) = t1_r[10]: 1 for conforming code
                                    -- - DPL = t1_r[14:13]
                                    -- - CPL = cs_selector[1:0]
                                    -- Non-conforming: DPL must equal CPL
                                    -- Conforming: DPL must be <= CPL

                                    -- Check if privilege violation
                                    elsif t1_r(12) = '1' and t1_r(11) = '1' then
                                        -- Code segment (S=1, E=1)
                                        if t1_r(10) = '1' then
                                            -- Conforming: DPL <= CPL allowed
                                            if unsigned(t1_r(14 downto 13)) > unsigned(cs_selector(1 downto 0)) then
                                                -- DPL > CPL: privilege violation
                                                exc_err_r.gp <= '1';
                                                exc_err_r.gp_code <= x"0000" & seg_wr_r.sel;
                                                -- synthesis translate_off
                                                if G_DEBUG then
                                                    report "DESC_COMMIT #GP: conforming DPL > CPL" &
                                                           " DPL=" & to_hstring("000000" & t1_r(14 downto 13)) &
                                                           " CPL=" & to_hstring("000000" & cs_selector(1 downto 0));
                                                end if;
                                                -- synthesis translate_on
                                            else
                                                -- Privilege OK: commit descriptor
                                                commit_desc_and_jump;
                                                -- synthesis translate_off
                                                if G_DEBUG then
                                                    report "DESC_COMMIT: conforming CS commit" &
                                                           " sel=" & to_hstring(seg_wr_r.sel);
                                                end if;
                                                -- synthesis translate_on
                                            end if;
                                        else
                                            -- Non-conforming: DPL must equal CPL
                                            if t1_r(14 downto 13) /= cs_selector(1 downto 0) then
                                                -- DPL != CPL: privilege violation
                                                exc_err_r.gp <= '1';
                                                exc_err_r.gp_code <= x"0000" & seg_wr_r.sel;
                                                -- synthesis translate_off
                                                if G_DEBUG then
                                                    report "DESC_COMMIT #GP: non-conforming DPL != CPL" &
                                                           " DPL=" & to_hstring("000000" & t1_r(14 downto 13)) &
                                                           " CPL=" & to_hstring("000000" & cs_selector(1 downto 0));
                                                end if;
                                                -- synthesis translate_on
                                            else
                                                -- Privilege OK: commit descriptor
                                                commit_desc_and_jump;
                                                -- synthesis translate_off
                                                if G_DEBUG then
                                                    report "DESC_COMMIT: non-conforming CS commit" &
                                                           " sel=" & to_hstring(seg_wr_r.sel) &
                                                           " far_off=" & to_hstring(far_r.off);
                                                end if;
                                                -- synthesis translate_on
                                            end if;
                                        end if;
                                    else
                                        -- Not a code segment or system descriptor
                                        -- Commit anyway, other checks handle invalid types
                                        commit_desc_and_jump;
                                        -- synthesis translate_off
                                        if G_DEBUG then
                                            report "DESC_COMMIT: non-code segment" &
                                                   " sel=" & to_hstring(seg_wr_r.sel);
                                        end if;
                                        -- synthesis translate_on
                                    end if;

                                when UCODE_SPECIAL_LOAD_SEL_T0 =>
                                    -- Load selector from GPR[modrm_rm] to t0
                                    -- rf_rd_data_a should already have GPR value
                                    t0_r <= rf_rd_data_a;
                                    -- Also save selector for segment file write
                                    seg_wr_r.sel <= rf_rd_data_a(15 downto 0);
                                    -- synthesis translate_off
                                    if G_DEBUG then report "LOAD_SEL_T0: selector=" & to_hstring(rf_rd_data_a(15 downto 0)); end if;
                                    -- synthesis translate_on

                                when UCODE_SPECIAL_DATA_SEG_COMMIT =>
                                    -- Commit parsed descriptor to data segment (no EIP/flush)
                                    -- t0_r = low dword (selector first, then overwritten with descriptor low)
                                    -- t1_r = high dword of descriptor
                                    -- seg_wr_r.addr should be set to target segment (from modrm_reg)
                                    --
                                    -- Present bit check first:
                                    -- - rights[7] (P) = t1_r[15]: must be 1
                                    -- - SS not present: #SS, other data segments not present: #NP
                                    seg_wr_r.accessed_writeback <= '0';  -- Default: no writeback needed
                                    if t1_r(15) = '0' then
                                        -- Segment not present
                                        if seg_wr_r.addr = SEG_SS then
                                            -- Stack segment not present: raise #SS
                                            exc_err_r.ss <= '1';
                                            exc_err_r.ss_code <= x"0000" & seg_wr_r.sel;
                                            -- synthesis translate_off
                                            if G_DEBUG then
                                                report "DATA_SEG_COMMIT #SS: SS not present" &
                                                       " sel=" & to_hstring(seg_wr_r.sel);
                                            end if;
                                            -- synthesis translate_on
                                        else
                                            -- Other data segment not present: raise #NP
                                            exc_err_r.np <= '1';
                                            exc_err_r.np_code <= x"0000" & seg_wr_r.sel;
                                            -- synthesis translate_off
                                            if G_DEBUG then
                                                report "DATA_SEG_COMMIT #NP: segment not present" &
                                                       " seg=" & to_hstring("00000" & seg_wr_r.addr) &
                                                       " sel=" & to_hstring(seg_wr_r.sel);
                                            end if;
                                            -- synthesis translate_on
                                        end if;
                                    else
                                        -- Segment present: commit descriptor with Accessed bit set
                                        seg_wr_r.desc_en <= '1';
                                        seg_wr_r.desc.base <= t1_r(31 downto 24) &
                                                              t1_r(7 downto 0) &
                                                              t0_r(31 downto 16);
                                        seg_wr_r.desc.seg_limit <= t1_r(19 downto 16) &
                                                                   t0_r(15 downto 0);
                                        -- Set Accessed bit (rights[0] = t1_r[8]) in cached descriptor
                                        seg_wr_r.desc.rights <= t1_r(15 downto 9) & '1';
                                        seg_wr_r.desc.flags <= t1_r(23 downto 20);
                                        seg_wr_r.desc.selector <= seg_wr_r.sel;
                                        -- If Accessed bit was not already set, need GDT writeback
                                        if t1_r(8) = '0' then
                                            seg_wr_r.accessed_writeback <= '1';
                                            -- synthesis translate_off
                                            if G_DEBUG then
                                                report "DATA_SEG_COMMIT: need Accessed bit writeback to " &
                                                       to_hstring(seg_wr_r.gdt_hi_addr);
                                            end if;
                                            -- synthesis translate_on
                                        end if;
                                        -- synthesis translate_off
                                        if G_DEBUG then
                                            report "DATA_SEG_COMMIT: seg=" & to_hstring("00000" & seg_wr_r.addr) &
                                                   " sel=" & to_hstring(seg_wr_r.sel) &
                                                   " base=" & to_hstring(t1_r(31 downto 24) & t1_r(7 downto 0) & t0_r(31 downto 16));
                                        end if;
                                        -- synthesis translate_on
                                    end if;

                                when others =>
                                    null;  -- Other specials not implemented yet
                            end case;

                            -- Check for end of instruction
                            if ui_end_instr = '1' then
                                -- Check if we need Accessed bit writeback first
                                if seg_wr_r.accessed_writeback = '1' then
                                    -- Need to write Accessed bit to GDT before ending
                                    state <= BE_SEG_SET_ACCESSED;
                                else
                                    -- Update EIP to next instruction (unless redirect already set)
                                    -- DESC_COMMIT and similar specials set flush_r when they redirect
                                    if flush_r = '0' then
                                        advance_eip;
                                    end if;
                                    state <= BE_IDLE;
                                end if;
                            else
                                -- Continue to next microcode instruction
                                upc <= ui_next_ua;
                                state <= BE_UCODE_FETCH;
                            end if;
                        end if;

                    ---------------------------------------------------------
                    -- BE_SEG_SET_ACCESSED: Write Accessed bit to GDT descriptor
                    ---------------------------------------------------------
                    when BE_SEG_SET_ACCESSED =>
                        -- Write back high dword with Accessed bit set (Type bit 0)
                        mem_txn.addr <= seg_wr_r.gdt_hi_addr;
                        -- Set bit 8 (Type bit 0) in high dword
                        mem_txn.wdata <= t1_r or x"00000100";
                        mem_txn.wstrb <= "1111";  -- 32-bit write
                        mem_pending <= '1';
                        mem_txn.is_write <= '1';
                        state <= BE_SEG_SET_ACCESSED_WAIT;

                    ---------------------------------------------------------
                    -- BE_SEG_SET_ACCESSED_WAIT: Wait for Accessed bit write
                    ---------------------------------------------------------
                    when BE_SEG_SET_ACCESSED_WAIT =>
                        if mem_ack = '1' then
                            mem_pending <= '0';
                            seg_wr_r.accessed_writeback <= '0';
                            -- Update EIP and complete instruction
                            advance_eip;
                            -- synthesis translate_off
                            if G_DEBUG then report "BE_SEG_SET_ACCESSED_WAIT: Accessed bit written to GDT"; end if;
                            -- synthesis translate_on
                            state <= BE_IDLE;
                        end if;

                    ---------------------------------------------------------
                    -- BE_MEM_READ: Memory read (collapsed wait state)
                    ---------------------------------------------------------
                    when BE_MEM_READ =>
                        if mem_waiting = '0' then
                            -- Phase 1: Setup memory read
                            mem_txn.addr <= agu_linear;
                            mem_pending <= '1';
                            mem_txn.is_write <= '0';
                            mem_waiting <= '1';
                        elsif mem_ack = '1' then
                            -- Phase 2: Completion
                            mem_waiting <= '0';
                            mem_pending <= '0';
                            mem_data_r <= mem_rdata_aligned;

                            -- Write result to destination register
                            -- For sub-dword ops, merge with old register value
                            -- Use mem_rdata_aligned (right-justified by mem_align unit)
                            if ui_dst_we = '1' then
                                rf_wr_en_r <= '1';
                                rf_wr_addr_r <= resolved_dst;
                                rf_wr_data_r <= apply_write_mask(rf_rd_data_a, mem_rdata_aligned, curr_instr.dst_write_mask);
                                -- synthesis translate_off
                                if G_DEBUG then
                                    report "BE_MEM_READ: eip=" & to_hstring(curr_instr.eip) &
                                           " mem_rdata_aligned=" & to_hstring(mem_rdata_aligned) &
                                           " resolved_dst=" & to_hstring("00000" & resolved_dst) &
                                           " dst_write_mask=" & to_hstring(curr_instr.dst_write_mask) &
                                           " result=" & to_hstring(apply_write_mask(rf_rd_data_a, mem_rdata_aligned, curr_instr.dst_write_mask));
                                end if;
                                -- synthesis translate_on
                            end if;

                            -- Check for end of instruction
                            if ui_end_instr = '1' then
                                advance_eip;
                                state <= BE_IDLE;
                            else
                                upc <= ui_next_ua;
                                state <= BE_UCODE_FETCH;
                            end if;
                        end if;

                    ---------------------------------------------------------
                    -- BE_MEM_WRITE: Memory write (collapsed wait state)
                    ---------------------------------------------------------
                    when BE_MEM_WRITE =>
                        if mem_waiting = '0' then
                            -- Phase 1: Setup memory write
                            mem_txn.addr <= agu_linear;
                            -- Data source: register or immediate based on result_sel
                            if ui_result_sel = RESULT_IMM then
                                mem_txn.wdata <= curr_instr.imm32;  -- MOV [mem], imm
                            else
                                mem_txn.wdata <= rf_rd_data_a;  -- MOV [mem], reg
                            end if;
                            -- Set write strobe based on operand size
                            case curr_instr.op_typ is
                                when OP_TYP_BYTE =>
                                    mem_txn.wstrb <= "0001";  -- Only write low byte
                                when OP_TYP_WORD =>
                                    mem_txn.wstrb <= "0011";  -- Only write low word
                                when others =>
                                    mem_txn.wstrb <= "1111";  -- Write full dword
                            end case;
                            mem_pending <= '1';
                            mem_txn.is_write <= '1';
                            mem_waiting <= '1';
                        elsif mem_ack = '1' then
                            -- Phase 2: Completion
                            mem_waiting <= '0';
                            mem_pending <= '0';

                            -- Check for end of instruction
                            if ui_end_instr = '1' then
                                advance_eip;
                                state <= BE_IDLE;
                            else
                                upc <= ui_next_ua;
                                state <= BE_UCODE_FETCH;
                            end if;
                        end if;

                    ---------------------------------------------------------
                    -- BE_EXC_ENTRY: Exception handling entry
                    -- Latch exception info and start IDT/IVT read
                    ---------------------------------------------------------
                    when BE_EXC_ENTRY =>
                        -- Clear exception pending and latch info
                        exc_idt_r.clear <= '1';
                        exc_idt_r.vector <= exc_info.vector;
                        exc_idt_r.has_error <= exc_info.has_error;
                        exc_idt_r.error_code <= exc_info.error_code;
                        exc_idt_r.saved_eip <= eip_out;

                        -- Write CR2 with faulting linear address for #PF
                        if unsigned(exc_info.vector) = EXC_PF then
                            cr_r.wr_en   <= '1';
                            cr_r.wr_addr <= CR_2;
                            cr_r.wr_data <= exc_info.fault_addr;
                        end if;

                        -- synthesis translate_off
                        if G_DEBUG then
                            report "BE_EXC_ENTRY: vector=" & integer'image(to_integer(unsigned(exc_info.vector))) &
                                   " has_error=" & std_logic'image(exc_info.has_error) &
                                   " eip=" & to_hstring(eip_out);
                        end if;
                        -- synthesis translate_on

                        start_idt_read(exc_info.vector);

                    ---------------------------------------------------------
                    -- BE_INT_SETUP: Software INT setup
                    -- Save state (return EIP = next instruction) and start IDT/IVT read
                    -- exc_idt_r.vector and exc_idt_r.has_error already set by dispatcher
                    ---------------------------------------------------------
                    when BE_INT_SETUP =>
                        exc_idt_r.error_code <= (others => '0');
                        exc_idt_r.saved_eip <= std_logic_vector(unsigned(curr_instr.eip) +
                                           unsigned(curr_instr.instr_len));

                        -- synthesis translate_off
                        if G_DEBUG then
                            report "BE_INT_SETUP: vector=" & integer'image(to_integer(unsigned(exc_idt_r.vector))) &
                                   " return_eip=" & to_hstring(std_logic_vector(unsigned(curr_instr.eip) +
                                                               unsigned(curr_instr.instr_len))) &
                                   " idtr_base=" & to_hstring(idtr_rd.base);
                        end if;
                        -- synthesis translate_on

                        start_idt_read(exc_idt_r.vector);

                    ---------------------------------------------------------
                    -- BE_EXC_IDT_WAIT: Wait for IDT/IVT read (low dword)
                    ---------------------------------------------------------
                    when BE_EXC_IDT_WAIT =>
                        if mem_ack = '1' then
                            mem_pending <= '0';
                            exc_idt_r.idt_lo <= mem_rdata;
                            -- synthesis translate_off
                            if G_DEBUG then report "BE_EXC_IDT_WAIT: got low dword=" & to_hstring(mem_rdata); end if;
                            -- synthesis translate_on

                            if cpu_mode = '0' then
                                -- Real mode: IVT entry is IP:CS (4 bytes)
                                -- Now push EFLAGS (actually FLAGS in 16-bit)
                                state <= BE_EXC_PUSH_EFLAGS;
                            else
                                -- Protected mode: need to read high dword of IDT entry
                                -- Set up address now, but issue request in next state to
                                -- allow mem_txn_latch to properly capture the new address
                                mem_txn.addr <= std_logic_vector(unsigned(idtr_rd.base) +
                                           (unsigned(exc_idt_r.vector) & "100"));  -- +4
                                state <= BE_EXC_IDT_READ2;
                            end if;
                        end if;

                    ---------------------------------------------------------
                    -- BE_EXC_IDT_READ2: Issue request for IDT high dword
                    -- Intermediate state to allow mem_txn_latch to capture
                    -- the new address before starting the AXI transaction
                    ---------------------------------------------------------
                    when BE_EXC_IDT_READ2 =>
                        -- Issue the memory request (address already set in BE_EXC_IDT_WAIT)
                        mem_pending <= '1';
                        -- synthesis translate_off
                        if G_DEBUG then
                            report "BE_EXC_IDT_READ2: issuing request for IDT high dword at addr=" &
                                   to_hstring(mem_txn.addr);
                        end if;
                        -- synthesis translate_on
                        state <= BE_EXC_IDT_WAIT2;

                    ---------------------------------------------------------
                    -- BE_EXC_IDT_WAIT2: Wait for IDT read (high dword)
                    -- Then check if privilege switch is needed
                    ---------------------------------------------------------
                    when BE_EXC_IDT_WAIT2 =>
                        if mem_ack = '1' then
                            mem_pending <= '0';
                            exc_idt_r.idt_hi <= mem_rdata;
                            -- synthesis translate_off
                            if G_DEBUG then report "BE_EXC_IDT_WAIT2: got high dword=" & to_hstring(mem_rdata); end if;
                            -- synthesis translate_on

                            -- Check if privilege switch is needed
                            -- CPL = CS selector bits [1:0]
                            -- If CPL > 0 (user space), need to switch to ring 0 stack
                            if cs_selector(1 downto 0) /= "00" then
                                -- CPL > 0: need privilege switch to ring 0
                                -- First validate TSS before reading from it
                                -- TSS must be present (P=1) and limit >= 103 (TSS_MIN_LIMIT)
                                if tr_rd.rights(SEG_RIGHTS_P) = '0' then
                                    -- TSS not present: raise #TS
                                    raise_ts(x"0000" & tr_rd.sel);
                                    -- synthesis translate_off
                                    if G_DEBUG then
                                        report "EXC: #TS - TSS not present, selector=" &
                                               to_hstring(tr_rd.sel);
                                    end if;
                                    -- synthesis translate_on
                                elsif unsigned(tr_rd.lim) < TSS_MIN_LIMIT then
                                    -- TSS limit too small: raise #TS
                                    raise_ts(x"0000" & tr_rd.sel);
                                    -- synthesis translate_off
                                    if G_DEBUG then
                                        report "EXC: #TS - TSS limit too small, limit=" &
                                               to_hstring(tr_rd.lim) & " < 103";
                                    end if;
                                    -- synthesis translate_on
                                else
                                    -- TSS valid: proceed with stack switch
                                    exc_cpl_r.cpl_change <= '1';
                                    exc_cpl_r.target_dpl <= "00";  -- Target ring 0
                                    -- Save old SS:ESP before switch
                                    exc_cpl_r.old_ss <= seg_rd_sel;  -- Current SS from segfile
                                    exc_cpl_r.old_esp <= rf_rd_data_a;  -- Current ESP
                                    -- Read ESP0 from TSS (tr_base + 4)
                                    mem_txn.addr <= std_logic_vector(unsigned(tr_rd.base) + TSS_ESP0);
                                    mem_pending <= '1';
                                    mem_txn.is_write <= '0';
                                    state <= BE_EXC_TSS_RD_ESP_WAIT;
                                end if;
                            else
                                -- CPL = 0: same privilege, no stack switch
                                exc_cpl_r.cpl_change <= '0';
                                state <= BE_EXC_PUSH_EFLAGS;
                            end if;
                        end if;

                    ---------------------------------------------------------
                    -- BE_EXC_TSS_RD_ESP_WAIT: Wait for TSS ESP read
                    ---------------------------------------------------------
                    when BE_EXC_TSS_RD_ESP_WAIT =>
                        if mem_ack = '1' then
                            mem_pending <= '0';
                            exc_cpl_r.new_esp <= mem_rdata;  -- ESP0 from TSS
                            -- Read SS0 from TSS (tr_base + 8)
                            mem_txn.addr <= std_logic_vector(unsigned(tr_rd.base) + TSS_SS0);
                            mem_pending <= '1';
                            mem_txn.is_write <= '0';
                            state <= BE_EXC_TSS_RD_SS_WAIT;
                        end if;

                    ---------------------------------------------------------
                    -- BE_EXC_TSS_RD_SS_WAIT: Wait for TSS SS read
                    -- Then switch to new stack and push old SS:ESP
                    ---------------------------------------------------------
                    when BE_EXC_TSS_RD_SS_WAIT =>
                        if mem_ack = '1' then
                            mem_pending <= '0';
                            exc_cpl_r.new_ss <= mem_rdata(15 downto 0);  -- SS0 from TSS (low 16 bits)
                            -- Switch to new SS:ESP
                            -- Write new ESP to register file
                            rf_wr2_en_r <= '1';
                            rf_wr2_addr_r <= REG_ESP;
                            rf_wr2_data_r <= exc_cpl_r.new_esp;
                            -- Write new SS to segment file
                            seg_wr_r.en <= '1';
                            seg_wr_r.addr <= SEG_SS;
                            seg_wr_r.sel <= mem_rdata(15 downto 0);
                            -- Now push old SS onto new stack
                            state <= BE_EXC_PUSH_OLD_SS;
                        end if;

                    ---------------------------------------------------------
                    -- BE_EXC_PUSH_OLD_SS: Push old SS to new stack
                    ---------------------------------------------------------
                    when BE_EXC_PUSH_OLD_SS =>
                        exc_push(rf_rd_data_a, x"0000" & exc_cpl_r.old_ss, BE_EXC_PUSH_OLD_SS_WAIT);

                    ---------------------------------------------------------
                    -- BE_EXC_PUSH_OLD_SS_WAIT: Wait for old SS push
                    ---------------------------------------------------------
                    when BE_EXC_PUSH_OLD_SS_WAIT =>
                        if mem_ack = '1' then
                            mem_pending <= '0';
                            state <= BE_EXC_PUSH_OLD_ESP;
                        end if;

                    ---------------------------------------------------------
                    -- BE_EXC_PUSH_OLD_ESP: Push old ESP to new stack
                    ---------------------------------------------------------
                    when BE_EXC_PUSH_OLD_ESP =>
                        exc_push(rf_rd_data_a, exc_cpl_r.old_esp, BE_EXC_PUSH_OLD_ESP_WAIT);

                    ---------------------------------------------------------
                    -- BE_EXC_PUSH_OLD_ESP_WAIT: Wait for old ESP push
                    ---------------------------------------------------------
                    when BE_EXC_PUSH_OLD_ESP_WAIT =>
                        if mem_ack = '1' then
                            mem_pending <= '0';
                            -- Continue with normal exception frame push
                            state <= BE_EXC_PUSH_EFLAGS;
                        end if;

                    ---------------------------------------------------------
                    -- BE_EXC_PUSH_EFLAGS: Push EFLAGS to stack
                    ---------------------------------------------------------
                    when BE_EXC_PUSH_EFLAGS =>
                        exc_push(rf_rd_data_a, exc_idt_r.saved_eflags, BE_EXC_PUSH_EFLAGS_WAIT);

                    ---------------------------------------------------------
                    -- BE_EXC_PUSH_EFLAGS_WAIT: Wait for EFLAGS push
                    ---------------------------------------------------------
                    when BE_EXC_PUSH_EFLAGS_WAIT =>
                        if mem_ack = '1' then
                            mem_pending <= '0';
                            state <= BE_EXC_PUSH_GAP_CS;
                        end if;

                    ---------------------------------------------------------
                    -- BE_EXC_PUSH_GAP_CS: One-cycle gap before CS push
                    ---------------------------------------------------------
                    when BE_EXC_PUSH_GAP_CS =>
                        state <= BE_EXC_PUSH_CS;

                    ---------------------------------------------------------
                    -- BE_EXC_PUSH_CS: Push CS to stack
                    ---------------------------------------------------------
                    when BE_EXC_PUSH_CS =>
                        exc_push(t0_r, x"0000" & exc_idt_r.saved_cs, BE_EXC_PUSH_CS_WAIT);

                    ---------------------------------------------------------
                    -- BE_EXC_PUSH_CS_WAIT: Wait for CS push
                    ---------------------------------------------------------
                    when BE_EXC_PUSH_CS_WAIT =>
                        if mem_ack = '1' then
                            mem_pending <= '0';
                            state <= BE_EXC_PUSH_GAP_EIP;
                        end if;

                    ---------------------------------------------------------
                    -- BE_EXC_PUSH_GAP_EIP: One-cycle gap before EIP push
                    ---------------------------------------------------------
                    when BE_EXC_PUSH_GAP_EIP =>
                        state <= BE_EXC_PUSH_EIP;

                    ---------------------------------------------------------
                    -- BE_EXC_PUSH_EIP: Push EIP to stack
                    ---------------------------------------------------------
                    when BE_EXC_PUSH_EIP =>
                        exc_push(t0_r, exc_idt_r.saved_eip, BE_EXC_PUSH_EIP_WAIT);

                    ---------------------------------------------------------
                    -- BE_EXC_PUSH_EIP_WAIT: Wait for EIP push
                    ---------------------------------------------------------
                    when BE_EXC_PUSH_EIP_WAIT =>
                        if mem_ack = '1' then
                            -- Check if error code needs to be pushed
                            if exc_idt_r.has_error = '1' and cpu_mode = '1' then
                                state <= BE_EXC_PUSH_ERROR;
                            else
                                mem_pending <= '0';
                                state <= BE_EXC_LOAD_CS_EIP;
                            end if;
                        end if;

                    ---------------------------------------------------------
                    -- BE_EXC_PUSH_ERROR: Push error code to stack
                    ---------------------------------------------------------
                    when BE_EXC_PUSH_ERROR =>
                        exc_push(t0_r, exc_idt_r.error_code, BE_EXC_PUSH_ERROR_WAIT);

                    ---------------------------------------------------------
                    -- BE_EXC_PUSH_ERROR_WAIT: Wait for error code push
                    ---------------------------------------------------------
                    when BE_EXC_PUSH_ERROR_WAIT =>
                        if mem_ack = '1' then
                            mem_pending <= '0';
                            state <= BE_EXC_LOAD_CS_EIP;
                        end if;

                    ---------------------------------------------------------
                    -- BE_EXC_LOAD_CS_EIP: Load new CS:EIP from IDT/IVT
                    ---------------------------------------------------------
                    when BE_EXC_LOAD_CS_EIP =>
                        if cpu_mode = '0' then
                            -- Real mode: IP:CS from IVT
                            -- IVT entry format: IP (low word), CS (high word)
                            eip_we_r <= '1';
                            eip_in_r <= x"0000" & exc_idt_r.idt_lo(15 downto 0);
                            seg_wr_r.en <= '1';
                            seg_wr_r.addr <= SEG_CS;
                            seg_wr_r.sel <= exc_idt_r.idt_lo(31 downto 16);
                        else
                            -- Protected mode: gate descriptor
                            -- Low dword: offset[15:0], selector[15:0]
                            -- High dword: offset[31:16], type, DPL, P
                            eip_we_r <= '1';
                            eip_in_r <= exc_idt_r.idt_hi(31 downto 16) & exc_idt_r.idt_lo(15 downto 0);
                            seg_wr_r.en <= '1';
                            seg_wr_r.addr <= SEG_CS;
                            seg_wr_r.sel <= exc_idt_r.idt_lo(31 downto 16);
                        end if;

                        -- Clear TF always, clear IF only for interrupt gates (not trap gates)
                        -- Gate type is in exc_idt_r.idt_hi[11:8]:
                        --   0x6/0xE = interrupt gate (clear IF)
                        --   0x7/0xF = trap gate (don't clear IF)
                        -- Bit 0 of gate type = 0 for int gate, 1 for trap gate
                        eflags_we_r <= '1';
                        if cpu_mode = '0' then
                            -- Real mode: always clear IF (like interrupt gate)
                            eflags_in_r <= eflags_out and EFLAGS_CLEAR_IF_TF;
                        elsif exc_idt_r.idt_hi(8) = '0' then
                            -- Protected mode, interrupt gate: clear IF and TF
                            eflags_in_r <= eflags_out and EFLAGS_CLEAR_IF_TF;
                        else
                            -- Protected mode, trap gate: clear TF only, preserve IF
                            eflags_in_r <= eflags_out and EFLAGS_CLEAR_TF;
                        end if;

                        -- Flush pipeline and redirect fetch to new EIP
                        flush_r <= '1';
                        redirect_valid_r <= '1';
                        if cpu_mode = '0' then
                            redirect_eip_r <= x"0000" & exc_idt_r.idt_lo(15 downto 0);
                        else
                            redirect_eip_r <= exc_idt_r.idt_hi(31 downto 16) & exc_idt_r.idt_lo(15 downto 0);
                            -- synthesis translate_off
                            if G_DEBUG then
                                report "BE_EXC_LOAD_CS_EIP: exc_idt_lo=" & to_hstring(exc_idt_r.idt_lo) &
                                       " exc_idt_hi=" & to_hstring(exc_idt_r.idt_hi) &
                                       " redirect_eip=" & to_hstring(exc_idt_r.idt_hi(31 downto 16) & exc_idt_r.idt_lo(15 downto 0));
                            end if;
                            -- synthesis translate_on
                        end if;

                        state <= BE_EXC_DONE;

                    ---------------------------------------------------------
                    -- BE_EXC_DONE: Exception handling complete
                    ---------------------------------------------------------
                    when BE_EXC_DONE =>
                        -- Return to idle
                        state <= BE_IDLE;

                    ---------------------------------------------------------
                    -- IRET: Return from interrupt/exception
                    -- Pop EIP, CS, EFLAGS (and ESP, SS if CPL change)
                    ---------------------------------------------------------

                    ---------------------------------------------------------
                    -- BE_IRET_POP_EIP: Start read of return EIP from stack
                    ---------------------------------------------------------
                    when BE_IRET_POP_EIP =>
                        -- Read EIP from stack (rf_rd_data_a = ESP)
                        -- In 16-bit address mode, mask to low 16 bits
                        if eff_addr_16 = '1' then
                            mem_txn.addr <= x"0000" & rf_rd_data_a(15 downto 0);
                        else
                            mem_txn.addr <= rf_rd_data_a;
                        end if;
                        mem_pending <= '1';
                        mem_txn.is_write <= '0';
                        -- synthesis translate_off
                        if G_DEBUG then report "BE_IRET_POP_EIP: reading from ESP=" & to_hstring(rf_rd_data_a); end if;
                        -- synthesis translate_on
                        state <= BE_IRET_POP_EIP_WAIT;

                    ---------------------------------------------------------
                    -- BE_IRET_POP_EIP_WAIT: Wait for EIP pop
                    ---------------------------------------------------------
                    when BE_IRET_POP_EIP_WAIT =>
                        if mem_ack = '1' then
                            mem_pending <= '0';
                            -- Store popped EIP
                            if curr_instr.op_typ = OP_TYP_WORD then
                                iret_r.new_eip <= x"0000" & mem_rdata_aligned(15 downto 0);
                            else
                                iret_r.new_eip <= mem_rdata_aligned;
                            end if;
                            -- Update ESP (increment by stack_size)
                            rf_wr2_en_r <= '1';
                            rf_wr2_addr_r <= REG_ESP;
                            if eff_addr_16 = '1' then
                                -- 16-bit: only update SP, preserve upper ESP
                                rf_wr2_data_r <= rf_rd_data_a(31 downto 16) &
                                                 std_logic_vector(unsigned(rf_rd_data_a(15 downto 0)) + stack_size);
                            else
                                rf_wr2_data_r <= std_logic_vector(unsigned(rf_rd_data_a) + stack_size);
                            end if;
                            -- synthesis translate_off
                            if G_DEBUG then report "BE_IRET_POP_EIP_WAIT: EIP=" & to_hstring(mem_rdata_aligned); end if;
                            -- synthesis translate_on
                            state <= BE_IRET_POP_CS;
                        end if;

                    ---------------------------------------------------------
                    -- BE_IRET_POP_CS: Start read of return CS from stack
                    ---------------------------------------------------------
                    when BE_IRET_POP_CS =>
                        -- Read CS from stack - use rf_wr2_data_r (forwarded ESP from previous state)
                        -- because regfile write hasn't taken effect yet
                        if eff_addr_16 = '1' then
                            mem_txn.addr <= x"0000" & rf_wr2_data_r(15 downto 0);
                        else
                            mem_txn.addr <= rf_wr2_data_r;
                        end if;
                        mem_pending <= '1';
                        mem_txn.is_write <= '0';
                        state <= BE_IRET_POP_CS_WAIT;

                    ---------------------------------------------------------
                    -- BE_IRET_POP_CS_WAIT: Wait for CS pop
                    ---------------------------------------------------------
                    when BE_IRET_POP_CS_WAIT =>
                        if mem_ack = '1' then
                            mem_pending <= '0';
                            -- Store popped CS (only low 16 bits)
                            iret_r.new_cs <= mem_rdata_aligned(15 downto 0);
                            -- Update ESP
                            rf_wr2_en_r <= '1';
                            rf_wr2_addr_r <= REG_ESP;
                            if eff_addr_16 = '1' then
                                rf_wr2_data_r <= rf_rd_data_a(31 downto 16) &
                                                 std_logic_vector(unsigned(rf_rd_data_a(15 downto 0)) + stack_size);
                            else
                                rf_wr2_data_r <= std_logic_vector(unsigned(rf_rd_data_a) + stack_size);
                            end if;
                            -- synthesis translate_off
                            if G_DEBUG then report "BE_IRET_POP_CS_WAIT: CS=" & to_hstring(mem_rdata_aligned(15 downto 0)); end if;
                            -- synthesis translate_on
                            state <= BE_IRET_POP_EFLAGS;
                        end if;

                    ---------------------------------------------------------
                    -- BE_IRET_POP_EFLAGS: Start read of EFLAGS from stack
                    ---------------------------------------------------------
                    when BE_IRET_POP_EFLAGS =>
                        -- Read EFLAGS from stack - use rf_wr2_data_r (forwarded ESP from previous state)
                        if eff_addr_16 = '1' then
                            mem_txn.addr <= x"0000" & rf_wr2_data_r(15 downto 0);
                        else
                            mem_txn.addr <= rf_wr2_data_r;
                        end if;
                        mem_pending <= '1';
                        mem_txn.is_write <= '0';
                        state <= BE_IRET_POP_EFLAGS_WAIT;

                    ---------------------------------------------------------
                    -- BE_IRET_POP_EFLAGS_WAIT: Wait for EFLAGS pop
                    ---------------------------------------------------------
                    when BE_IRET_POP_EFLAGS_WAIT =>
                        if mem_ack = '1' then
                            mem_pending <= '0';
                            -- Store popped EFLAGS
                            if curr_instr.op_typ = OP_TYP_WORD then
                                -- 16-bit: preserve upper bits of EFLAGS
                                iret_r.new_eflags <= eflags_out(31 downto 16) & mem_rdata_aligned(15 downto 0);
                            else
                                iret_r.new_eflags <= mem_rdata_aligned;
                            end if;
                            -- Update ESP
                            rf_wr2_en_r <= '1';
                            rf_wr2_addr_r <= REG_ESP;
                            if eff_addr_16 = '1' then
                                rf_wr2_data_r <= rf_rd_data_a(31 downto 16) &
                                                 std_logic_vector(unsigned(rf_rd_data_a(15 downto 0)) + stack_size);
                            else
                                rf_wr2_data_r <= std_logic_vector(unsigned(rf_rd_data_a) + stack_size);
                            end if;
                            -- synthesis translate_off
                            if G_DEBUG then report "BE_IRET_POP_EFLAGS_WAIT: EFLAGS=" & to_hstring(mem_rdata_aligned); end if;
                            -- synthesis translate_on

                            -- Check if CPL change is needed
                            -- CPL change if new CS RPL != current CPL
                            -- Current CPL is in CS[1:0], new RPL is in iret_r.new_cs[1:0]
                            if cpu_mode = '1' and
                               iret_r.new_cs(1 downto 0) /= cs_selector(1 downto 0) then
                                -- CPL change: need to pop ESP and SS
                                iret_r.cpl_change <= '1';
                                state <= BE_IRET_POP_ESP;
                            else
                                -- No CPL change: apply values now
                                iret_r.cpl_change <= '0';
                                state <= BE_IRET_DONE;
                            end if;
                        end if;

                    ---------------------------------------------------------
                    -- BE_IRET_POP_ESP: Start read of new ESP from stack (CPL change)
                    ---------------------------------------------------------
                    when BE_IRET_POP_ESP =>
                        -- Read ESP from stack - use rf_wr2_data_r (forwarded ESP from previous state)
                        if eff_addr_16 = '1' then
                            mem_txn.addr <= x"0000" & rf_wr2_data_r(15 downto 0);
                        else
                            mem_txn.addr <= rf_wr2_data_r;
                        end if;
                        mem_pending <= '1';
                        mem_txn.is_write <= '0';
                        state <= BE_IRET_POP_ESP_WAIT;

                    ---------------------------------------------------------
                    -- BE_IRET_POP_ESP_WAIT: Wait for ESP pop
                    ---------------------------------------------------------
                    when BE_IRET_POP_ESP_WAIT =>
                        if mem_ack = '1' then
                            mem_pending <= '0';
                            -- Store popped ESP (this is the new ring's ESP)
                            if curr_instr.op_typ = OP_TYP_WORD then
                                iret_r.new_esp <= x"0000" & mem_rdata_aligned(15 downto 0);
                            else
                                iret_r.new_esp <= mem_rdata_aligned;
                            end if;
                            -- Update current ESP to read SS (preserve upper 16 bits in 16-bit mode)
                            rf_wr2_en_r <= '1';
                            rf_wr2_addr_r <= REG_ESP;
                            if eff_addr_16 = '1' then
                                rf_wr2_data_r <= rf_rd_data_a(31 downto 16) &
                                                 std_logic_vector(unsigned(rf_rd_data_a(15 downto 0)) + stack_size);
                            else
                                rf_wr2_data_r <= std_logic_vector(unsigned(rf_rd_data_a) + stack_size);
                            end if;
                            -- synthesis translate_off
                            if G_DEBUG then report "BE_IRET_POP_ESP_WAIT: new_ESP=" & to_hstring(mem_rdata_aligned); end if;
                            -- synthesis translate_on
                            state <= BE_IRET_POP_SS;
                        end if;

                    ---------------------------------------------------------
                    -- BE_IRET_POP_SS: Start read of new SS from stack (CPL change)
                    ---------------------------------------------------------
                    when BE_IRET_POP_SS =>
                        -- Read SS from stack - use rf_wr2_data_r (forwarded ESP from previous state)
                        if eff_addr_16 = '1' then
                            mem_txn.addr <= x"0000" & rf_wr2_data_r(15 downto 0);
                        else
                            mem_txn.addr <= rf_wr2_data_r;
                        end if;
                        mem_pending <= '1';
                        mem_txn.is_write <= '0';
                        state <= BE_IRET_POP_SS_WAIT;

                    ---------------------------------------------------------
                    -- BE_IRET_POP_SS_WAIT: Wait for SS pop
                    ---------------------------------------------------------
                    when BE_IRET_POP_SS_WAIT =>
                        if mem_ack = '1' then
                            mem_pending <= '0';
                            -- Store popped SS
                            iret_r.new_ss <= mem_rdata_aligned(15 downto 0);
                            -- synthesis translate_off
                            if G_DEBUG then report "BE_IRET_POP_SS_WAIT: new_SS=" & to_hstring(mem_rdata_aligned(15 downto 0)); end if;
                            -- synthesis translate_on
                            state <= BE_IRET_LOAD_SS;
                        end if;

                    ---------------------------------------------------------
                    -- BE_IRET_LOAD_SS: Write SS to segment file (CPL change)
                    ---------------------------------------------------------
                    when BE_IRET_LOAD_SS =>
                        -- Write SS to segment file
                        seg_wr_r.en <= '1';
                        seg_wr_r.addr <= SEG_SS;
                        seg_wr_r.sel <= iret_r.new_ss;
                        -- Write new ESP to register file
                        rf_wr_en_r <= '1';
                        rf_wr_addr_r <= REG_ESP;
                        rf_wr_data_r <= iret_r.new_esp;
                        state <= BE_IRET_DONE;

                    ---------------------------------------------------------
                    -- BE_IRET_DONE: Apply CS, EIP, EFLAGS and complete
                    ---------------------------------------------------------
                    when BE_IRET_DONE =>
                        -- Apply CS selector
                        seg_wr_r.en <= '1';
                        seg_wr_r.addr <= SEG_CS;
                        seg_wr_r.sel <= iret_r.new_cs;

                        -- Apply EFLAGS
                        eflags_we_r <= '1';
                        eflags_in_r <= iret_r.new_eflags;

                        -- Apply EIP
                        eip_we_r <= '1';
                        eip_in_r <= iret_r.new_eip;

                        -- Redirect decoder
                        flush_r <= '1';
                        redirect_valid_r <= '1';
                        redirect_eip_r <= iret_r.new_eip;

                        -- Signal IRET completion to exception_ctrl
                        iret_r.done <= '1';

                        -- Unblock NMI (per Intel SDM vol 3, NMI blocking ends on IRET)
                        int_r.nmi_blocked <= '0';

                        -- synthesis translate_off
                        if G_DEBUG then
                            report "BE_IRET_DONE: CS=" & to_hstring(iret_r.new_cs) &
                                   " EIP=" & to_hstring(iret_r.new_eip) &
                                   " EFLAGS=" & to_hstring(iret_r.new_eflags) &
                                   " cpl_change=" & std_logic'image(iret_r.cpl_change);
                        end if;
                        -- synthesis translate_on

                        state <= BE_IDLE;

                    ---------------------------------------------------------
                    -- BE_SMSW: Store Machine Status Word (CR0[15:0])
                    -- Write CR0[15:0] to r/m16 (r16 for register form)
                    ---------------------------------------------------------
                    when BE_SMSW =>
                        -- Write CR0[15:0] to destination register
                        -- Note: In 32-bit mode, the full 32 bits of CR0 are stored
                        -- for register form, but only 16 bits for memory form
                        rf_wr_en_r <= '1';
                        rf_wr_addr_r <= curr_instr.modrm_rm;
                        if curr_instr.op_typ = OP_TYP_WORD then
                            -- 16-bit: preserve upper 16 bits of destination
                            rf_wr_data_r <= rf_rd_data_b(31 downto 16) & cr_rd_data(15 downto 0);
                        else
                            -- 32-bit: write full CR0 (Intel extension)
                            rf_wr_data_r <= cr_rd_data;
                        end if;
                        -- synthesis translate_off
                        if G_DEBUG then
                            report "SMSW: CR0=" & to_hstring(cr_rd_data) &
                                   " dest_reg=" & to_hstring("00000" & curr_instr.modrm_rm);
                        end if;
                        -- synthesis translate_on
                        -- Update EIP
                        advance_eip;
                        state <= BE_IDLE;

                    ---------------------------------------------------------
                    -- BE_LMSW: Load Machine Status Word (CR0[15:0])
                    -- Write r/m16 to CR0[15:0], PE can only be set not cleared
                    ---------------------------------------------------------
                    when BE_LMSW =>
                        -- Write to CR0[15:0] only, preserve CR0[31:16]
                        -- Special rule: PE (bit 0) can be set but not cleared
                        cr_r.wr_en <= '1';
                        cr_r.wr_addr <= "000";  -- CR0
                        -- Preserve CR0[31:16], update CR0[15:0] from source
                        -- But PE can only be set, not cleared: new_PE = old_PE OR new_PE
                        cr_r.wr_data <= cr_rd_data(31 downto 16) &
                                        ((cr_rd_data(15 downto 1) and not rf_rd_data_a(15 downto 1)) or
                                         rf_rd_data_a(15 downto 1)) &
                                        (cr_rd_data(0) or rf_rd_data_a(0));
                        -- synthesis translate_off
                        if G_DEBUG then
                            report "LMSW: src=" & to_hstring(rf_rd_data_a(15 downto 0)) &
                                   " CR0_old=" & to_hstring(cr_rd_data);
                        end if;
                        -- synthesis translate_on
                        -- Update EIP
                        advance_eip;
                        state <= BE_IDLE;

                    ---------------------------------------------------------
                    -- BE_MOV_TO_SEG: MOV Sreg, r/m16 - write GPR to segment
                    -- Register form: read r/m16 (GPR), write to Sreg
                    ---------------------------------------------------------
                    when BE_MOV_TO_SEG =>
                        -- MOV Sreg, r/m16: load segment register
                        -- modrm_reg contains segment index: 0=ES,1=CS,2=SS,3=DS,4=FS,5=GS
                        seg_wr_r.addr <= curr_instr.modrm_reg;
                        if cpu_mode = '0' then
                            -- Real mode: simple selector write (auto-computes base)
                            seg_wr_r.en <= '1';
                            seg_wr_r.sel <= rf_rd_data_a(15 downto 0);
                            -- synthesis translate_off
                            if G_DEBUG then
                                report "MOV Sreg (real): seg=" & to_hstring("00000" & curr_instr.modrm_reg) &
                                       " sel=" & to_hstring(rf_rd_data_a(15 downto 0));
                            end if;
                            -- synthesis translate_on
                            -- Update EIP
                            advance_eip;
                            state <= BE_IDLE;
                        else
                            -- Protected mode: dispatch to microcode to load GDT descriptor
                            -- Pre-latch the selector value from GPR since rf_rd_data_a
                            -- won't be available in microcode (OPC_SPECIAL sets resolved_op* to 0)
                            t0_r <= rf_rd_data_a;
                            seg_wr_r.sel <= rf_rd_data_a(15 downto 0);
                            -- Microcode at 0x341 will: compute GDT addr,
                            -- read descriptor, and commit to segment file
                            -- (Skip 0x340 LOAD_SEL_T0 since we already latched it)
                            upc <= std_logic_vector(to_unsigned(16#341#, 11));
                            -- synthesis translate_off
                            if G_DEBUG then
                                report "MOV Sreg (pmode): dispatch to microcode 0x341, seg=" &
                                       to_hstring("00000" & curr_instr.modrm_reg) &
                                       " selector=" & to_hstring(rf_rd_data_a(15 downto 0));
                            end if;
                            -- synthesis translate_on
                            state <= BE_UCODE_FETCH;
                        end if;

                    ---------------------------------------------------------
                    -- BE_FAR_JMP: FAR JMP/CALL - wait for selector read
                    ---------------------------------------------------------
                    when BE_FAR_JMP =>
                        if mem_ack = '1' then
                            mem_pending <= '0';
                            seg_wr_r.sel <= mem_rdata_aligned(15 downto 0);
                            -- synthesis translate_off
                            if G_DEBUG then
                                report "BE_FAR_JMP: selector=" & to_hstring(mem_rdata_aligned(15 downto 0)) &
                                       " offset=" & to_hstring(far_r.off) &
                                       " cpu_mode=" & std_logic'image(cpu_mode);
                            end if;
                            -- synthesis translate_on

                            if cpu_mode = '0' then
                                -- Real mode: just write selector and jump
                                -- Segment base computed from selector by segfile
                                seg_wr_r.en <= '1';
                                seg_wr_r.addr <= SEG_CS;
                                seg_wr_r.sel <= mem_rdata_aligned(15 downto 0);
                                -- Update EIP to the far offset
                                eip_we_r <= '1';
                                eip_in_r <= far_r.off;
                                -- Flush and redirect decoder
                                flush_r <= '1';
                                redirect_valid_r <= '1';
                                redirect_eip_r <= far_r.off;
                                state <= BE_IDLE;
                            else
                                -- Protected mode: dispatch to microcode for GDT fetch
                                -- Latch selector for microcode use:
                                --   t0_r = selector (for GDT_ADDR special)
                                --   seg_wr_r.sel = selector (for DESC_COMMIT)
                                --   seg_wr_r.addr = SEG_CS (target segment)
                                t0_r <= x"0000" & mem_rdata_aligned(15 downto 0);
                                seg_wr_r.sel <= mem_rdata_aligned(15 downto 0);
                                seg_wr_r.addr <= SEG_CS;
                                -- synthesis translate_off
                                if G_DEBUG then
                                    report "BE_FAR_JMP PM: dispatching to microcode, selector=" &
                                           to_hstring(mem_rdata(15 downto 0));
                                end if;
                                -- synthesis translate_on
                                -- Dispatch to far JMP microcode at 0x330
                                upc <= std_logic_vector(to_unsigned(16#330#, 11));
                                state <= BE_UCODE_FETCH;
                            end if;
                        end if;

                    ---------------------------------------------------------
                    -- BE_FAR_CALL_PUSH_CS: Push CS to stack (first part of FAR CALL)
                    -- In 32-bit mode: push 32-bit zero-extended CS at [ESP-4]
                    ---------------------------------------------------------
                    when BE_FAR_CALL_PUSH_CS =>
                        -- Push CS (zero-extended to 32 bits) to stack
                        -- rf_rd_addr_a = ESP, rf_rd_data_a = ESP value
                        if eff_addr_16 = '1' then
                            mem_txn.addr <= x"0000" & std_logic_vector(unsigned(rf_rd_data_a(15 downto 0)) - stack_size);
                        else
                            mem_txn.addr <= std_logic_vector(unsigned(rf_rd_data_a) - stack_size);
                        end if;
                        if curr_instr.op_typ = OP_TYP_WORD then
                            -- 16-bit: push 16-bit CS (low-aligned, mac steers)
                            mem_txn.wdata <= x"0000" & cs_selector;
                            mem_txn.wstrb <= "0011";
                        else
                            -- 32-bit: push 32-bit zero-extended CS
                            mem_txn.wdata <= x"0000" & cs_selector;
                            mem_txn.wstrb <= "1111";
                        end if;
                        mem_pending <= '1';
                        mem_txn.is_write <= '1';
                        -- synthesis translate_off
                        if G_DEBUG then
                            report "BE_FAR_CALL_PUSH_CS: pushing CS=" & to_hstring(cs_selector) &
                                   " to [ESP-" & integer'image(to_integer(stack_size)) & "]=" &
                                   to_hstring(std_logic_vector(unsigned(rf_rd_data_a) - stack_size));
                        end if;
                        -- synthesis translate_on
                        state <= BE_FAR_CALL_PUSH_CS_WAIT;

                    ---------------------------------------------------------
                    -- BE_FAR_CALL_PUSH_CS_WAIT: Wait for CS push, then push EIP
                    ---------------------------------------------------------
                    when BE_FAR_CALL_PUSH_CS_WAIT =>
                        if mem_ack = '1' then
                            mem_pending <= '0';
                            -- Update intermediate ESP (CS pushed)
                            -- Store in t0_r for tracking
                            if eff_addr_16 = '1' then
                                t0_r <= rf_rd_data_a(31 downto 16) &
                                        std_logic_vector(unsigned(rf_rd_data_a(15 downto 0)) - stack_size);
                            else
                                t0_r <= std_logic_vector(unsigned(rf_rd_data_a) - stack_size);
                            end if;
                            state <= BE_FAR_CALL_PUSH_EIP;
                        end if;

                    ---------------------------------------------------------
                    -- BE_FAR_CALL_PUSH_EIP: Push return EIP to stack
                    -- Return address = EIP + instruction_length
                    ---------------------------------------------------------
                    when BE_FAR_CALL_PUSH_EIP =>
                        -- t0_r holds ESP after CS push
                        -- Push return EIP at [t0_r - stack_size]
                        -- FAR CALL instruction format: opcode (1) + offset (2/4) + selector (2)
                        -- Return address = EIP + instr_len + 2 (for the selector bytes)
                        -- Note: instr_len only includes opcode + offset, not selector
                        if eff_addr_16 = '1' then
                            mem_txn.addr <= x"0000" & std_logic_vector(unsigned(t0_r(15 downto 0)) - stack_size);
                        else
                            mem_txn.addr <= std_logic_vector(unsigned(t0_r) - stack_size);
                        end if;
                        if curr_instr.op_typ = OP_TYP_WORD then
                            -- 16-bit: push 16-bit return IP (low-aligned, mac steers)
                            -- FAR CALL in 16-bit mode: 1 (opcode) + 2 (offset) + 2 (selector) = 5
                            call_ret_addr_v := std_logic_vector(unsigned(curr_instr.eip) +
                                               unsigned(curr_instr.instr_len) + 2);
                            mem_txn.wdata <= x"0000" & call_ret_addr_v(15 downto 0);
                            mem_txn.wstrb <= "0011";
                        else
                            -- 32-bit: push 32-bit return EIP
                            -- FAR CALL in 32-bit mode: 1 (opcode) + 4 (offset) + 2 (selector) = 7
                            mem_txn.wdata <= std_logic_vector(unsigned(curr_instr.eip) +
                                         unsigned(curr_instr.instr_len) + 2);
                            mem_txn.wstrb <= "1111";
                        end if;
                        mem_pending <= '1';
                        mem_txn.is_write <= '1';
                        -- synthesis translate_off
                        if G_DEBUG then
                            report "BE_FAR_CALL_PUSH_EIP: pushing ret_addr=" &
                                   to_hstring(std_logic_vector(unsigned(curr_instr.eip) +
                                              unsigned(curr_instr.instr_len) + 2)) &
                                   " to [" & to_hstring(std_logic_vector(unsigned(t0_r) - stack_size)) & "]";
                        end if;
                        -- synthesis translate_on
                        state <= BE_FAR_CALL_PUSH_EIP_WAIT;

                    ---------------------------------------------------------
                    -- BE_FAR_CALL_PUSH_EIP_WAIT: Wait for EIP push, then read selector
                    ---------------------------------------------------------
                    when BE_FAR_CALL_PUSH_EIP_WAIT =>
                        if mem_ack = '1' then
                            mem_pending <= '0';
                            -- Update ESP: original ESP - 2*stack_size (pushed CS and EIP)
                            rf_wr_en_r <= '1';
                            rf_wr_addr_r <= REG_ESP;
                            if eff_addr_16 = '1' then
                                rf_wr_data_r <= t0_r(31 downto 16) &
                                                std_logic_vector(unsigned(t0_r(15 downto 0)) - stack_size);
                            else
                                rf_wr_data_r <= std_logic_vector(unsigned(t0_r) - stack_size);
                            end if;
                            -- Now read the selector from instruction stream
                            -- Selector is after opcode + offset (same calc as FAR JMP)
                            if curr_instr.op_typ = OP_TYP_WORD then
                                if curr_instr.prefix_op_sz = '1' then
                                    mem_txn.addr <= std_logic_vector(unsigned(curr_instr.eip) + 4);
                                else
                                    mem_txn.addr <= std_logic_vector(unsigned(curr_instr.eip) + 3);
                                end if;
                            else
                                if curr_instr.prefix_op_sz = '1' then
                                    mem_txn.addr <= std_logic_vector(unsigned(curr_instr.eip) + 6);
                                else
                                    mem_txn.addr <= std_logic_vector(unsigned(curr_instr.eip) + 5);
                                end if;
                            end if;
                            mem_pending <= '1';
                            mem_txn.is_write <= '0';
                            state <= BE_FAR_CALL_RD_SEL;
                        end if;

                    ---------------------------------------------------------
                    -- BE_FAR_CALL_RD_SEL: Read selector, same logic as BE_FAR_JMP
                    ---------------------------------------------------------
                    when BE_FAR_CALL_RD_SEL =>
                        -- Wait here for memory ready
                        state <= BE_FAR_CALL_RD_SEL_WAIT;

                    ---------------------------------------------------------
                    -- BE_FAR_CALL_RD_SEL_WAIT: Wait for selector read, load CS:EIP
                    ---------------------------------------------------------
                    when BE_FAR_CALL_RD_SEL_WAIT =>
                        if mem_ack = '1' then
                            mem_pending <= '0';
                            seg_wr_r.sel <= mem_rdata_aligned(15 downto 0);
                            -- synthesis translate_off
                            if G_DEBUG then
                                report "BE_FAR_CALL_RD_SEL_WAIT: selector=" & to_hstring(mem_rdata_aligned(15 downto 0)) &
                                       " offset=" & to_hstring(far_r.off) &
                                       " cpu_mode=" & std_logic'image(cpu_mode);
                            end if;
                            -- synthesis translate_on

                            if cpu_mode = '0' then
                                -- Real mode: just write selector and jump
                                seg_wr_r.en <= '1';
                                seg_wr_r.addr <= SEG_CS;
                                seg_wr_r.sel <= mem_rdata_aligned(15 downto 0);
                                -- Update EIP to the far offset
                                eip_we_r <= '1';
                                eip_in_r <= far_r.off;
                                -- Flush and redirect decoder
                                flush_r <= '1';
                                redirect_valid_r <= '1';
                                redirect_eip_r <= far_r.off;
                                state <= BE_IDLE;
                            else
                                -- Protected mode: dispatch to microcode for GDT fetch
                                t0_r <= x"0000" & mem_rdata_aligned(15 downto 0);
                                seg_wr_r.sel <= mem_rdata_aligned(15 downto 0);
                                seg_wr_r.addr <= SEG_CS;
                                -- synthesis translate_off
                                if G_DEBUG then
                                    report "BE_FAR_CALL PM: dispatching to microcode, selector=" &
                                           to_hstring(mem_rdata_aligned(15 downto 0));
                                end if;
                                -- synthesis translate_on
                                -- Use same microcode as FAR JMP (0x330) since CS:EIP loading is same
                                upc <= std_logic_vector(to_unsigned(16#330#, 11));
                                state <= BE_UCODE_FETCH;
                            end if;
                        end if;

                    ---------------------------------------------------------
                    -- BE_RETF_POP_EIP: RETF - pop return EIP from stack
                    ---------------------------------------------------------
                    when BE_RETF_POP_EIP =>
                        -- Read return EIP from [ESP]
                        -- rf_rd_addr_a = ESP, rf_rd_data_a = ESP value
                        if eff_addr_16 = '1' then
                            mem_txn.addr <= x"0000" & rf_rd_data_a(15 downto 0);
                        else
                            mem_txn.addr <= rf_rd_data_a;
                        end if;
                        mem_pending <= '1';
                        mem_txn.is_write <= '0';
                        -- synthesis translate_off
                        if G_DEBUG then report "BE_RETF_POP_EIP: reading EIP from ESP=" & to_hstring(rf_rd_data_a); end if;
                        -- synthesis translate_on
                        state <= BE_RETF_POP_EIP_WAIT;

                    ---------------------------------------------------------
                    -- BE_RETF_POP_EIP_WAIT: Wait for EIP pop
                    ---------------------------------------------------------
                    when BE_RETF_POP_EIP_WAIT =>
                        if mem_ack = '1' then
                            mem_pending <= '0';
                            -- Latch return EIP in far_r.off (reuse this register)
                            if curr_instr.op_typ = OP_TYP_WORD then
                                far_r.off <= x"0000" & mem_rdata_aligned(15 downto 0);
                            else
                                far_r.off <= mem_rdata_aligned;
                            end if;
                            -- Update intermediate ESP
                            if eff_addr_16 = '1' then
                                t0_r <= rf_rd_data_a(31 downto 16) &
                                        std_logic_vector(unsigned(rf_rd_data_a(15 downto 0)) + stack_size);
                            else
                                t0_r <= std_logic_vector(unsigned(rf_rd_data_a) + stack_size);
                            end if;
                            -- synthesis translate_off
                            if G_DEBUG then report "BE_RETF_POP_EIP_WAIT: got EIP=" & to_hstring(mem_rdata_aligned); end if;
                            -- synthesis translate_on
                            state <= BE_RETF_POP_CS;
                        end if;

                    ---------------------------------------------------------
                    -- BE_RETF_POP_CS: Pop return CS from stack
                    ---------------------------------------------------------
                    when BE_RETF_POP_CS =>
                        -- Read CS from [t0_r] (ESP after EIP pop)
                        if eff_addr_16 = '1' then
                            mem_txn.addr <= x"0000" & t0_r(15 downto 0);
                        else
                            mem_txn.addr <= t0_r;
                        end if;
                        mem_pending <= '1';
                        mem_txn.is_write <= '0';
                        -- synthesis translate_off
                        if G_DEBUG then report "BE_RETF_POP_CS: reading CS from " & to_hstring(t0_r); end if;
                        -- synthesis translate_on
                        state <= BE_RETF_POP_CS_WAIT;

                    ---------------------------------------------------------
                    -- BE_RETF_POP_CS_WAIT: Wait for CS pop, load CS:EIP
                    ---------------------------------------------------------
                    when BE_RETF_POP_CS_WAIT =>
                        if mem_ack = '1' then
                            mem_pending <= '0';
                            -- synthesis translate_off
                            if G_DEBUG then
                                report "BE_RETF_POP_CS_WAIT: got CS=" & to_hstring(mem_rdata_aligned(15 downto 0)) &
                                       " EIP=" & to_hstring(far_r.off) &
                                       " imm32=" & to_hstring(curr_instr.imm32) &
                                       " cpu_mode=" & std_logic'image(cpu_mode);
                            end if;
                            -- synthesis translate_on

                            -- Update ESP: pop EIP + CS + optional imm16
                            -- RETF: ESP += 2*stack_size
                            -- RETF imm16: ESP += 2*stack_size + imm16
                            rf_wr_en_r <= '1';
                            rf_wr_addr_r <= REG_ESP;
                            if eff_addr_16 = '1' then
                                rf_wr_data_r <= t0_r(31 downto 16) &
                                                std_logic_vector(unsigned(t0_r(15 downto 0)) + stack_size +
                                                unsigned(curr_instr.imm32(15 downto 0)));
                            else
                                rf_wr_data_r <= std_logic_vector(unsigned(t0_r) + stack_size +
                                                unsigned(curr_instr.imm32(15 downto 0)));
                            end if;

                            if cpu_mode = '0' then
                                -- Real mode: just write CS selector and jump
                                seg_wr_r.en <= '1';
                                seg_wr_r.addr <= SEG_CS;
                                seg_wr_r.sel <= mem_rdata_aligned(15 downto 0);
                                -- Update EIP
                                eip_we_r <= '1';
                                eip_in_r <= far_r.off;
                                -- Flush and redirect decoder
                                flush_r <= '1';
                                redirect_valid_r <= '1';
                                redirect_eip_r <= far_r.off;
                                state <= BE_IDLE;
                            else
                                -- Protected mode: dispatch to microcode for GDT fetch
                                t0_r <= x"0000" & mem_rdata_aligned(15 downto 0);
                                seg_wr_r.sel <= mem_rdata_aligned(15 downto 0);
                                seg_wr_r.addr <= SEG_CS;
                                -- synthesis translate_off
                                if G_DEBUG then
                                    report "BE_RETF PM: dispatching to microcode, selector=" &
                                           to_hstring(mem_rdata_aligned(15 downto 0));
                                end if;
                                -- synthesis translate_on
                                -- Use same microcode as FAR JMP (0x330)
                                upc <= std_logic_vector(to_unsigned(16#330#, 11));
                                state <= BE_UCODE_FETCH;
                            end if;
                        end if;

                    ---------------------------------------------------------
                    -- BE_SxDT_WR1: SGDT/SIDT write first dword (limit | base[15:0])
                    ---------------------------------------------------------
                    when BE_SxDT_WR1 =>
                        mem_txn.addr <= agu_linear;
                        if is_sidt = '1' then
                            mem_txn.wdata <= idtr_rd.base(15 downto 0) & idtr_rd.limit;
                        else
                            mem_txn.wdata <= gdtr_rd.base(15 downto 0) & gdtr_rd.limit;
                        end if;
                        mem_txn.wstrb <= "1111";  -- 32-bit write
                        mem_pending <= '1';
                        mem_txn.is_write <= '1';
                        state <= BE_SxDT_WR1_WAIT;

                    ---------------------------------------------------------
                    -- BE_SxDT_WR1_WAIT: Wait for first dword write
                    ---------------------------------------------------------
                    when BE_SxDT_WR1_WAIT =>
                        if mem_ack = '1' then
                            mem_pending <= '0';
                            state <= BE_SxDT_WR2;
                        end if;

                    ---------------------------------------------------------
                    -- BE_SxDT_WR2: SGDT/SIDT write second word (base[31:16])
                    ---------------------------------------------------------
                    when BE_SxDT_WR2 =>
                        mem_txn.addr <= std_logic_vector(unsigned(agu_linear) + 4);
                        if is_sidt = '1' then
                            mem_txn.wdata <= x"0000" & idtr_rd.base(31 downto 16);
                        else
                            mem_txn.wdata <= x"0000" & gdtr_rd.base(31 downto 16);
                        end if;
                        mem_txn.wstrb <= "0011";  -- 16-bit write
                        mem_pending <= '1';
                        mem_txn.is_write <= '1';
                        state <= BE_SxDT_WR2_WAIT;

                    ---------------------------------------------------------
                    -- BE_SxDT_WR2_WAIT: Wait for second word write, end instruction
                    ---------------------------------------------------------
                    when BE_SxDT_WR2_WAIT =>
                        if mem_ack = '1' then
                            mem_pending <= '0';
                            advance_eip;
                            state <= BE_IDLE;
                        end if;

                    ---------------------------------------------------------
                    -- BE_HALT: CPU halted, wake on NMI or INTR (if IF=1)
                    ---------------------------------------------------------
                    when BE_HALT =>
                        halted_r <= '1';
                        int_r.intr_ack <= '0';  -- Clear any previous ack

                        -- NMI edge detection and latch
                        if nmi = '1' and int_r.nmi_prev = '0' then
                            int_r.nmi_pending <= '1';
                        end if;
                        int_r.nmi_prev <= nmi;

                        -- Wake on NMI (if not blocked) or INTR (if IF=1)
                        if int_r.nmi_pending = '1' and int_r.nmi_blocked = '0' then
                            -- NMI: vector 2, non-maskable (but blocked until IRET)
                            int_r.nmi_pending <= '0';
                            int_r.nmi_blocked <= '1';  -- Block further NMIs until IRET
                            exc_idt_r.vector <= std_logic_vector(to_unsigned(EXC_NMI, 8));
                            exc_idt_r.has_error <= '0';
                            halted_r <= '0';
                            state <= BE_INT_SETUP;
                        elsif intr = '1' and eflags_out(FLAG_IF) = '1' then
                            -- INTR: use provided vector, check IF flag
                            exc_idt_r.vector <= intr_vector;
                            exc_idt_r.has_error <= '0';
                            int_r.intr_ack <= '1';
                            halted_r <= '0';
                            state <= BE_INT_SETUP;
                        end if;

                    ---------------------------------------------------------
                    -- BE_SYS_SEG_STORE_SETUP: Read dest register for 16-bit merge
                    -- rf_rd_addr_b = modrm_rm (set combinatorially)
                    ---------------------------------------------------------
                    when BE_SYS_SEG_STORE_SETUP =>
                        grp6_r.dst_upper <= rf_rd_data_b(31 downto 16);
                        state <= BE_SYS_SEG_STORE;

                    ---------------------------------------------------------
                    -- BE_SYS_SEG_STORE: Store LDTR/TR selector to register
                    ---------------------------------------------------------
                    when BE_SYS_SEG_STORE =>
                        rf_wr_en_r <= '1';
                        rf_wr_addr_r <= curr_instr.modrm_rm;
                        if grp6_r.is_str = '1' then
                            rf_wr_data_r <= grp6_r.dst_upper & tr_rd.sel;
                        else
                            rf_wr_data_r <= grp6_r.dst_upper & ldtr_rd.sel;
                        end if;
                        -- synthesis translate_off
                        if G_DEBUG then
                            if grp6_r.is_str = '1' then
                                report "STR: selector=" & to_hstring(tr_rd.sel) &
                                       " dest_reg=" & to_hstring("00000" & curr_instr.modrm_rm) &
                                       " upper=" & to_hstring(grp6_r.dst_upper);
                            else
                                report "SLDT: selector=" & to_hstring(ldtr_rd.sel) &
                                       " dest_reg=" & to_hstring("00000" & curr_instr.modrm_rm) &
                                       " upper=" & to_hstring(grp6_r.dst_upper);
                            end if;
                        end if;
                        -- synthesis translate_on
                        advance_eip;
                        state <= BE_IDLE;

                    ---------------------------------------------------------
                    -- BE_SYS_SEG_STORE_MEM: Store LDTR/TR selector to memory
                    ---------------------------------------------------------
                    when BE_SYS_SEG_STORE_MEM =>
                        mem_txn.addr <= curr_instr.eff_addr;
                        if grp6_r.is_str = '1' then
                            mem_txn.wdata <= x"0000" & tr_rd.sel;
                        else
                            mem_txn.wdata <= x"0000" & ldtr_rd.sel;
                        end if;
                        mem_txn.wstrb <= "0011";  -- 16-bit write
                        mem_pending <= '1';
                        mem_txn.is_write <= '1';
                        state <= BE_SYS_SEG_STORE_MEM_WAIT;

                    ---------------------------------------------------------
                    -- BE_SYS_SEG_STORE_MEM_WAIT: Wait for SLDT/STR memory write
                    ---------------------------------------------------------
                    when BE_SYS_SEG_STORE_MEM_WAIT =>
                        if mem_ack = '1' then
                            mem_pending <= '0';
                            -- synthesis translate_off
                            if G_DEBUG then
                                if grp6_r.is_str = '1' then
                                    report "STR mem: selector=" & to_hstring(tr_rd.sel) &
                                           " addr=" & to_hstring(curr_instr.eff_addr);
                                else
                                    report "SLDT mem: selector=" & to_hstring(ldtr_rd.sel) &
                                           " addr=" & to_hstring(curr_instr.eff_addr);
                                end if;
                            end if;
                            -- synthesis translate_on
                            advance_eip;
                            state <= BE_IDLE;
                        end if;

                    ---------------------------------------------------------
                    -- BE_GRP6_CHECK: Shared privilege check and selector fetch
                    -- for LLDT/LTR/VERR/VERW/LAR/LSL
                    ---------------------------------------------------------
                    when BE_GRP6_CHECK =>
                        -- Real mode: #UD for all GROUP6 instructions
                        if cpu_mode = '0' then
                            raise_ud;
                        -- CPL check: LLDT/LTR require ring 0
                        elsif (grp6_r.instr = GRP6_LLDT or grp6_r.instr = GRP6_LTR) and
                              cs_selector(1 downto 0) /= "00" then
                            raise_gp((others => '0'));
                        elsif curr_instr.modrm_is_reg = '1' then
                            -- Register form: selector from GPR
                            grp6_r.sel <= rf_rd_data_a(15 downto 0);
                            if grp6_r.instr = GRP6_LTR then
                                -- LTR: no null check, go straight to GDT read
                                state <= BE_GRP6_GDT_RD1;
                            elsif rf_rd_data_a(15 downto 3) = "0000000000000" then
                                -- Null selector handling
                                case grp6_r.instr is
                                    when GRP6_LLDT =>
                                        state <= BE_LLDT_COMMIT;
                                    when GRP6_VERX | GRP6_LARLSL =>
                                        set_zf('0');
                                        advance_eip;
                                        state <= BE_IDLE;
                                    when others => null;
                                end case;
                            else
                                -- Non-null: GDT read
                                state <= BE_GRP6_GDT_RD1;
                            end if;
                        else
                            -- Memory form: read selector from memory
                            if curr_instr.addr_has_base = '1' or curr_instr.addr_has_index = '1' then
                                agu_next_state <= BE_GRP6_RD_SEL;
                                state <= BE_AGU_SETUP;
                            else
                                state <= BE_GRP6_RD_SEL;
                            end if;
                        end if;

                    ---------------------------------------------------------
                    -- BE_GRP6_RD_SEL: Read selector from memory (shared)
                    ---------------------------------------------------------
                    when BE_GRP6_RD_SEL =>
                        mem_txn.addr <= curr_instr.eff_addr;
                        mem_pending <= '1';
                        mem_txn.is_write <= '0';
                        state <= BE_GRP6_RD_SEL_WAIT;

                    ---------------------------------------------------------
                    -- BE_GRP6_RD_SEL_WAIT: Wait for selector read (shared)
                    ---------------------------------------------------------
                    when BE_GRP6_RD_SEL_WAIT =>
                        if mem_ack = '1' then
                            mem_pending <= '0';
                            grp6_r.sel <= mem_rdata(15 downto 0);
                            if grp6_r.instr = GRP6_LTR then
                                -- LTR: no null check
                                state <= BE_GRP6_GDT_RD1;
                            elsif mem_rdata(15 downto 3) = "0000000000000" then
                                -- Null selector
                                case grp6_r.instr is
                                    when GRP6_LLDT =>
                                        state <= BE_LLDT_COMMIT;
                                    when GRP6_VERX | GRP6_LARLSL =>
                                        set_zf('0');
                                        advance_eip;
                                        state <= BE_IDLE;
                                    when others => null;
                                end case;
                            else
                                -- Non-null: GDT read
                                state <= BE_GRP6_GDT_RD1;
                            end if;
                        end if;

                    ---------------------------------------------------------
                    -- BE_GRP6_GDT_RD1: Compute descriptor addr, check limits,
                    -- read low dword. Shared for LLDT/LTR/VERR/VERW/LAR/LSL.
                    ---------------------------------------------------------
                    when BE_GRP6_GDT_RD1 =>
                        case grp6_r.instr is
                            when GRP6_LLDT | GRP6_LTR =>
                                -- GDT-only: TI=1 is illegal
                                grp6_r.gdt_addr <= std_logic_vector(unsigned(gdtr_rd.base) +
                                                   (resize(unsigned(grp6_r.sel(15 downto 3)), 32) sll 3));
                                if grp6_r.sel(2) = '1' then
                                    raise_gp(x"0000" & grp6_r.sel);
                                elsif unsigned(grp6_r.sel(15 downto 3) & "000") + 7 > unsigned(gdtr_rd.limit) then
                                    raise_gp(x"0000" & grp6_r.sel);
                                elsif grp6_r.instr = GRP6_LTR and
                                      grp6_r.sel(15 downto 3) = "0000000000000" then
                                    -- LTR: null selector → #GP(0)
                                    raise_gp((others => '0'));
                                else
                                    mem_txn.addr <= std_logic_vector(unsigned(gdtr_rd.base) +
                                               (resize(unsigned(grp6_r.sel(15 downto 3)), 32) sll 3));
                                    mem_pending <= '1';
                                    mem_txn.is_write <= '0';
                                    state <= BE_GRP6_GDT_RD1_WAIT;
                                end if;

                            when GRP6_VERX | GRP6_LARLSL =>
                                -- GDT or LDT based on TI bit
                                if grp6_r.sel(2) = '0' then
                                    -- TI=0: GDT lookup
                                    grp6_r.gdt_addr <= std_logic_vector(unsigned(gdtr_rd.base) +
                                                       (resize(unsigned(grp6_r.sel(15 downto 3)), 32) sll 3));
                                    if unsigned(grp6_r.sel(15 downto 3) & "000") + 7 > unsigned(gdtr_rd.limit) then
                                        set_zf('0');
                                        advance_eip;
                                        state <= BE_IDLE;
                                    else
                                        mem_txn.addr <= std_logic_vector(unsigned(gdtr_rd.base) +
                                                   (resize(unsigned(grp6_r.sel(15 downto 3)), 32) sll 3));
                                        mem_pending <= '1';
                                        mem_txn.is_write <= '0';
                                        state <= BE_GRP6_GDT_RD1_WAIT;
                                    end if;
                                else
                                    -- TI=1: LDT lookup
                                    if ldtr_rd.sel(15 downto 3) = "0000000000000" then
                                        set_zf('0');
                                        advance_eip;
                                        state <= BE_IDLE;
                                    elsif unsigned(grp6_r.sel(15 downto 3) & "000") + 7 > unsigned(ldtr_rd.lim) then
                                        set_zf('0');
                                        advance_eip;
                                        state <= BE_IDLE;
                                    else
                                        grp6_r.gdt_addr <= std_logic_vector(unsigned(ldtr_rd.base) +
                                                       (resize(unsigned(grp6_r.sel(15 downto 3)), 32) sll 3));
                                        mem_txn.addr <= std_logic_vector(unsigned(ldtr_rd.base) +
                                                   (resize(unsigned(grp6_r.sel(15 downto 3)), 32) sll 3));
                                        mem_pending <= '1';
                                        mem_txn.is_write <= '0';
                                        state <= BE_GRP6_GDT_RD1_WAIT;
                                    end if;
                                end if;
                        end case;

                    ---------------------------------------------------------
                    -- BE_GRP6_GDT_RD1_WAIT: Wait for low dword read
                    ---------------------------------------------------------
                    when BE_GRP6_GDT_RD1_WAIT =>
                        if mem_ack = '1' then
                            mem_pending <= '0';
                            grp6_r.desc_lo <= mem_rdata;
                            state <= BE_GRP6_GDT_RD2;
                        end if;

                    ---------------------------------------------------------
                    -- BE_GRP6_GDT_RD2: Read high dword of descriptor
                    ---------------------------------------------------------
                    when BE_GRP6_GDT_RD2 =>
                        mem_txn.addr <= std_logic_vector(unsigned(grp6_r.gdt_addr) + 4);
                        mem_pending <= '1';
                        mem_txn.is_write <= '0';
                        state <= BE_GRP6_GDT_RD2_WAIT;

                    ---------------------------------------------------------
                    -- BE_GRP6_GDT_RD2_WAIT: Wait for high dword, dispatch to
                    -- per-instruction VALIDATE/COMMIT
                    ---------------------------------------------------------
                    when BE_GRP6_GDT_RD2_WAIT =>
                        if mem_ack = '1' then
                            mem_pending <= '0';
                            grp6_r.desc_hi <= mem_rdata;
                            case grp6_r.instr is
                                when GRP6_LLDT   => state <= BE_LLDT_VALIDATE;
                                when GRP6_LTR    => state <= BE_LTR_VALIDATE;
                                when GRP6_VERX   => state <= BE_VERX_VALIDATE;
                                when GRP6_LARLSL => state <= BE_LARLSL_COMMIT;
                            end case;
                        end if;

                    ---------------------------------------------------------
                    -- BE_LLDT_VALIDATE: Validate LDT descriptor type and P bit
                    -- LDT descriptor: S=0, Type=0010 (LDT)
                    -- Access rights byte is in grp6_r.desc_hi[15:8]
                    ---------------------------------------------------------
                    when BE_LLDT_VALIDATE =>
                        -- Check descriptor type: must be LDT (S=0, Type=0010)
                        -- grp6_r.desc_hi[12] = S bit (should be 0)
                        -- grp6_r.desc_hi[11:8] = Type (should be 0010)
                        if grp6_r.desc_hi(DESC_HI_S) = '1' then
                            -- S=1: not a system segment, #GP(selector)
                            -- synthesis translate_off
                            if G_DEBUG then report "LLDT #GP(sel): S=1 (not system segment)"; end if;
                            -- synthesis translate_on
                            raise_gp(x"0000" & grp6_r.sel);
                        elsif grp6_r.desc_hi(DESC_HI_TYPE_HI downto DESC_HI_TYPE_LO) /= SYS_TYPE_LDT then
                            -- Wrong type: not LDT, #GP(selector)
                            -- synthesis translate_off
                            if G_DEBUG then
                                report "LLDT #GP(sel): type=" & to_hstring("0000" & grp6_r.desc_hi(DESC_HI_TYPE_HI downto DESC_HI_TYPE_LO)) &
                                       " (expected LDT=0010)";
                            end if;
                            -- synthesis translate_on
                            raise_gp(x"0000" & grp6_r.sel);
                        elsif grp6_r.desc_hi(DESC_HI_P) = '0' then
                            -- P=0: segment not present, #NP(selector)
                            -- synthesis translate_off
                            if G_DEBUG then report "LLDT #NP(sel): segment not present"; end if;
                            -- synthesis translate_on
                            raise_np(x"0000" & grp6_r.sel);
                        else
                            -- All checks passed: commit to LDTR
                            state <= BE_LLDT_COMMIT;
                        end if;

                    ---------------------------------------------------------
                    -- BE_LLDT_COMMIT: Write selector and descriptor to LDTR
                    ---------------------------------------------------------
                    when BE_LLDT_COMMIT =>
                        -- Write selector to LDTR
                        ldtr_r.wr_sel <= '1';
                        ldtr_r.sel_in <= grp6_r.sel;
                        -- If null selector, use reset descriptor; otherwise, parse fetched descriptor
                        if grp6_r.sel(15 downto 3) = "0000000000000" then
                            ldtr_r.wr_desc <= '1';
                            ldtr_r.desc_out <= SEG_DESC_RESET;
                        else
                            ldtr_r.wr_desc <= '1';
                            -- Parse descriptor from grp6_r.desc_lo and grp6_r.desc_hi
                            ldtr_r.desc_out.selector <= grp6_r.sel;
                            ldtr_r.desc_out.base <= grp6_r.desc_hi(31 downto 24) &
                                                    grp6_r.desc_hi(7 downto 0) &
                                                    grp6_r.desc_lo(31 downto 16);
                            ldtr_r.desc_out.seg_limit <= grp6_r.desc_hi(DESC_HI_LIMIT_HI downto DESC_HI_LIMIT_LO) &
                                                         grp6_r.desc_lo(15 downto 0);
                            ldtr_r.desc_out.rights <= grp6_r.desc_hi(DESC_HI_P downto DESC_HI_TYPE_LO);
                            ldtr_r.desc_out.flags <= grp6_r.desc_hi(DESC_HI_FLAGS_HI downto DESC_HI_FLAGS_LO);
                        end if;
                        -- synthesis translate_off
                        if G_DEBUG then report "LLDT commit: selector=" & to_hstring(grp6_r.sel); end if;
                        -- synthesis translate_on
                        -- Update EIP
                        advance_eip;
                        state <= BE_IDLE;

                    ---------------------------------------------------------
                    -- BE_LTR_VALIDATE: Validate TSS descriptor
                    -- TSS descriptor: S=0, Type=1001 (32-bit avail) or 0001 (16-bit avail)
                    -- Must NOT be busy (Type bit 1 = 0)
                    ---------------------------------------------------------
                    when BE_LTR_VALIDATE =>
                        -- Check S bit: must be 0 (system segment)
                        if grp6_r.desc_hi(DESC_HI_S) = '1' then
                            -- synthesis translate_off
                            if G_DEBUG then report "LTR #GP(sel): S=1 (not system segment)"; end if;
                            -- synthesis translate_on
                            raise_gp(x"0000" & grp6_r.sel);
                        -- Check Type: must be available TSS (0001 or 1001), not busy (x011 or x0x1 with bit 1 set)
                        elsif grp6_r.desc_hi(DESC_HI_TYPE_HI downto DESC_HI_TYPE_LO) /= SYS_TYPE_TSS16_AVAIL and
                              grp6_r.desc_hi(DESC_HI_TYPE_HI downto DESC_HI_TYPE_LO) /= SYS_TYPE_TSS32_AVAIL then
                            -- Check if it's a busy TSS
                            if grp6_r.desc_hi(DESC_HI_TYPE_HI downto DESC_HI_TYPE_LO) = SYS_TYPE_TSS16_BUSY or
                               grp6_r.desc_hi(DESC_HI_TYPE_HI downto DESC_HI_TYPE_LO) = SYS_TYPE_TSS32_BUSY then
                                -- TSS already busy: #GP(selector)
                                -- synthesis translate_off
                                if G_DEBUG then report "LTR #GP(sel): TSS already busy"; end if;
                                -- synthesis translate_on
                                exc_err_r.gp <= '1';
                                exc_err_r.gp_code <= x"0000" & grp6_r.sel;
                            else
                                -- Wrong type entirely: not a TSS
                                -- synthesis translate_off
                                if G_DEBUG then
                                    report "LTR #GP(sel): type=" & to_hstring("0000" & grp6_r.desc_hi(DESC_HI_TYPE_HI downto DESC_HI_TYPE_LO)) &
                                           " (not a TSS)";
                                end if;
                                -- synthesis translate_on
                                exc_err_r.gp <= '1';
                                exc_err_r.gp_code <= x"0000" & grp6_r.sel;
                            end if;
                            state <= BE_IDLE;
                        elsif grp6_r.desc_hi(DESC_HI_P) = '0' then
                            -- P=0: segment not present, #NP(selector)
                            -- synthesis translate_off
                            if G_DEBUG then report "LTR #NP(sel): TSS not present"; end if;
                            -- synthesis translate_on
                            raise_np(x"0000" & grp6_r.sel);
                        else
                            -- All checks passed: set busy bit in GDT
                            state <= BE_LTR_SET_BUSY;
                        end if;

                    ---------------------------------------------------------
                    -- BE_LTR_SET_BUSY: Write busy bit back to GDT
                    -- Type field bit 1: Available(0x09) -> Busy(0x0B)
                    ---------------------------------------------------------
                    when BE_LTR_SET_BUSY =>
                        -- Write back high dword with busy bit set (Type bit 1)
                        mem_txn.addr <= std_logic_vector(unsigned(grp6_r.gdt_addr) + 4);
                        -- Set bit 9 (Type bit 1) in high dword
                        mem_txn.wdata <= grp6_r.desc_hi or x"00000200";
                        mem_txn.wstrb <= "1111";  -- 32-bit write
                        mem_pending <= '1';
                        mem_txn.is_write <= '1';
                        state <= BE_LTR_SET_BUSY_WAIT;

                    ---------------------------------------------------------
                    -- BE_LTR_SET_BUSY_WAIT: Wait for busy bit write
                    ---------------------------------------------------------
                    when BE_LTR_SET_BUSY_WAIT =>
                        if mem_ack = '1' then
                            mem_pending <= '0';
                            -- Update our cached copy with busy bit
                            grp6_r.desc_hi <= grp6_r.desc_hi or x"00000200";
                            state <= BE_LTR_COMMIT;
                        end if;

                    ---------------------------------------------------------
                    -- BE_LTR_COMMIT: Write selector and descriptor to TR
                    ---------------------------------------------------------
                    when BE_LTR_COMMIT =>
                        -- Write selector to TR
                        tr_r.wr_sel <= '1';
                        tr_r.sel_in <= grp6_r.sel;
                        -- Parse and write descriptor (with busy bit set)
                        tr_r.wr_desc <= '1';
                        tr_r.desc_out.selector <= grp6_r.sel;
                        tr_r.desc_out.base <= grp6_r.desc_hi(31 downto 24) &
                                              grp6_r.desc_hi(7 downto 0) &
                                              grp6_r.desc_lo(31 downto 16);
                        tr_r.desc_out.seg_limit <= grp6_r.desc_hi(DESC_HI_LIMIT_HI downto DESC_HI_LIMIT_LO) &
                                                   grp6_r.desc_lo(15 downto 0);
                        tr_r.desc_out.rights <= grp6_r.desc_hi(DESC_HI_P downto DESC_HI_TYPE_LO);
                        tr_r.desc_out.flags <= grp6_r.desc_hi(DESC_HI_FLAGS_HI downto DESC_HI_FLAGS_LO);
                        -- synthesis translate_off
                        if G_DEBUG then
                            report "LTR commit: selector=" & to_hstring(grp6_r.sel) &
                                   " base=" & to_hstring(grp6_r.desc_hi(31 downto 24) &
                                                         grp6_r.desc_hi(7 downto 0) &
                                                         grp6_r.desc_lo(31 downto 16));
                        end if;
                        -- synthesis translate_on
                        -- Update EIP
                        advance_eip;
                        state <= BE_IDLE;

                    ---------------------------------------------------------
                    -- BE_VERX_VALIDATE: Check descriptor and set ZF
                    -- Descriptor high dword layout:
                    --   [15] = P (present)
                    --   [14:13] = DPL
                    --   [12] = S (1=code/data segment)
                    --   [11:8] = Type
                    -- For code segments (Type[3]=1): Type[1]=R (readable)
                    -- For data segments (Type[3]=0): Type[1]=W (writable)
                    ---------------------------------------------------------
                    when BE_VERX_VALIDATE =>
                        -- Check P (present) and S (must be code/data segment)
                        if grp6_r.desc_hi(DESC_HI_P) = '0' or grp6_r.desc_hi(DESC_HI_S) = '0' then
                            -- Not present or system segment: ZF = 0
                            set_zf('0');
                        -- Privilege check: DPL >= max(CPL, RPL)
                        -- Fail if DPL < CPL or DPL < RPL
                        elsif grp6_r.desc_hi(DESC_HI_DPL_HI downto DESC_HI_DPL_LO) < cs_selector(1 downto 0) or
                              grp6_r.desc_hi(DESC_HI_DPL_HI downto DESC_HI_DPL_LO) < grp6_r.sel(1 downto 0) then
                            -- Privilege violation: ZF = 0
                            set_zf('0');
                        elsif grp6_r.is_verw = '1' then
                            -- VERW: Check if writable
                            -- Only data segments (Type[3]=0) with W bit (Type[1]=1) are writable
                            if grp6_r.desc_hi(DESC_HI_TYPE_HI) = '0' and grp6_r.desc_hi(DESC_HI_TYPE_LO + 1) = '1' then
                                -- Data segment with W=1: ZF = 1
                                set_zf('1');
                            else
                                -- Not writable: ZF = 0
                                set_zf('0');
                            end if;
                        else
                            -- VERR: Check if readable
                            -- Data segments (Type[3]=0) are always readable
                            -- Code segments (Type[3]=1) are readable if R bit (Type[1]=1) is set
                            if grp6_r.desc_hi(DESC_HI_TYPE_HI) = '0' then
                                -- Data segment: always readable, ZF = 1
                                set_zf('1');
                            elsif grp6_r.desc_hi(DESC_HI_TYPE_LO + 1) = '1' then
                                -- Code segment with R=1: readable, ZF = 1
                                set_zf('1');
                            else
                                -- Code segment with R=0: not readable, ZF = 0
                                set_zf('0');
                            end if;
                        end if;
                        -- Update EIP
                        advance_eip;
                        state <= BE_IDLE;

                    ---------------------------------------------------------
                    -- BE_ARPL: Adjust RPL Field of Segment Selector (register form)
                    -- ARPL r/m16, r16 - compare RPL bits and adjust if needed
                    ---------------------------------------------------------
                    when BE_ARPL =>
                        -- Check for real mode - ARPL is #UD in real mode
                        if cpu_mode = '0' then
                            -- synthesis translate_off
                            if G_DEBUG then report "ARPL #UD: real mode"; end if;
                            -- synthesis translate_on
                            raise_ud;
                        else
                        -- rf_rd_data_a = dst (modrm_rm), rf_rd_data_b = src (modrm_reg)
                        -- Compare RPL (bits 1:0)
                        if rf_rd_data_a(1 downto 0) < rf_rd_data_b(1 downto 0) then
                            -- dst.RPL < src.RPL: set dst.RPL = src.RPL, ZF=1
                            rf_wr_en_r <= '1';
                            rf_wr_addr_r <= curr_instr.modrm_rm;
                            rf_wr_data_r <= rf_rd_data_a(31 downto 2) & rf_rd_data_b(1 downto 0);
                            set_zf('1');
                        else
                            -- dst.RPL >= src.RPL: no change, ZF=0
                            set_zf('0');
                        end if;
                        -- Update EIP
                        advance_eip;
                        state <= BE_IDLE;
                        end if; -- cpu_mode check

                    ---------------------------------------------------------
                    -- BE_ARPL_MEM_RD: Read selector from memory
                    ---------------------------------------------------------
                    when BE_ARPL_MEM_RD =>
                        -- Check for real mode - ARPL is #UD in real mode
                        if cpu_mode = '0' then
                            -- synthesis translate_off
                            if G_DEBUG then report "ARPL mem #UD: real mode"; end if;
                            -- synthesis translate_on
                            raise_ud;
                        else
                            mem_txn.addr <= curr_instr.eff_addr;
                            mem_pending <= '1';
                            mem_txn.is_write <= '0';
                            state <= BE_ARPL_MEM_RD_WAIT;
                        end if;

                    ---------------------------------------------------------
                    -- BE_ARPL_MEM_RD_WAIT: Wait for memory read, compare RPL
                    ---------------------------------------------------------
                    when BE_ARPL_MEM_RD_WAIT =>
                        if mem_ack = '1' then
                            mem_pending <= '0';
                            -- mem_rdata[15:0] = dst selector
                            -- rf_rd_data_b = src (modrm_reg)
                            if mem_rdata(1 downto 0) < rf_rd_data_b(1 downto 0) then
                                -- dst.RPL < src.RPL: write adjusted selector, ZF=1
                                grp6_r.sel <= mem_rdata(15 downto 2) & rf_rd_data_b(1 downto 0);
                                set_zf('1');
                                state <= BE_ARPL_MEM_WR;
                            else
                                -- dst.RPL >= src.RPL: no change, ZF=0
                                set_zf('0');
                                -- Update EIP
                                advance_eip;
                                state <= BE_IDLE;
                            end if;
                        end if;

                    ---------------------------------------------------------
                    -- BE_ARPL_MEM_WR: Write adjusted selector to memory
                    ---------------------------------------------------------
                    when BE_ARPL_MEM_WR =>
                        mem_txn.addr <= curr_instr.eff_addr;
                        mem_txn.wdata <= x"0000" & grp6_r.sel;
                        mem_pending <= '1';
                        mem_txn.is_write <= '1';
                        state <= BE_ARPL_MEM_WR_WAIT;

                    ---------------------------------------------------------
                    -- BE_ARPL_MEM_WR_WAIT: Wait for memory write
                    ---------------------------------------------------------
                    when BE_ARPL_MEM_WR_WAIT =>
                        if mem_ack = '1' then
                            mem_pending <= '0';
                            -- Update EIP
                            advance_eip;
                            state <= BE_IDLE;
                        end if;

                    ---------------------------------------------------------
                    -- BE_LARLSL_COMMIT: Validate descriptor and commit result
                    -- LAR: Load access rights (bits 23:16 of high dword, plus flags)
                    -- LSL: Load segment limit (bits 15:0 of low + 19:16 of high)
                    -- Descriptor high dword layout:
                    --   [31:24] = Base[31:24]
                    --   [23] = G (granularity)
                    --   [22] = D/B (default operation size)
                    --   [21] = L (64-bit code segment)
                    --   [20] = AVL (available for system use)
                    --   [19:16] = Limit[19:16]
                    --   [15] = P (present)
                    --   [14:13] = DPL
                    --   [12] = S (1=code/data, 0=system)
                    --   [11:8] = Type
                    --   [7:0] = Base[23:16]
                    ---------------------------------------------------------
                    when BE_LARLSL_COMMIT =>
                        -- For LAR/LSL, valid descriptors are:
                        -- - Code/data segments (S=1): ALL types valid
                        -- - System segments (S=0): LDT, TSS (avail/busy), call gates (LAR only)
                        -- Check P bit - not present means ZF=0
                        if grp6_r.desc_hi(DESC_HI_P) = '0' then
                            -- Not present: ZF = 0
                            set_zf('0');
                        -- Privilege check: DPL >= max(CPL, RPL)
                        -- Fail if DPL < CPL or DPL < RPL
                        elsif grp6_r.desc_hi(DESC_HI_DPL_HI downto DESC_HI_DPL_LO) < cs_selector(1 downto 0) or
                              grp6_r.desc_hi(DESC_HI_DPL_HI downto DESC_HI_DPL_LO) < grp6_r.sel(1 downto 0) then
                            -- Privilege violation: ZF = 0
                            set_zf('0');
                        elsif grp6_r.is_lsl = '1' then
                            -- LSL: Load Segment Limit
                            -- Valid system types: LDT(2), TSS16 avail(1), TSS16 busy(3),
                            --                     TSS32 avail(9), TSS32 busy(B) - NO gates
                            if grp6_r.desc_hi(DESC_HI_S) = '0' and  -- System segment (S=0)
                               grp6_r.desc_hi(DESC_HI_TYPE_HI downto DESC_HI_TYPE_LO) /= SYS_TYPE_LDT and
                               grp6_r.desc_hi(DESC_HI_TYPE_HI downto DESC_HI_TYPE_LO) /= SYS_TYPE_TSS16_AVAIL and
                               grp6_r.desc_hi(DESC_HI_TYPE_HI downto DESC_HI_TYPE_LO) /= SYS_TYPE_TSS16_BUSY and
                               grp6_r.desc_hi(DESC_HI_TYPE_HI downto DESC_HI_TYPE_LO) /= SYS_TYPE_TSS32_AVAIL and
                               grp6_r.desc_hi(DESC_HI_TYPE_HI downto DESC_HI_TYPE_LO) /= SYS_TYPE_TSS32_BUSY then
                                -- Invalid system type for LSL: ZF = 0
                                set_zf('0');
                            else
                                -- Valid: load limit
                                rf_wr_en_r <= '1';
                                rf_wr_addr_r <= curr_instr.modrm_reg;
                                if grp6_r.desc_hi(DESC_HI_FLAGS_HI) = '1' then
                                    -- G=1: limit is page-granular, multiply by 4K and add 0xFFF
                                    lsl_full_v := grp6_r.desc_hi(DESC_HI_LIMIT_HI downto DESC_HI_LIMIT_LO) &
                                                  grp6_r.desc_lo(15 downto 0) &
                                                  x"FFF";
                                else
                                    -- G=0: limit is byte-granular
                                    lsl_full_v := x"000" &
                                                  grp6_r.desc_hi(DESC_HI_LIMIT_HI downto DESC_HI_LIMIT_LO) &
                                                  grp6_r.desc_lo(15 downto 0);
                                end if;
                                -- 16-bit operand size: preserve upper 16 bits of destination
                                if curr_instr.op_typ = OP_TYP_WORD then
                                    rf_wr_data_r <= rf_rd_data_b(31 downto 16) & lsl_full_v(15 downto 0);
                                else
                                    rf_wr_data_r <= lsl_full_v;
                                end if;
                                set_zf('1');
                            end if;
                        else
                            -- LAR: Load Access Rights
                            -- Valid system types: LDT(2), TSS16 avail(1), TSS16 busy(3),
                            --                     TSS32 avail(9), TSS32 busy(B),
                            --                     call gate 16(4), call gate 32(C)
                            if grp6_r.desc_hi(DESC_HI_S) = '0' and  -- System segment (S=0)
                               grp6_r.desc_hi(DESC_HI_TYPE_HI downto DESC_HI_TYPE_LO) /= SYS_TYPE_LDT and
                               grp6_r.desc_hi(DESC_HI_TYPE_HI downto DESC_HI_TYPE_LO) /= SYS_TYPE_TSS16_AVAIL and
                               grp6_r.desc_hi(DESC_HI_TYPE_HI downto DESC_HI_TYPE_LO) /= SYS_TYPE_TSS16_BUSY and
                               grp6_r.desc_hi(DESC_HI_TYPE_HI downto DESC_HI_TYPE_LO) /= SYS_TYPE_TSS32_AVAIL and
                               grp6_r.desc_hi(DESC_HI_TYPE_HI downto DESC_HI_TYPE_LO) /= SYS_TYPE_TSS32_BUSY and
                               grp6_r.desc_hi(DESC_HI_TYPE_HI downto DESC_HI_TYPE_LO) /= SYS_TYPE_CALL_GATE16 and
                               grp6_r.desc_hi(DESC_HI_TYPE_HI downto DESC_HI_TYPE_LO) /= SYS_TYPE_CALL_GATE32 then
                                -- Invalid system type for LAR: ZF = 0
                                set_zf('0');
                            else
                                -- Valid: load access rights
                                rf_wr_en_r <= '1';
                                rf_wr_addr_r <= curr_instr.modrm_reg;
                                -- LAR returns: 00 | (G,D/B,L,AVL,0000) | (P,DPL,S,Type) | 00
                                lar_full_v := x"00" &
                                              grp6_r.desc_hi(DESC_HI_FLAGS_HI downto DESC_HI_FLAGS_LO) & "0000" &
                                              grp6_r.desc_hi(DESC_HI_P downto DESC_HI_TYPE_LO) &
                                              x"00";
                                -- 16-bit operand size: preserve upper 16 bits of destination
                                if curr_instr.op_typ = OP_TYP_WORD then
                                    rf_wr_data_r <= rf_rd_data_b(31 downto 16) & lar_full_v(15 downto 0);
                                else
                                    rf_wr_data_r <= lar_full_v;
                                end if;
                                set_zf('1');
                            end if;
                        end if;
                        -- Update EIP
                        advance_eip;
                        state <= BE_IDLE;

                    ---------------------------------------------------------
                    -- BE_TF_TRAP: TF (Trap Flag) single-step trap
                    -- Generates #DB (debug exception) after instruction
                    -- completes when TF=1 in EFLAGS
                    ---------------------------------------------------------
                    when BE_TF_TRAP =>
                        -- Raise #DB debug exception
                        -- EIP should already point to next instruction
                        exc_err_r.db <= '1';
                        -- DR6.BS (bit 14) set via tf_trap output → cpu_core → debug_regs
                        -- Wait one cycle for exception_ctrl to latch #DB
                        state <= BE_TF_WAIT;

                    ---------------------------------------------------------
                    -- BE_TF_WAIT: allow exception_ctrl to latch #DB
                    ---------------------------------------------------------
                    when BE_TF_WAIT =>
                        state <= BE_EXC_ENTRY;

                    ---------------------------------------------------------
                    -- BE_MUL_WAIT: wait for registered multiply result
                    ---------------------------------------------------------
                    when BE_MUL_WAIT =>
                        if mul_done = '1' then
                            -- Choose merge source: port B for IMUL3 (use_imm), port A for Group3
                            if ui_use_imm = '1' and curr_instr.op_typ /= OP_TYP_DWORD then
                                mul_merge_v := rf_rd_data_b;
                            else
                                mul_merge_v := rf_rd_data_a;
                            end if;
                            -- Writeback result
                            if ui_dst_we = '1' then
                                if ui_dst = SLOT_T0 then
                                    t0_r <= apply_write_mask(mul_merge_v, mul_result, curr_instr.dst_write_mask);
                                elsif ui_dst = SLOT_T1 then
                                    t1_r <= apply_write_mask(mul_merge_v, mul_result, curr_instr.dst_write_mask);
                                else
                                    rf_wr_en_r <= '1';
                                    rf_wr_addr_r <= resolved_dst;
                                    if curr_instr.op_typ = OP_TYP_BYTE then
                                        -- 8-bit MUL: AX = product (write both AL and AH)
                                        rf_wr_data_r <= apply_write_mask(mul_merge_v, mul_result, "0011");
                                    else
                                        rf_wr_data_r <= apply_write_mask(mul_merge_v, mul_result, curr_instr.dst_write_mask);
                                    end if;
                                end if;
                            end if;

                            -- EDX write for word/dword MUL/IMUL (Group3 forms)
                            if (ui_alu_op = "10101") or
                               (ui_alu_op = "10110" and ui_use_imm = '0') then
                                if curr_instr.op_typ /= OP_TYP_BYTE then
                                    rf_wr2_en_r <= '1';
                                    rf_wr2_addr_r <= REG_EDX;
                                    rf_wr2_data_r <= mul_result_hi;
                                end if;
                            end if;

                            -- CF/OF flag computation for MUL/IMUL
                            if ui_upd_flags = '1' then
                                eflags_we_r <= '1';
                                eflags_in_r <= eflags_out;
                                -- SF, ZF, AF, PF are architecturally undefined for MUL/IMUL
                                -- but must match QEMU behavior (computed from result)
                                eflags_in_r(4) <= '0';   -- AF undefined
                                case curr_instr.op_typ is
                                    when OP_TYP_BYTE =>
                                        eflags_in_r(7) <= mul_result(7);   -- SF
                                        if mul_result(7 downto 0) = x"00" then
                                            eflags_in_r(6) <= '1';  -- ZF
                                        else
                                            eflags_in_r(6) <= '0';
                                        end if;
                                    when OP_TYP_WORD =>
                                        eflags_in_r(7) <= mul_result(15);  -- SF
                                        if mul_result(15 downto 0) = x"0000" then
                                            eflags_in_r(6) <= '1';  -- ZF
                                        else
                                            eflags_in_r(6) <= '0';
                                        end if;
                                    when others =>
                                        eflags_in_r(7) <= mul_result(31);  -- SF
                                        if mul_result = x"00000000" then
                                            eflags_in_r(6) <= '1';  -- ZF
                                        else
                                            eflags_in_r(6) <= '0';
                                        end if;
                                end case;
                                eflags_in_r(2) <= not (mul_result(7) xor mul_result(6) xor
                                    mul_result(5) xor mul_result(4) xor mul_result(3) xor
                                    mul_result(2) xor mul_result(1) xor mul_result(0));  -- PF
                                -- CF=OF=1 if upper half is significant
                                if mul_is_signed_r = '0' then
                                    -- Unsigned MUL: CF=OF=1 if upper half non-zero
                                    case curr_instr.op_typ is
                                        when OP_TYP_BYTE =>
                                            if mul_result(15 downto 8) /= x"00" then
                                                eflags_in_r(0) <= '1';   -- CF
                                                eflags_in_r(11) <= '1';  -- OF
                                            else
                                                eflags_in_r(0) <= '0';
                                                eflags_in_r(11) <= '0';
                                            end if;
                                        when OP_TYP_WORD =>
                                            if mul_result_hi(15 downto 0) /= x"0000" then
                                                eflags_in_r(0) <= '1';
                                                eflags_in_r(11) <= '1';
                                            else
                                                eflags_in_r(0) <= '0';
                                                eflags_in_r(11) <= '0';
                                            end if;
                                        when others =>
                                            if mul_result_hi /= x"00000000" then
                                                eflags_in_r(0) <= '1';
                                                eflags_in_r(11) <= '1';
                                            else
                                                eflags_in_r(0) <= '0';
                                                eflags_in_r(11) <= '0';
                                            end if;
                                    end case;
                                else
                                    -- Signed IMUL: CF=OF=1 if upper half not sign extension
                                    case curr_instr.op_typ is
                                        when OP_TYP_BYTE =>
                                            if mul_result(15 downto 8) /= (7 downto 0 => mul_result(7)) then
                                                eflags_in_r(0) <= '1';
                                                eflags_in_r(11) <= '1';
                                            else
                                                eflags_in_r(0) <= '0';
                                                eflags_in_r(11) <= '0';
                                            end if;
                                        when OP_TYP_WORD =>
                                            if mul_result_hi(15 downto 0) /= (15 downto 0 => mul_result(15)) then
                                                eflags_in_r(0) <= '1';
                                                eflags_in_r(11) <= '1';
                                            else
                                                eflags_in_r(0) <= '0';
                                                eflags_in_r(11) <= '0';
                                            end if;
                                        when others =>
                                            if mul_result_hi /= (31 downto 0 => mul_result(31)) then
                                                eflags_in_r(0) <= '1';
                                                eflags_in_r(11) <= '1';
                                            else
                                                eflags_in_r(0) <= '0';
                                                eflags_in_r(11) <= '0';
                                            end if;
                                    end case;
                                end if;
                            end if;

                            -- Advance microcode or end instruction
                            if ui_end_instr = '1' then
                                if seg_wr_r.accessed_writeback = '1' then
                                    state <= BE_SEG_SET_ACCESSED;
                                else
                                    if flush_r = '0' then
                                        advance_eip;
                                    end if;
                                    state <= BE_IDLE;
                                end if;
                            else
                                upc <= ui_next_ua;
                                state <= BE_UCODE_FETCH;
                            end if;
                        end if;

                    ---------------------------------------------------------
                    -- BE_DIV_WAIT: wait for registered divide result
                    ---------------------------------------------------------
                    when BE_DIV_WAIT =>
                        if div_done = '1' then
                            if div_error_in = '1' then
                                -- Division error (#DE): enter exception path
                                exc_idt_r.vector <= std_logic_vector(to_unsigned(EXC_DE, 8));
                                exc_idt_r.has_error <= '0';
                                exc_idt_r.error_code <= (others => '0');
                                exc_idt_r.saved_eip <= eip_out;
                                start_idt_read(std_logic_vector(to_unsigned(EXC_DE, 8)));
                            else
                                -- Writeback quotient to destination register
                                if ui_dst_we = '1' then
                                    if ui_dst = SLOT_T0 then
                                        t0_r <= apply_write_mask(rf_rd_data_a, div_result, curr_instr.dst_write_mask);
                                    elsif ui_dst = SLOT_T1 then
                                        t1_r <= apply_write_mask(rf_rd_data_a, div_result, curr_instr.dst_write_mask);
                                    else
                                        rf_wr_en_r <= '1';
                                        rf_wr_addr_r <= resolved_dst;
                                        if curr_instr.op_typ = OP_TYP_BYTE then
                                            -- 8-bit DIV/IDIV: AX = rem:quot (write both AL and AH)
                                            rf_wr_data_r <= apply_write_mask(rf_rd_data_a, div_result, "0011");
                                        else
                                            rf_wr_data_r <= apply_write_mask(rf_rd_data_a, div_result, curr_instr.dst_write_mask);
                                        end if;
                                    end if;
                                end if;

                                -- Write remainder to EDX for word/dword ops (Group3 DIV/IDIV)
                                if curr_instr.op_typ /= OP_TYP_BYTE then
                                    rf_wr2_en_r <= '1';
                                    rf_wr2_addr_r <= REG_EDX;
                                    rf_wr2_data_r <= div_result_hi;
                                end if;

                                -- Advance microcode or end instruction
                                if ui_end_instr = '1' then
                                    if seg_wr_r.accessed_writeback = '1' then
                                        state <= BE_SEG_SET_ACCESSED;
                                    else
                                        if flush_r = '0' then
                                            advance_eip;
                                        end if;
                                        state <= BE_IDLE;
                                    end if;
                                else
                                    upc <= ui_next_ua;
                                    state <= BE_UCODE_FETCH;
                                end if;
                            end if;
                        end if;

                    ---------------------------------------------------------
                    -- Default case: go to IDLE
                    ---------------------------------------------------------
                    when others =>
                        state <= BE_IDLE;

                end case;
            end if;
        end if;
    end process;

    ---------------------------------------------------------------------------
    -- PSL Assertions
    ---------------------------------------------------------------------------
    -- psl default clock is rising_edge(clk);

    -- exec_resp_valid should only assert in IDLE state
    -- psl assert always (exec_resp_valid_r = '1') -> (state = BE_IDLE);

    -- Memory pending should be cleared when ack received
    -- psl assert always (mem_ack = '1' and mem_pending = '1') ->
    --                   next (mem_pending = '0');

    ---------------------------------------------------------------------------
    -- AXI Interface Assertions (AXI4 Protocol Compliance per ARM AMBA spec)
    ---------------------------------------------------------------------------

    -- No spurious re-requests: arvalid must be '0' when completing a transaction
    -- This prevents the race condition where changing mem_txn.addr while mem_pending='1'
    -- causes a read at the old address
    -- psl assert always (mem_ack = '1') -> (axi_mem_out.arvalid = '0');

    -- Address latch correctness: when transaction starts (rising edge of mem_pending),
    -- the latched address should match current address on the next cycle
    -- psl assert always (mem_pending = '1' and mem_pending_prev = '0') ->
    --                   next (mem_txn_latch.addr = mem_txn.addr);

    -- Address stability: once a read transaction is in progress, address stays stable
    -- psl assert always (axi_mem_out.arvalid = '1' and mem_ack = '0') ->
    --                   next (axi_mem_out.arvalid = '0' or axi_mem_out.araddr = prev(axi_mem_out.araddr));

    -- No response without request: mem_ack should only be '1' when we have a pending request
    -- psl assert always (mem_ack = '1') -> (mem_pending = '1');

    -- Write address stability (same as read)
    -- psl assert always (axi_mem_out.awvalid = '1' and mem_ack = '0') ->
    --                   next (axi_mem_out.awvalid = '0' or axi_mem_out.awaddr = prev(axi_mem_out.awaddr));

    -- AXI4 VALID stability: Once arvalid asserted, must stay high until arready
    -- psl assert always (axi_mem_out.arvalid = '1' and axi_mem_in.arready = '0') ->
    --                   next (axi_mem_out.arvalid = '1');

    -- AXI4 VALID stability: Once awvalid asserted, must stay high until awready
    -- psl assert always (axi_mem_out.awvalid = '1' and axi_mem_in.awready = '0') ->
    --                   next (axi_mem_out.awvalid = '1');

    -- AXI4 VALID stability: Once wvalid asserted, must stay high until wready
    -- psl assert always (axi_mem_out.wvalid = '1' and axi_mem_in.wready = '0') ->
    --                   next (axi_mem_out.wvalid = '1');

    -- AXI4 data stability: wdata must not change while wvalid='1' and wready='0'
    -- psl assert always (axi_mem_out.wvalid = '1' and axi_mem_in.wready = '0') ->
    --                   next (axi_mem_out.wdata = prev(axi_mem_out.wdata));

    -- AXI4 data stability: wstrb must not change while wvalid='1' and wready='0'
    -- psl assert always (axi_mem_out.wvalid = '1' and axi_mem_in.wready = '0') ->
    --                   next (axi_mem_out.wstrb = prev(axi_mem_out.wstrb));

    -- AXI4 single-beat: wlast must always be '1' (Phase 0, no bursts)
    -- psl assert always (axi_mem_out.wvalid = '1') -> (axi_mem_out.wlast = '1');

    -- AXI4 single-beat: arlen must always be AXI4_LEN_1 (Phase 0, no bursts)
    -- psl assert always (axi_mem_out.arvalid = '1') -> (axi_mem_out.arlen = AXI4_LEN_1);

    -- AXI4 single-beat: awlen must always be AXI4_LEN_1 (Phase 0, no bursts)
    -- psl assert always (axi_mem_out.awvalid = '1') -> (axi_mem_out.awlen = AXI4_LEN_1);

end architecture rtl;
