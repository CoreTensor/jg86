-- SPDX-FileCopyrightText: 2026 CoreTensor Inc.
-- SPDX-License-Identifier: CERN-OHL-S-2.0
--
-- jg86 CPU Type Definitions
-- VHDL-2008

library ieee;
use ieee.std_logic_1164.all;
use ieee.numeric_std.all;

package pkg_types is

    ---------------------------------------------------------------------------
    -- Basic Types
    ---------------------------------------------------------------------------
    subtype word_t is std_logic_vector(31 downto 0);
    subtype half_t is std_logic_vector(15 downto 0);
    subtype byte_t is std_logic_vector(7 downto 0);

    -- Register file address (8 GPRs)
    subtype reg_addr_t is std_logic_vector(2 downto 0);

    -- Microcode address (2048 entries)
    subtype ucode_addr_t is std_logic_vector(10 downto 0);

    -- Microinstruction (64-bit horizontal)
    subtype uinstr_t is std_logic_vector(47 downto 0);

    ---------------------------------------------------------------------------
    -- Register Select Constants (matches x86 encoding)
    ---------------------------------------------------------------------------
    constant REG_EAX : reg_addr_t := "000";
    constant REG_ECX : reg_addr_t := "001";
    constant REG_EDX : reg_addr_t := "010";
    constant REG_EBX : reg_addr_t := "011";
    constant REG_ESP : reg_addr_t := "100";
    constant REG_EBP : reg_addr_t := "101";
    constant REG_ESI : reg_addr_t := "110";
    constant REG_EDI : reg_addr_t := "111";

    ---------------------------------------------------------------------------
    -- Segment Register Types
    ---------------------------------------------------------------------------
    -- Segment register address (6 segments: ES, CS, SS, DS, FS, GS)
    subtype seg_addr_t is std_logic_vector(2 downto 0);

    -- Segment register constants
    constant SEG_ES : seg_addr_t := "000";
    constant SEG_CS : seg_addr_t := "001";
    constant SEG_SS : seg_addr_t := "010";
    constant SEG_DS : seg_addr_t := "011";
    constant SEG_FS : seg_addr_t := "100";
    constant SEG_GS : seg_addr_t := "101";
    constant SEG_NONE : seg_addr_t := "111";  -- No segment override

    -- Segment descriptor record (hidden part of segment register)
    -- Matches x86 segment descriptor cache exactly
    type seg_desc_t is record
        selector : std_logic_vector(15 downto 0);  -- Visible selector
        base     : std_logic_vector(31 downto 0);  -- Segment base address
        seg_limit: std_logic_vector(19 downto 0);  -- Segment limit
        rights   : std_logic_vector(7 downto 0);   -- Access rights (type, DPL, P)
        flags    : std_logic_vector(3 downto 0);   -- Flags: G, D/B, L, AVL
    end record seg_desc_t;

    -- Segment descriptor flags bit positions (within flags field)
    constant SEG_FLAG_AVL : natural := 0;  -- Available for system software
    constant SEG_FLAG_L   : natural := 1;  -- 64-bit code segment (0 for 32-bit)
    constant SEG_FLAG_DB  : natural := 2;  -- D/B: Default operation size (0=16-bit, 1=32-bit)
    constant SEG_FLAG_G   : natural := 3;  -- Granularity (0=byte, 1=4KB page)

    -- Access rights byte bit positions (within rights field)
    constant SEG_RIGHTS_A   : natural := 0;  -- Accessed bit
    constant SEG_RIGHTS_RW  : natural := 1;  -- Read/Write (data) or Readable (code)
    constant SEG_RIGHTS_EC  : natural := 2;  -- Expand-down (data) or Conforming (code)
    constant SEG_RIGHTS_EXE : natural := 3;  -- Executable (0=data, 1=code)
    constant SEG_RIGHTS_S   : natural := 4;  -- Descriptor type (0=system, 1=code/data)
    constant SEG_RIGHTS_DPL_LO : natural := 5;  -- DPL low bit
    constant SEG_RIGHTS_DPL_HI : natural := 6;  -- DPL high bit
    constant SEG_RIGHTS_P   : natural := 7;  -- Present bit

    -- System segment types (S=0)
    constant SYS_TYPE_TSS16_AVAIL : std_logic_vector(3 downto 0) := "0001";  -- 16-bit TSS (Available)
    constant SYS_TYPE_LDT         : std_logic_vector(3 downto 0) := "0010";  -- LDT
    constant SYS_TYPE_TSS16_BUSY  : std_logic_vector(3 downto 0) := "0011";  -- 16-bit TSS (Busy)
    constant SYS_TYPE_CALL_GATE16 : std_logic_vector(3 downto 0) := "0100";  -- Call Gate (16-bit)
    constant SYS_TYPE_TASK_GATE   : std_logic_vector(3 downto 0) := "0101";  -- Task Gate
    constant SYS_TYPE_INT_GATE16  : std_logic_vector(3 downto 0) := "0110";  -- Interrupt Gate (16-bit)
    constant SYS_TYPE_TRAP_GATE16 : std_logic_vector(3 downto 0) := "0111";  -- Trap Gate (16-bit)
    constant SYS_TYPE_TSS32_AVAIL : std_logic_vector(3 downto 0) := "1001";  -- 32-bit TSS (Available)
    constant SYS_TYPE_TSS32_BUSY  : std_logic_vector(3 downto 0) := "1011";  -- 32-bit TSS (Busy)
    constant SYS_TYPE_CALL_GATE32 : std_logic_vector(3 downto 0) := "1100";  -- Call Gate (32-bit)
    constant SYS_TYPE_INT_GATE32  : std_logic_vector(3 downto 0) := "1110";  -- Interrupt Gate (32-bit)
    constant SYS_TYPE_TRAP_GATE32 : std_logic_vector(3 downto 0) := "1111";  -- Trap Gate (32-bit)

    ---------------------------------------------------------------------------
    -- Descriptor High-Dword Bit Positions (for grp6_r.desc_hi access)
    ---------------------------------------------------------------------------
    -- Bits relative to the high dword of a GDT/LDT descriptor:
    --   [7:0]   = Base[23:16]
    --   [11:8]  = Type field
    --   [12]    = S (descriptor type: 1=code/data, 0=system)
    --   [14:13] = DPL
    --   [15]    = Present
    --   [19:16] = Limit[19:16]
    --   [23:20] = Flags (AVL, L, D/B, G)
    --   [31:24] = Base[31:24]
    constant DESC_HI_TYPE_LO  : natural := 8;
    constant DESC_HI_TYPE_HI  : natural := 11;
    constant DESC_HI_S        : natural := 12;   -- S=1 code/data, S=0 system
    constant DESC_HI_DPL_LO   : natural := 13;
    constant DESC_HI_DPL_HI   : natural := 14;
    constant DESC_HI_P        : natural := 15;   -- Present bit
    constant DESC_HI_LIMIT_LO : natural := 16;
    constant DESC_HI_LIMIT_HI : natural := 19;
    constant DESC_HI_FLAGS_LO : natural := 20;
    constant DESC_HI_FLAGS_HI : natural := 23;

    ---------------------------------------------------------------------------
    -- SYSENTER/SYSEXIT Descriptor Presets
    ---------------------------------------------------------------------------
    constant SYSENTER_CS_RIGHTS : std_logic_vector(7 downto 0) := x"9B";  -- P=1,DPL=0,S=1,Code+R+A
    constant SYSENTER_CS_FLAGS  : std_logic_vector(3 downto 0) := x"C";   -- G=1,D=1 (32-bit,4K)
    constant SYSEXIT_CS_RIGHTS  : std_logic_vector(7 downto 0) := x"FB";  -- P=1,DPL=3,S=1,Code+R+A

    -- Default segment descriptor (real mode, base=0, limit=64K, D=0 for 16-bit)
    -- Used for DS, ES, FS, GS, SS on reset
    constant SEG_DESC_RESET : seg_desc_t := (
        selector  => x"0000",
        base      => x"00000000",
        seg_limit => x"FFFFF",  -- 1MB in real mode with 64K segments
        rights    => x"93",     -- Present, DPL=0, data/code, read/write
        flags     => "0000"     -- G=0, D/B=0 (16-bit), L=0, AVL=0
    );

    -- CS reset descriptor (real mode, special high base for reset vector)
    -- Intel spec: CS.base = 0xFFFF0000 on reset, selector = 0xF000
    -- Combined with EIP = 0xFFF0, gives linear address 0xFFFFFFF0
    constant SEG_DESC_CS_RESET : seg_desc_t := (
        selector  => x"F000",       -- Real mode CS selector
        base      => x"FFFF0000",   -- High segment base for reset vector
        seg_limit => x"FFFFF",      -- 1MB limit
        rights    => x"9B",         -- Present, DPL=0, code, execute/read
        flags     => "0000"         -- G=0, D/B=0 (16-bit), L=0, AVL=0
    );

    -- Reset EIP value (offset within CS for reset vector)
    constant EIP_RESET : word_t := x"0000FFF0";

    ---------------------------------------------------------------------------
    -- 32-bit TSS Field Offsets
    ---------------------------------------------------------------------------
    -- These offsets are used to read/write TSS fields from memory
    -- TSS base is stored in TR descriptor; fields are accessed via TR_base + offset
    constant TSS_BACKLINK  : natural := 0;   -- Previous task link (16-bit)
    constant TSS_ESP0      : natural := 4;   -- Ring 0 ESP
    constant TSS_SS0       : natural := 8;   -- Ring 0 SS (16-bit, high word reserved)
    constant TSS_ESP1      : natural := 12;  -- Ring 1 ESP
    constant TSS_SS1       : natural := 16;  -- Ring 1 SS
    constant TSS_ESP2      : natural := 20;  -- Ring 2 ESP
    constant TSS_SS2       : natural := 24;  -- Ring 2 SS
    constant TSS_CR3       : natural := 28;  -- CR3 (PDBR) for task switch
    constant TSS_EIP       : natural := 32;  -- Saved EIP
    constant TSS_EFLAGS    : natural := 36;  -- Saved EFLAGS
    constant TSS_EAX       : natural := 40;  -- Saved EAX
    constant TSS_ECX       : natural := 44;  -- Saved ECX
    constant TSS_EDX       : natural := 48;  -- Saved EDX
    constant TSS_EBX       : natural := 52;  -- Saved EBX
    constant TSS_ESP       : natural := 56;  -- Saved ESP
    constant TSS_EBP       : natural := 60;  -- Saved EBP
    constant TSS_ESI       : natural := 64;  -- Saved ESI
    constant TSS_EDI       : natural := 68;  -- Saved EDI
    constant TSS_ES        : natural := 72;  -- Saved ES (16-bit)
    constant TSS_CS        : natural := 76;  -- Saved CS (16-bit)
    constant TSS_SS        : natural := 80;  -- Saved SS (16-bit)
    constant TSS_DS        : natural := 84;  -- Saved DS (16-bit)
    constant TSS_FS        : natural := 88;  -- Saved FS (16-bit)
    constant TSS_GS        : natural := 92;  -- Saved GS (16-bit)
    constant TSS_LDT_SEL   : natural := 96;  -- LDT selector (16-bit)
    constant TSS_T_FLAG    : natural := 100; -- T flag (bit 0 = debug trap on task switch)
    constant TSS_IOMAP_BASE: natural := 102; -- I/O map base address (16-bit)
    constant TSS_MIN_LIMIT : natural := 103; -- Minimum valid TSS limit

    ---------------------------------------------------------------------------
    -- Control Register Types (CR0, CR2, CR3, CR4)
    ---------------------------------------------------------------------------

    -- CR0 bit positions
    constant CR0_PE : natural := 0;    -- Protected Mode Enable
    constant CR0_MP : natural := 1;    -- Monitor Coprocessor
    constant CR0_EM : natural := 2;    -- Emulation
    constant CR0_TS : natural := 3;    -- Task Switched
    constant CR0_ET : natural := 4;    -- Extension Type (always 1 on i486+)
    constant CR0_NE : natural := 5;    -- Numeric Error
    constant CR0_WP : natural := 16;   -- Write Protect
    constant CR0_AM : natural := 18;   -- Alignment Mask
    constant CR0_NW : natural := 29;   -- Not Write-Through
    constant CR0_CD : natural := 30;   -- Cache Disable
    constant CR0_PG : natural := 31;   -- Paging Enable

    -- CR0 reset value (real mode, paging off)
    constant CR0_RESET : word_t := x"60000010";  -- CD=1, NW=1, ET=1 (486+)

    -- CR0 reserved mask (bits that must be 0)
    -- Bits 6-15, 17, 19-28 are reserved
    constant CR0_RESERVED_MASK : word_t := x"1FFAFFC0";

    -- CR3 bit positions
    constant CR3_PWT : natural := 3;   -- Page Write-Through
    constant CR3_PCD : natural := 4;   -- Page Cache Disable

    -- CR3 reserved mask (bits 0-2, 5-11 must be 0)
    constant CR3_RESERVED_MASK : word_t := x"00000FE7";

    -- CR4 bit positions
    constant CR4_VME : natural := 0;   -- Virtual 8086 Mode Extensions
    constant CR4_PVI : natural := 1;   -- Protected Virtual Interrupts
    constant CR4_TSD : natural := 2;   -- Time Stamp Disable
    constant CR4_DE  : natural := 3;   -- Debugging Extensions
    constant CR4_PSE : natural := 4;   -- Page Size Extensions (4MB pages)
    constant CR4_PAE : natural := 5;   -- Physical Address Extension
    constant CR4_MCE : natural := 6;   -- Machine Check Enable
    constant CR4_PGE : natural := 7;   -- Page Global Enable

    -- CR4 reset value
    constant CR4_RESET : word_t := x"00000000";

    -- CR4 reserved mask (bits 8-31 must be 0 on i686)
    constant CR4_RESERVED_MASK : word_t := x"FFFFFF00";

    -- Control register address (for MOV CRn)
    subtype cr_addr_t is std_logic_vector(2 downto 0);
    constant CR_0 : cr_addr_t := "000";
    constant CR_2 : cr_addr_t := "010";
    constant CR_3 : cr_addr_t := "011";
    constant CR_4 : cr_addr_t := "100";

    ---------------------------------------------------------------------------
    -- Debug Register Types (DR0-DR7)
    ---------------------------------------------------------------------------
    -- Debug register address (for MOV DRn)
    subtype dr_addr_t is std_logic_vector(2 downto 0);
    constant DR_0 : dr_addr_t := "000";
    constant DR_1 : dr_addr_t := "001";
    constant DR_2 : dr_addr_t := "010";
    constant DR_3 : dr_addr_t := "011";
    constant DR_6 : dr_addr_t := "110";  -- DR4 aliases to DR6 if CR4.DE=0
    constant DR_7 : dr_addr_t := "111";  -- DR5 aliases to DR7 if CR4.DE=0

    -- DR7 bit fields (Debug Control Register)
    constant DR7_L0 : natural := 0;   -- Local enable DR0
    constant DR7_G0 : natural := 1;   -- Global enable DR0
    constant DR7_L1 : natural := 2;   -- Local enable DR1
    constant DR7_G1 : natural := 3;   -- Global enable DR1
    constant DR7_L2 : natural := 4;   -- Local enable DR2
    constant DR7_G2 : natural := 5;   -- Global enable DR2
    constant DR7_L3 : natural := 6;   -- Local enable DR3
    constant DR7_G3 : natural := 7;   -- Global enable DR3
    constant DR7_LE : natural := 8;   -- Local exact (obsolete)
    constant DR7_GE : natural := 9;   -- Global exact (obsolete)
    constant DR7_GD : natural := 13;  -- General detect (debug reg protection)
    -- Bits 16-17: R/W0, 18-19: LEN0, 20-21: R/W1, 22-23: LEN1, etc.

    -- DR6 bit fields (Debug Status Register)
    constant DR6_B0 : natural := 0;   -- Breakpoint 0 hit
    constant DR6_B1 : natural := 1;   -- Breakpoint 1 hit
    constant DR6_B2 : natural := 2;   -- Breakpoint 2 hit
    constant DR6_B3 : natural := 3;   -- Breakpoint 3 hit
    constant DR6_BD : natural := 13;  -- Debug register access detected
    constant DR6_BS : natural := 14;  -- Single step
    constant DR6_BT : natural := 15;  -- Task switch

    -- DR6 reset value (reserved bits = 1, status bits = 0)
    constant DR6_RESET : word_t := x"FFFF0FF0";

    -- DR7 reset value (all enables off, reserved bit 10 = 1)
    constant DR7_RESET : word_t := x"00000400";

    ---------------------------------------------------------------------------
    -- Exception Codes
    ---------------------------------------------------------------------------
    constant EXC_DE : natural := 0;    -- Divide Error
    constant EXC_DB : natural := 1;    -- Debug
    constant EXC_NMI: natural := 2;    -- NMI
    constant EXC_BP : natural := 3;    -- Breakpoint
    constant EXC_OF : natural := 4;    -- Overflow
    constant EXC_BR : natural := 5;    -- BOUND Range Exceeded
    constant EXC_UD : natural := 6;    -- Invalid Opcode
    constant EXC_NM : natural := 7;    -- Device Not Available
    constant EXC_DF : natural := 8;    -- Double Fault
    constant EXC_TS : natural := 10;   -- Invalid TSS
    constant EXC_NP : natural := 11;   -- Segment Not Present
    constant EXC_SS : natural := 12;   -- Stack-Segment Fault
    constant EXC_GP : natural := 13;   -- General Protection
    constant EXC_PF : natural := 14;   -- Page Fault
    constant EXC_MF : natural := 16;   -- x87 FPU Error

    ---------------------------------------------------------------------------
    -- Exception Info Record (for microcode-driven exception delivery)
    ---------------------------------------------------------------------------
    type exception_info_t is record
        valid      : std_logic;                       -- Exception pending
        vector     : std_logic_vector(7 downto 0);    -- Exception vector (0-255)
        error_code : word_t;                          -- Error code (if has_error)
        has_error  : std_logic;                       -- Has error code
        fault_addr : word_t;                          -- Fault address (CR2 for #PF)
    end record exception_info_t;

    -- Default exception info (no exception)
    constant EXCEPTION_INFO_NONE : exception_info_t := (
        valid      => '0',
        vector     => (others => '0'),
        error_code => (others => '0'),
        has_error  => '0',
        fault_addr => (others => '0')
    );

    ---------------------------------------------------------------------------
    -- Exception Priority Levels (lower = higher priority)
    ---------------------------------------------------------------------------
    constant EXC_PRIORITY_DF  : natural := 0;   -- Double Fault (highest)
    constant EXC_PRIORITY_PF  : natural := 1;   -- Page Fault
    constant EXC_PRIORITY_GP  : natural := 2;   -- General Protection
    constant EXC_PRIORITY_SS  : natural := 3;   -- Stack Segment Fault
    constant EXC_PRIORITY_NP  : natural := 4;   -- Segment Not Present
    constant EXC_PRIORITY_TS  : natural := 5;   -- Invalid TSS
    constant EXC_PRIORITY_UD  : natural := 6;   -- Invalid Opcode
    constant EXC_PRIORITY_DE  : natural := 7;   -- Divide Error (lowest)

    ---------------------------------------------------------------------------
    -- Microcode Special Operations (5-bit encoding)
    ---------------------------------------------------------------------------
    -- These extend the microcode format for loop and exception operations
    -- Low range (00001-00111): Loop/string/FPU operations
    constant UCODE_SPECIAL_NONE     : std_logic_vector(4 downto 0) := "00000";  -- Normal
    constant UCODE_SPECIAL_LOAD_CNT : std_logic_vector(4 downto 0) := "00001";  -- ucnt <= IMM[7:0]
    constant UCODE_SPECIAL_DEC_CNT  : std_logic_vector(4 downto 0) := "00010";  -- ucnt--
    constant UCODE_SPECIAL_DEC_ECX  : std_logic_vector(4 downto 0) := "00011";  -- ECX--
    constant UCODE_SPECIAL_ADDR_INC4: std_logic_vector(4 downto 0) := "00111";  -- eff_addr += 4
    -- Mid range (01000-01111): Exception handling operations
    constant UCODE_SPECIAL_IDT_READ : std_logic_vector(4 downto 0) := "01000";  -- Read IDT entry
    constant UCODE_SPECIAL_TSS_READ : std_logic_vector(4 downto 0) := "01001";  -- Read TSS field
    constant UCODE_SPECIAL_PUSH_WORD: std_logic_vector(4 downto 0) := "01010";  -- Push to stack
    constant UCODE_SPECIAL_CLR_IF   : std_logic_vector(4 downto 0) := "01011";  -- Clear EFLAGS.IF
    constant UCODE_SPECIAL_LOAD_SEG : std_logic_vector(4 downto 0) := "01100";  -- Load CS from selector
    constant UCODE_SPECIAL_BR_MODE  : std_logic_vector(4 downto 0) := "01101";  -- Branch based on cpu_mode
    constant UCODE_SPECIAL_BR_CPL   : std_logic_vector(4 downto 0) := "01110";  -- Branch based on privilege
    constant UCODE_SPECIAL_END_EXC  : std_logic_vector(4 downto 0) := "01111";  -- End exception handler
    -- High range (10000+): Descriptor table and temp register operations
    constant UCODE_SPECIAL_LATCH_T0  : std_logic_vector(4 downto 0) := "10000";  -- t0_r <= mem_data_r
    constant UCODE_SPECIAL_LGDT      : std_logic_vector(4 downto 0) := "10001";  -- Write GDTR from temps
    constant UCODE_SPECIAL_LIDT      : std_logic_vector(4 downto 0) := "10010";  -- Write IDTR from temps
    constant UCODE_SPECIAL_LATCH_T1  : std_logic_vector(4 downto 0) := "10011";  -- t1_r <= mem_data_r
    constant UCODE_SPECIAL_GDT_ADDR  : std_logic_vector(4 downto 0) := "10100";  -- eff_addr <= gdtr_base + (selector[15:3] << 3)
    constant UCODE_SPECIAL_DESC_COMMIT: std_logic_vector(4 downto 0) := "10101"; -- Commit descriptor to CS (with EIP/flush)
    constant UCODE_SPECIAL_LOAD_SEL_T0: std_logic_vector(4 downto 0) := "10110"; -- t0_r <= GPR[modrm_rm] (selector for segment load)
    constant UCODE_SPECIAL_DATA_SEG_COMMIT: std_logic_vector(4 downto 0) := "10111"; -- Commit descriptor to data segment (no EIP/flush)

    ---------------------------------------------------------------------------
    -- Exception Microcode ROM Addresses
    ---------------------------------------------------------------------------
    -- Exception vectors map to ROM 0x600 + (vector << 4)
    -- Each exception gets 16 microcode entries
    constant UCODE_EXC_BASE   : natural := 16#600#;
    constant UCODE_EXC_STRIDE : natural := 16;  -- 16 entries per vector

    -- Common subroutines at 0x700+
    constant UCODE_REAL_MODE_IVT    : natural := 16#700#;  -- Real mode IVT handler
    constant UCODE_PM_STACK_SWITCH  : natural := 16#720#;  -- Stack switch sequence
    constant UCODE_PM_PUSH_FRAME    : natural := 16#730#;  -- Push exception frame

    ---------------------------------------------------------------------------
    -- IDT Gate Types (bits 3:0 of type field in descriptor)
    ---------------------------------------------------------------------------
    constant GATE_TYPE_TASK      : std_logic_vector(3 downto 0) := "0101";  -- Task gate
    constant GATE_TYPE_INT16     : std_logic_vector(3 downto 0) := "0110";  -- 16-bit int gate
    constant GATE_TYPE_TRAP16    : std_logic_vector(3 downto 0) := "0111";  -- 16-bit trap gate
    constant GATE_TYPE_INT32     : std_logic_vector(3 downto 0) := "1110";  -- 32-bit int gate
    constant GATE_TYPE_TRAP32    : std_logic_vector(3 downto 0) := "1111";  -- 32-bit trap gate

    ---------------------------------------------------------------------------
    -- EFLAGS Bit Positions
    ---------------------------------------------------------------------------
    constant FLAG_CF : natural := 0;   -- Carry Flag
    constant FLAG_PF : natural := 2;   -- Parity Flag
    constant FLAG_AF : natural := 4;   -- Auxiliary Carry Flag
    constant FLAG_ZF : natural := 6;   -- Zero Flag
    constant FLAG_SF : natural := 7;   -- Sign Flag
    constant FLAG_TF : natural := 8;   -- Trap Flag
    constant FLAG_IF : natural := 9;   -- Interrupt Enable Flag
    constant FLAG_DF : natural := 10;  -- Direction Flag
    constant FLAG_OF : natural := 11;  -- Overflow Flag
    constant FLAG_IOPL_LO : natural := 12;  -- I/O Privilege Level (low bit)
    constant FLAG_IOPL_HI : natural := 13;  -- I/O Privilege Level (high bit)
    constant FLAG_NT : natural := 14;  -- Nested Task Flag
    constant FLAG_RF : natural := 16;  -- Resume Flag
    constant FLAG_VM : natural := 17;  -- Virtual 8086 Mode

    -- EFLAGS reset value (reserved bit 1 always set)
    constant EFLAGS_RESET : word_t := x"00000002";

    -- EFLAGS bit masks (for word-width operations)
    constant EFLAGS_CF_MASK : word_t := x"00000001";  -- Bit 0
    constant EFLAGS_IF_MASK : word_t := x"00000200";  -- Bit 9
    constant EFLAGS_DF_MASK : word_t := x"00000400";  -- Bit 10
    constant EFLAGS_VM_RF_MASK : word_t := x"00030000";  -- Bits 16-17 (VM and RF)

    -- EFLAGS clear masks (AND-masks for clearing specific bits)
    constant EFLAGS_CLEAR_IF_VM : word_t := x"FFFDFDFF";  -- Clear IF(9) and VM(17)
    constant EFLAGS_CLEAR_IF_TF : word_t := x"FFFFFCFF";  -- Clear IF(9) and TF(8)
    constant EFLAGS_CLEAR_TF    : word_t := x"FFFFFEFF";  -- Clear TF(8) only

    -- FPU Sequencer Entry Points (microcode ROM addresses)
    constant FPU_SEQ_FSIN     : std_logic_vector(7 downto 0) := x"00";
    constant FPU_SEQ_FCOS     : std_logic_vector(7 downto 0) := x"30";
    constant FPU_SEQ_FSINCOS  : std_logic_vector(7 downto 0) := x"60";
    constant FPU_SEQ_FPTAN    : std_logic_vector(7 downto 0) := x"80";
    constant FPU_SEQ_FPATAN   : std_logic_vector(7 downto 0) := x"A0";
    constant FPU_SEQ_F2XM1    : std_logic_vector(7 downto 0) := x"B8";
    constant FPU_SEQ_FYL2X    : std_logic_vector(7 downto 0) := x"C8";
    constant FPU_SEQ_FYL2XP1  : std_logic_vector(7 downto 0) := x"D8";
    constant FPU_SEQ_FSCALE   : std_logic_vector(7 downto 0) := x"DC";
    constant FPU_SEQ_FPREM    : std_logic_vector(7 downto 0) := x"E4";
    constant FPU_SEQ_FPREM1   : std_logic_vector(7 downto 0) := x"EE";
    constant FPU_SEQ_FXTRACT  : std_logic_vector(7 downto 0) := x"F8";

    ---------------------------------------------------------------------------
    -- CPU States
    ---------------------------------------------------------------------------
    type cpu_state_t is (
        ST_RESET,       -- Reset state
        ST_FETCH,       -- Fetch instruction from memory
        ST_DECODE,      -- Decode opcode, fetch microcode
        ST_EXECUTE,     -- Execute microinstruction
        ST_MEMORY,      -- Memory access (load/store)
        ST_WRITEBACK,   -- Write results to registers
        ST_HALT         -- CPU halted
    );

    ---------------------------------------------------------------------------
    -- ALU Operations
    ---------------------------------------------------------------------------
    type alu_op_t is (
        ALU_NOP,        -- No operation (pass A)
        ALU_ADD,        -- A + B
        ALU_ADC,        -- A + B + CF
        ALU_SUB,        -- A - B
        ALU_SBB,        -- A - B - CF
        ALU_AND,        -- A AND B
        ALU_OR,         -- A OR B
        ALU_XOR,        -- A XOR B
        ALU_NOT,        -- NOT A
        ALU_NEG,        -- -A (two's complement)
        ALU_INC,        -- A + 1
        ALU_DEC,        -- A - 1
        ALU_SHL,        -- Shift left logical
        ALU_SHR,        -- Shift right logical
        ALU_SAR,        -- Shift right arithmetic
        ALU_ROL,        -- Rotate left
        ALU_ROR,        -- Rotate right
        ALU_RCL,        -- Rotate left through carry
        ALU_RCR,        -- Rotate right through carry
        ALU_CMP,        -- Compare (SUB without writeback)
        ALU_TEST,       -- Test (AND without writeback)
        ALU_MUL,        -- Unsigned multiply (result_hi:result = A * B)
        ALU_IMUL,       -- Signed multiply (result_hi:result = A * B)
        ALU_DIV,        -- Unsigned divide ((dividend_hi:A) / B, result=quotient, result_hi=remainder)
        ALU_IDIV,       -- Signed divide ((dividend_hi:A) / B, result=quotient, result_hi=remainder)
        ALU_SHLD,       -- Shift Left Double (shift dividend_hi bits into A from left)
        ALU_SHRD,       -- Shift Right Double (shift dividend_hi bits into A from right)
        ALU_BSF,        -- Bit Scan Forward (count trailing zeros)
        ALU_BSR,        -- Bit Scan Reverse (31 - count leading zeros)
        ALU_BSWAP,      -- Byte swap (reverse byte order of 32-bit register)
        ALU_CBW,        -- Sign-extend: AL→AX (16-bit) or AX→EAX (32-bit)
        ALU_CWD         -- Sign-extend to DX:AX or EDX:EAX (result_hi = sign bits)
    );

    -- Encode ALU op to 5 bits for microcode
    function alu_op_encode(op : alu_op_t) return std_logic_vector;
    function alu_op_decode(code : std_logic_vector(4 downto 0)) return alu_op_t;

    ---------------------------------------------------------------------------
    -- Microinstruction Field Positions (48-bit compressed format)
    ---------------------------------------------------------------------------
    -- [47:43] ALU operation (5 bits)
    -- [42:40] Source A register (3 bits)
    -- [39:37] Source B register (3 bits)
    -- [36:34] Destination register (3 bits)
    -- [33]    Write enable for destination
    -- [32]    Use immediate as source B
    -- [31]    Memory read
    -- [30]    Memory write
    -- [29]    Update flags
    -- [28:25] Branch type (4 bits: merged BRANCH + BR_COND)
    -- [24]    End of instruction (advance to next x86 instr)
    -- [23:13] Next microcode address (11 bits, for micro-branches)
    -- [12:8]  SPECIAL_OP (5 bits) - Microcode-specific operations
    -- [7:6]   RESULT_SEL (2 bits) - Result source for writeback
    -- [5]     CONTINUE (advance to next micro-op in sequence)
    -- [4:0]   Reserved (5 bits)
    --
    -- Removed fields (dead code):
    -- - IMM (16 bits): sequencer provides imm32_r
    -- - MEM_SZ (2 bits): op_typ determines size
    -- - SRC_C (3 bits): shld_src_r handles this

    constant UINSTR_ALU_OP_HI   : natural := 47;
    constant UINSTR_ALU_OP_LO   : natural := 43;
    constant UINSTR_SRC_A_HI    : natural := 42;
    constant UINSTR_SRC_A_LO    : natural := 40;
    constant UINSTR_SRC_B_HI    : natural := 39;
    constant UINSTR_SRC_B_LO    : natural := 37;
    constant UINSTR_DST_HI      : natural := 36;
    constant UINSTR_DST_LO      : natural := 34;
    constant UINSTR_DST_WE      : natural := 33;
    constant UINSTR_USE_IMM     : natural := 32;
    constant UINSTR_MEM_RD      : natural := 31;
    constant UINSTR_MEM_WR      : natural := 30;
    constant UINSTR_UPD_FLAGS   : natural := 29;
    constant UINSTR_END_INSTR   : natural := 24;
    constant UINSTR_NEXT_UA_HI  : natural := 23;
    constant UINSTR_NEXT_UA_LO  : natural := 13;
    -- [12:8] SPECIAL_OP (5 bits) - Microcode-specific operations
    constant UINSTR_SPECIAL_HI  : natural := 12;
    constant UINSTR_SPECIAL_LO  : natural := 8;
    -- [7:6] RESULT_SEL (2 bits) - Result source for writeback
    constant UINSTR_RESULT_SEL_HI : natural := 7;
    constant UINSTR_RESULT_SEL_LO : natural := 6;
    -- [5] CONTINUE - continue to next micro-op (multi-uop sequences)
    constant UINSTR_CONTINUE : natural := 5;
    -- [4:0] Reserved

    ---------------------------------------------------------------------------
    -- Result Source Selection (for microcode-driven writeback)
    ---------------------------------------------------------------------------
    constant RESULT_ALU  : std_logic_vector(1 downto 0) := "00";  -- alu_result
    constant RESULT_MEM  : std_logic_vector(1 downto 0) := "01";  -- mem_data_r
    constant RESULT_IMM  : std_logic_vector(1 downto 0) := "10";  -- imm32_r
    constant RESULT_ADDR : std_logic_vector(1 downto 0) := "11";  -- eff_addr (LEA)

    ---------------------------------------------------------------------------
    -- Memory Sizes
    ---------------------------------------------------------------------------
    constant MEM_SZ_BYTE  : std_logic_vector(1 downto 0) := "00";
    constant MEM_SZ_WORD  : std_logic_vector(1 downto 0) := "01";
    constant MEM_SZ_DWORD : std_logic_vector(1 downto 0) := "10";

    ---------------------------------------------------------------------------
    -- CPUID Leaf Responses
    ---------------------------------------------------------------------------
    -- CPUID Leaf 0: Maximum leaf + vendor string
    -- Vendor string: "Genu" "ineO" "SSJG" = "GenuineOSSJG" (12 chars)
    constant CPUID_MAX_LEAF   : word_t := x"00000001";  -- Max supported leaf
    constant CPUID_VENDOR_EBX : word_t := x"756E6547";  -- "Genu" (little-endian)
    constant CPUID_VENDOR_EDX : word_t := x"4F656E69";  -- "ineO" (little-endian)
    constant CPUID_VENDOR_ECX : word_t := x"474A5353";  -- "SSJG" (little-endian)

    -- CPUID Leaf 1: Family/Model/Stepping + Feature flags
    -- Family 6, Model 0, Stepping 1 = 0x0601 signature
    constant CPUID_VERSION    : word_t := x"00000601";  -- Family 6, Model 0, Step 1
    constant CPUID_BRAND_IDX  : word_t := x"00000000";  -- EBX: no brand index

    -- CPUID Leaf 1 EDX Feature Bit Definitions
    constant CPUID_FEAT_FPU   : word_t := x"00000001";  -- Bit 0:  x87 FPU on-chip
    constant CPUID_FEAT_VME   : word_t := x"00000002";  -- Bit 1:  Virtual 8086 Mode Extensions
    constant CPUID_FEAT_DE    : word_t := x"00000004";  -- Bit 2:  Debugging Extensions
    constant CPUID_FEAT_PSE   : word_t := x"00000008";  -- Bit 3:  Page Size Extension
    constant CPUID_FEAT_TSC   : word_t := x"00000010";  -- Bit 4:  Time Stamp Counter
    constant CPUID_FEAT_MSR   : word_t := x"00000020";  -- Bit 5:  Model Specific Registers
    constant CPUID_FEAT_PAE   : word_t := x"00000040";  -- Bit 6:  Physical Address Extension
    constant CPUID_FEAT_MCE   : word_t := x"00000080";  -- Bit 7:  Machine Check Exception
    constant CPUID_FEAT_CX8   : word_t := x"00000100";  -- Bit 8:  CMPXCHG8B instruction
    constant CPUID_FEAT_APIC  : word_t := x"00000200";  -- Bit 9:  On-chip APIC
    constant CPUID_FEAT_SEP   : word_t := x"00000800";  -- Bit 11: SYSENTER/SYSEXIT
    constant CPUID_FEAT_MTRR  : word_t := x"00001000";  -- Bit 12: Memory Type Range Registers
    constant CPUID_FEAT_PGE   : word_t := x"00002000";  -- Bit 13: Page Global Enable
    constant CPUID_FEAT_MCA   : word_t := x"00004000";  -- Bit 14: Machine Check Architecture
    constant CPUID_FEAT_CMOV  : word_t := x"00008000";  -- Bit 15: Conditional Move instructions
    constant CPUID_FEAT_PAT   : word_t := x"00010000";  -- Bit 16: Page Attribute Table
    constant CPUID_FEAT_PSE36 : word_t := x"00020000";  -- Bit 17: 36-bit Page Size Extension
    constant CPUID_FEAT_CLFSH : word_t := x"00080000";  -- Bit 19: CLFLUSH instruction
    constant CPUID_FEAT_MMX   : word_t := x"00800000";  -- Bit 23: MMX technology
    constant CPUID_FEAT_FXSR  : word_t := x"01000000";  -- Bit 24: FXSAVE/FXRSTOR
    constant CPUID_FEAT_SSE   : word_t := x"02000000";  -- Bit 25: SSE extensions
    constant CPUID_FEAT_SSE2  : word_t := x"04000000";  -- Bit 26: SSE2 extensions
    constant CPUID_FEAT_HTT   : word_t := x"10000000";  -- Bit 28: Hyper-Threading Technology

    -- jg86 CPU advertised features (EDX) - Pentium II baseline
    -- 0x0008B9FD = FPU, DE, PSE, TSC, MSR, PAE, MCE, CX8, SEP, MTRR, PGE, CMOV, CLFSH
    constant CPUID_FEATURES   : word_t := x"0008B9FD";

    -- CPUID Leaf 1 ECX Extended Feature Flags
    -- 0x00000000 = no extended features (Pentium II era)
    constant CPUID_EXT_FEAT   : word_t := x"00000000";

    ---------------------------------------------------------------------------
    -- Extended CPUID (0x80000000+)
    ---------------------------------------------------------------------------
    constant CPUID_EXT_MAX_LEAF : word_t := x"80000001";
    -- CPUID Extended Features (EDX) for leaf 0x80000001
    -- Bit 20: NX (No-Execute)
    constant CPUID_EXT_FEAT_NX  : word_t := x"00100000";
    constant CPUID_EXT_FEAT_EDX : word_t := CPUID_EXT_FEAT_NX;

    ---------------------------------------------------------------------------
    -- MSR Constants
    ---------------------------------------------------------------------------
    constant MSR_EFER : word_t := x"C0000080";  -- IA32_EFER
    constant EFER_NXE : natural := 11;          -- NX Enable bit

    ---------------------------------------------------------------------------
    -- x87 FPU Types
    ---------------------------------------------------------------------------
    -- 80-bit extended precision register
    subtype fpu_reg_t is std_logic_vector(79 downto 0);

    -- FPU Control Word (CW) - 16 bits
    -- Bits 11:10 = RC (rounding control)
    -- Bits 9:8 = PC (precision control)
    -- Bits 5:0 = Exception masks (IM, DM, ZM, OM, UM, PM)
    subtype fpu_cw_t is std_logic_vector(15 downto 0);
    constant FPU_CW_RESET : fpu_cw_t := x"037F";  -- All exceptions masked, round-nearest, 64-bit

    -- FPU Control Word bit positions
    constant FPU_CW_IM : natural := 0;   -- Invalid operation mask
    constant FPU_CW_DM : natural := 1;   -- Denormalized operand mask
    constant FPU_CW_ZM : natural := 2;   -- Zero divide mask
    constant FPU_CW_OM : natural := 3;   -- Overflow mask
    constant FPU_CW_UM : natural := 4;   -- Underflow mask
    constant FPU_CW_PM : natural := 5;   -- Precision mask
    constant FPU_CW_PC_LO : natural := 8;   -- Precision control low bit
    constant FPU_CW_PC_HI : natural := 9;   -- Precision control high bit
    constant FPU_CW_RC_LO : natural := 10;  -- Rounding control low bit
    constant FPU_CW_RC_HI : natural := 11;  -- Rounding control high bit
    constant FPU_CW_X  : natural := 12;  -- Infinity control (legacy, always 0)

    -- FPU Status Word (SW) - 16 bits
    -- Bits 15:14 = B, C3 (busy, condition code 3)
    -- Bits 13:11 = TOP (stack top pointer)
    -- Bits 10:8 = C2, C1, C0 (condition codes)
    -- Bit 7 = ES (error summary)
    -- Bit 6 = SF (stack fault)
    -- Bits 5:0 = Exception flags (IE, DE, ZE, OE, UE, PE)
    subtype fpu_sw_t is std_logic_vector(15 downto 0);
    constant FPU_SW_RESET : fpu_sw_t := x"0000";

    -- FPU Status Word bit positions
    constant FPU_SW_IE : natural := 0;   -- Invalid operation exception
    constant FPU_SW_DE : natural := 1;   -- Denormalized operand exception
    constant FPU_SW_ZE : natural := 2;   -- Zero divide exception
    constant FPU_SW_OE : natural := 3;   -- Overflow exception
    constant FPU_SW_UE : natural := 4;   -- Underflow exception
    constant FPU_SW_PE : natural := 5;   -- Precision exception
    constant FPU_SW_SF : natural := 6;   -- Stack fault
    constant FPU_SW_ES : natural := 7;   -- Error summary
    constant FPU_SW_C0 : natural := 8;   -- Condition code 0
    constant FPU_SW_C1 : natural := 9;   -- Condition code 1
    constant FPU_SW_C2 : natural := 10;  -- Condition code 2
    constant FPU_SW_TOP_LO : natural := 11;  -- TOP low bit
    constant FPU_SW_TOP_HI : natural := 13;  -- TOP high bit
    constant FPU_SW_C3 : natural := 14;  -- Condition code 3
    constant FPU_SW_B  : natural := 15;  -- FPU busy

    -- FPU Tag Word (TW) - 16 bits (2 bits per register)
    -- 00 = Valid, 01 = Zero, 10 = Special (NaN, Inf, Denormal), 11 = Empty
    subtype fpu_tw_t is std_logic_vector(15 downto 0);
    constant FPU_TW_RESET : fpu_tw_t := x"FFFF";  -- All registers empty

    -- Tag values
    constant FPU_TAG_VALID   : std_logic_vector(1 downto 0) := "00";
    constant FPU_TAG_ZERO    : std_logic_vector(1 downto 0) := "01";
    constant FPU_TAG_SPECIAL : std_logic_vector(1 downto 0) := "10";
    constant FPU_TAG_EMPTY   : std_logic_vector(1 downto 0) := "11";

    -- 80-bit register reset value
    constant FPU_REG_RESET : fpu_reg_t := (others => '0');

    ---------------------------------------------------------------------------
    -- FPU Interface Records
    ---------------------------------------------------------------------------
    -- Command from executor to FPU
    type fpu_cmd_t is record
        -- Operation strobes
        init        : std_logic;                        -- FNINIT: reset FPU state

        -- Register access
        reg_rd_idx  : std_logic_vector(2 downto 0);     -- Register read index (0-7)
        reg_wr_en   : std_logic;                        -- Register write enable
        reg_wr_idx  : std_logic_vector(2 downto 0);     -- Register write index
        reg_wr_data : fpu_reg_t;                        -- Register write data (80-bit)

        -- TOP pointer
        top_wr_en   : std_logic;                        -- TOP write enable
        top_wr_data : std_logic_vector(2 downto 0);     -- TOP write data

        -- Control/Status/Tag words
        cw_wr_en    : std_logic;                        -- Control word write enable
        cw_wr_data  : fpu_cw_t;                         -- Control word write data
        sw_wr_en    : std_logic;                        -- Status word write enable
        sw_wr_data  : fpu_sw_t;                         -- Status word write data
        tw_wr_en    : std_logic;                        -- Tag word write enable
        tw_wr_data  : fpu_tw_t;                         -- Tag word write data
    end record fpu_cmd_t;

    -- Response from FPU to executor
    type fpu_resp_t is record
        -- Dedicated ST(0) and ST(1) outputs (always valid, no addressing needed)
        st0_data    : fpu_reg_t;                        -- ST(0) = regs[TOP]
        st1_data    : fpu_reg_t;                        -- ST(1) = regs[TOP+1]

        -- Indexed register read (for ST(i) where i comes from modrm)
        reg_rd_data : fpu_reg_t;                        -- regs[reg_rd_idx] (80-bit)

        -- TOP pointer
        top         : std_logic_vector(2 downto 0);     -- Current TOP value

        -- Control/Status/Tag words
        cw          : fpu_cw_t;                         -- Control word
        sw          : fpu_sw_t;                         -- Status word
        tw          : fpu_tw_t;                         -- Tag word

        -- Exception interface
        error       : std_logic;                        -- Unmasked exception pending
        accessed    : std_logic;                        -- FPU was accessed (for CR0.TS)
    end record fpu_resp_t;

    -- Reset constants
    constant FPU_CMD_RESET : fpu_cmd_t := (
        init        => '0',
        reg_rd_idx  => (others => '0'),
        reg_wr_en   => '0',
        reg_wr_idx  => (others => '0'),
        reg_wr_data => (others => '0'),
        top_wr_en   => '0',
        top_wr_data => (others => '0'),
        cw_wr_en    => '0',
        cw_wr_data  => (others => '0'),
        sw_wr_en    => '0',
        sw_wr_data  => (others => '0'),
        tw_wr_en    => '0',
        tw_wr_data  => (others => '0')
    );

    constant FPU_RESP_RESET : fpu_resp_t := (
        st0_data    => (others => '0'),
        st1_data    => (others => '0'),
        reg_rd_data => (others => '0'),
        top         => (others => '0'),
        cw          => FPU_CW_RESET,
        sw          => FPU_SW_RESET,
        tw          => FPU_TW_RESET,
        error       => '0',
        accessed    => '0'
    );

    ---------------------------------------------------------------------------
    -- ext80 Arithmetic Types and Constants
    ---------------------------------------------------------------------------
    -- Value classification for extended precision
    type ext80_class_t is (
        EXT80_ZERO,         -- +/- zero
        EXT80_DENORMAL,     -- Subnormal number
        EXT80_NORMAL,       -- Normalized number
        EXT80_INFINITY,     -- +/- infinity
        EXT80_SNAN,         -- Signaling NaN
        EXT80_QNAN,         -- Quiet NaN
        EXT80_UNSUPPORTED   -- Pseudo-denormal, pseudo-infinity, etc.
    );

    -- FPU exception flags (sticky)
    type fpu_exception_t is record
        ie : std_logic;     -- Invalid operation
        de : std_logic;     -- Denormalized operand
        ze : std_logic;     -- Zero divide
        oe : std_logic;     -- Overflow
        ue : std_logic;     -- Underflow
        pe : std_logic;     -- Precision (inexact)
    end record fpu_exception_t;

    constant FPU_EXC_NONE : fpu_exception_t := (
        ie => '0', de => '0', ze => '0', oe => '0', ue => '0', pe => '0'
    );

    -- Unpacked extended precision format
    type ext80_unpacked_t is record
        sign  : std_logic;
        exp   : unsigned(14 downto 0);
        mant  : unsigned(63 downto 0);  -- Includes explicit integer bit (bit 63)
        class : ext80_class_t;
    end record ext80_unpacked_t;

    -- Arithmetic result with exception flags
    type ext80_result_t is record
        value : fpu_reg_t;
        flags : fpu_exception_t;
    end record ext80_result_t;

    -- Internal raw result type for intermediate calculations
    -- Extended mantissa: 64 + guard + round + sticky = 67 bits
    -- Extended exponent: signed 17-bit to detect overflow/underflow
    type ext80_raw_result_t is record
        sign   : std_logic;
        exp    : signed(16 downto 0);      -- Signed 17-bit (can go negative or >32767)
        mant   : unsigned(66 downto 0);    -- 67 bits: [66..3]=64-bit, [2]=guard, [1]=round, [0]=sticky
        class  : ext80_class_t;
    end record ext80_raw_result_t;

    ---------------------------------------------------------------------------
    -- FPU ALU Operations
    ---------------------------------------------------------------------------
    type fpu_alu_op_t is (
        FPU_OP_NOP,         -- No operation (pass A through)
        FPU_OP_ADD,         -- A + B
        FPU_OP_SUB,         -- A - B
        FPU_OP_MUL,         -- A * B
        FPU_OP_DIV,         -- A / B
        FPU_OP_SQRT,        -- sqrt(A)
        FPU_OP_ABS,         -- |A| (absolute value)
        FPU_OP_NEG,         -- -A (change sign)
        FPU_OP_CMP,         -- Compare A with B (sets condition codes)
        FPU_OP_TST,         -- FTST: Compare A with 0.0 (sets condition codes)
        FPU_OP_XEXAM,       -- FXAM: examine A and classify (sets C3:C2:C0)
        FPU_OP_FXCH,        -- FXCH: exchange ST(0) with ST(i)
        FPU_OP_INCSTP,      -- FINCSTP: increment TOP
        FPU_OP_DECSTP,      -- FDECSTP: decrement TOP
        FPU_OP_FFREE,       -- FFREE: mark register as empty
        FPU_OP_FCMOV,       -- FCMOVcc: conditional move based on EFLAGS
        -- Memory load/store ops (decoded for memory-form instructions)
        FPU_OP_FLD,         -- FLD: load float from memory to ST(0)
        FPU_OP_FST,         -- FST: store ST(0) to memory (no pop)
        FPU_OP_FSTP,        -- FSTP: store ST(0) to memory and pop
        FPU_OP_FILD,        -- FILD: load integer from memory to ST(0)
        FPU_OP_FIST,        -- FIST: store ST(0) as integer to memory (no pop)
        FPU_OP_FISTP,       -- FISTP: store ST(0) as integer to memory and pop
        FPU_OP_FBLD,        -- FBLD: load BCD from memory to ST(0)
        FPU_OP_FBSTP,       -- FBSTP: store ST(0) as BCD to memory and pop
        FPU_OP_FLDST,       -- FLD ST(i): load from FPU register
        -- Control ops (decoded for control instructions)
        FPU_OP_FINIT,       -- FINIT/FNINIT: initialize FPU
        FPU_OP_FLDCW,       -- FLDCW: load control word from memory
        FPU_OP_FSTCW,       -- FNSTCW: store control word to memory
        FPU_OP_FSTSW,       -- FNSTSW m16: store status word to memory
        FPU_OP_FSTSW_AX,    -- FNSTSW AX: store status word to AX register
        FPU_OP_FCLEX,       -- FCLEX/FNCLEX: clear exceptions
        FPU_OP_FLDENV,      -- FLDENV: load FPU environment
        FPU_OP_FSTENV,      -- FNSTENV: store FPU environment
        FPU_OP_FRSTOR,      -- FRSTOR: restore FPU state
        FPU_OP_FSAVE,       -- FNSAVE: save FPU state
        FPU_OP_FWAIT,       -- FWAIT/WAIT: wait for FPU
        -- Constant load ops
        FPU_OP_FLD1,        -- FLD1: push +1.0
        FPU_OP_FLDZ,        -- FLDZ: push +0.0
        FPU_OP_FLDPI,       -- FLDPI: push pi
        FPU_OP_FLDL2E,      -- FLDL2E: push log2(e)
        FPU_OP_FLDL2T,      -- FLDL2T: push log2(10)
        FPU_OP_FLDLN2,      -- FLDLN2: push ln(2)
        FPU_OP_FLDLG2,      -- FLDLG2: push log10(2)
        -- Transcendental ops (via microsequencer)
        FPU_OP_FSIN,        -- sin(ST(0))
        FPU_OP_FCOS,        -- cos(ST(0))
        FPU_OP_FSINCOS,     -- sin and cos of ST(0)
        FPU_OP_FPTAN,       -- tan(ST(0)), push 1.0
        FPU_OP_FPATAN,      -- atan(ST(1)/ST(0))
        FPU_OP_FYL2X,       -- ST(1) * log2(ST(0))
        FPU_OP_FYL2XP1,     -- ST(1) * log2(ST(0)+1)
        FPU_OP_F2XM1,       -- 2^ST(0) - 1
        FPU_OP_FSCALE,      -- ST(0) * 2^trunc(ST(1))
        FPU_OP_FPREM,       -- partial remainder
        FPU_OP_FPREM1,      -- IEEE partial remainder
        FPU_OP_FRNDINT,     -- round to integer
        FPU_OP_FXTRACT      -- extract exponent and significand
    );

    -- FPU ALU result record (combinational output from fpu_alu)
    type fpu_alu_result_t is record
        value     : fpu_reg_t;          -- 80-bit result
        flags     : fpu_exception_t;    -- Exception flags
        c3        : std_logic;          -- Condition code C3 (for CMP/FXAM)
        c2        : std_logic;          -- Condition code C2 (for CMP/FXAM)
        c1        : std_logic;          -- Condition code C1 (sign bit for FXAM)
        c0        : std_logic;          -- Condition code C0 (for CMP/FXAM)
        unordered : std_logic;          -- Unordered comparison (NaN involved)
    end record fpu_alu_result_t;

    constant FPU_ALU_RESULT_ZERO : fpu_alu_result_t := (
        value     => (others => '0'),
        flags     => FPU_EXC_NONE,
        c3        => '0',
        c2        => '0',
        c1        => '0',
        c0        => '0',
        unordered => '0'
    );

    ---------------------------------------------------------------------------
    -- ext80 Named Constants
    ---------------------------------------------------------------------------
    -- Exponent bias and limits
    constant EXT80_BIAS       : natural := 16383;
    constant EXT80_EXP_MAX    : natural := 32767;  -- All 1s (infinity/NaN)
    constant EXT80_EXP_INF    : unsigned(14 downto 0) := (others => '1');
    constant EXT80_EXP_ZERO   : unsigned(14 downto 0) := (others => '0');

    -- Mantissa bit positions
    constant EXT80_INT_BIT    : natural := 63;  -- Explicit integer bit position

    -- Mantissa patterns
    constant EXT80_MANT_ZERO  : unsigned(63 downto 0) := (others => '0');
    constant EXT80_MANT_ONE   : unsigned(63 downto 0) := x"8000000000000000"; -- 1.0 mantissa

    -- Special packed values
    constant EXT80_POS_ZERO   : fpu_reg_t := (others => '0');
    constant EXT80_NEG_ZERO   : fpu_reg_t := x"80000000000000000000";
    constant EXT80_POS_INF    : fpu_reg_t := x"7FFF8000000000000000";
    constant EXT80_NEG_INF    : fpu_reg_t := x"FFFF8000000000000000";
    constant EXT80_INDEF_QNAN : fpu_reg_t := x"FFFFC000000000000000"; -- x87 indefinite QNaN

    -- FPU Load Constants (x87 FLDZ, FLD1, FLDPI, FLDL2T, FLDL2E, FLDLG2, FLDLN2)
    -- Values match Intel x87 implementation (80-bit extended precision)
    constant EXT80_ONE        : fpu_reg_t := x"3FFF8000000000000000";  -- +1.0
    constant EXT80_PI         : fpu_reg_t := x"4000C90FDAA22168C235";  -- pi = 3.14159265358979323846...
    constant EXT80_LOG2_10    : fpu_reg_t := x"4000D49A784BCD1B8AFE";  -- log2(10) = 3.32192809488736234787...
    constant EXT80_LOG2_E     : fpu_reg_t := x"3FFFB8AA3B295C17F0BC";  -- log2(e) = 1.44269504088896340736...
    constant EXT80_LOG10_2    : fpu_reg_t := x"3FFD9A209A84FBCFF799";  -- log10(2) = 0.30102999566398119521...
    constant EXT80_LN_2       : fpu_reg_t := x"3FFEB17217F7D1CF79AC";  -- ln(2) = 0.69314718055994530941...

    -- Rounding mode encoding (matches x87 CW bits 10-11)
    constant FPU_RND_NEAREST  : std_logic_vector(1 downto 0) := "00";
    constant FPU_RND_DOWN     : std_logic_vector(1 downto 0) := "01";  -- Toward -infinity
    constant FPU_RND_UP       : std_logic_vector(1 downto 0) := "10";  -- Toward +infinity
    constant FPU_RND_TRUNC    : std_logic_vector(1 downto 0) := "11";  -- Toward zero

    ---------------------------------------------------------------------------
    -- Helper Functions
    ---------------------------------------------------------------------------
    function log2(val : natural) return natural;
    function to_word(val : integer) return word_t;
    function parity(v : std_logic_vector) return std_logic;

    ---------------------------------------------------------------------------
    -- FPU Format Conversion Functions
    ---------------------------------------------------------------------------
    -- Convert IEEE 754 single-precision (32-bit) to 80-bit extended
    function float32_to_ext80(f32 : std_logic_vector(31 downto 0)) return fpu_reg_t;

    -- Convert IEEE 754 double-precision (64-bit) to 80-bit extended
    function float64_to_ext80(f64 : std_logic_vector(63 downto 0)) return fpu_reg_t;

    -- Convert 80-bit extended to IEEE 754 single-precision (32-bit)
    function ext80_to_float32(ext : fpu_reg_t) return std_logic_vector;

    -- Convert 80-bit extended to IEEE 754 double-precision (64-bit)
    function ext80_to_float64(ext : fpu_reg_t) return std_logic_vector;

    -- Convert signed integer to 80-bit extended
    function int16_to_ext80(i16 : std_logic_vector(15 downto 0)) return fpu_reg_t;
    function int32_to_ext80(i32 : std_logic_vector(31 downto 0)) return fpu_reg_t;
    function int64_to_ext80(i64 : std_logic_vector(63 downto 0)) return fpu_reg_t;

    -- Convert 80-bit extended to signed integer (truncation)
    function ext80_to_int16(ext : fpu_reg_t) return std_logic_vector;
    function ext80_to_int32(ext : fpu_reg_t) return std_logic_vector;
    function ext80_to_int64(ext : fpu_reg_t) return std_logic_vector;

    ---------------------------------------------------------------------------
    -- ext80 Arithmetic Helper Functions
    ---------------------------------------------------------------------------
    -- Unpack: fpu_reg_t -> ext80_unpacked_t
    function ext80_unpack(x : fpu_reg_t) return ext80_unpacked_t;

    -- Classify: determine value class from unpacked representation
    function ext80_classify(x : ext80_unpacked_t) return ext80_class_t;

    -- Pack: ext80_unpacked_t -> fpu_reg_t
    function ext80_pack(x : ext80_unpacked_t) return fpu_reg_t;

    -- Negate: flip sign bit (for FCHS)
    function ext80_negate(x : fpu_reg_t) return fpu_reg_t;

    -- Absolute value: clear sign bit (for FABS)
    function ext80_abs(x : fpu_reg_t) return fpu_reg_t;

    -- Normalize raw result (shift mantissa so bit 66 = 1, adjust exponent)
    function ext80_normalize(x : ext80_raw_result_t) return ext80_raw_result_t;

    -- Round raw result to 64-bit mantissa according to rounding mode
    -- Returns packed ext80 result with exception flags
    function ext80_round(
        x     : ext80_raw_result_t;
        rmode : std_logic_vector(1 downto 0)
    ) return ext80_result_t;

    -- ext80_add/sub/cmp/frndint moved to fpu_addsub.vhd (3-stage pipelined FSM)

    -- Compare result type for FPU condition codes (still used by fpu_addsub)
    type ext80_cmp_result_t is record
        c3        : std_logic;  -- C3 condition code (bit 14 of SW)
        c2        : std_logic;  -- C2 condition code (bit 10 of SW)
        c0        : std_logic;  -- C0 condition code (bit 8 of SW)
        unordered : std_logic;  -- Set if either operand is NaN
        flags     : fpu_exception_t;
    end record ext80_cmp_result_t;

    ---------------------------------------------------------------------------
    -- Executor Consolidation Records
    ---------------------------------------------------------------------------

    -- Exception error code record (consolidates exception error signals)
    type exception_error_t is record
        ud      : std_logic;                          -- #UD exception pending (invalid opcode)
        db      : std_logic;                          -- #DB exception pending (debug)
        br      : std_logic;                          -- #BR exception pending (BOUND)
        of_exc  : std_logic;                          -- #OF exception pending (INTO)
        mf      : std_logic;                          -- #MF exception pending (FPU)
        nm      : std_logic;                          -- #NM exception pending
        gp      : std_logic;                          -- #GP exception pending
        ts      : std_logic;                          -- #TS exception pending
        np      : std_logic;                          -- #NP exception pending
        ss      : std_logic;                          -- #SS exception pending
        gp_code : word_t;                             -- #GP error code
        ts_code : word_t;                             -- #TS error code
        np_code : word_t;                             -- #NP error code
        ss_code : word_t;                             -- #SS error code
    end record exception_error_t;

    constant EXCEPTION_ERROR_CLEAR : exception_error_t := (
        ud      => '0',
        db      => '0',
        br      => '0',
        of_exc  => '0',
        mf      => '0',
        nm      => '0',
        gp      => '0',
        ts      => '0',
        np      => '0',
        ss      => '0',
        gp_code => (others => '0'),
        ts_code => (others => '0'),
        np_code => (others => '0'),
        ss_code => (others => '0')
    );

    -- Memory transaction record (consolidates memory operation signals)
    type mem_txn_t is record
        addr      : word_t;                           -- Memory address
        wdata     : word_t;                           -- Write data
        wstrb     : std_logic_vector(3 downto 0);     -- Write strobe (byte enables)
        is_write  : std_logic;                        -- Write operation (vs read)
        exclusive : std_logic;                        -- Exclusive/locked access
    end record mem_txn_t;

    constant MEM_TXN_RESET : mem_txn_t := (
        addr      => (others => '0'),
        wdata     => (others => '0'),
        wstrb     => "1111",
        is_write  => '0',
        exclusive => '0'
    );

    -- Descriptor Table Register write record (for GDTR/IDTR)
    type dtr_write_t is record
        wr_en : std_logic;                            -- Write enable
        limit : std_logic_vector(15 downto 0);        -- Table limit (16 bits)
        base  : word_t;                               -- Table base address (32 bits)
    end record dtr_write_t;

    constant DTR_WRITE_RESET : dtr_write_t := (
        wr_en => '0',
        limit => (others => '0'),
        base  => (others => '0')
    );

    -- Descriptor Table Register read record (for GDTR/IDTR)
    type dtr_read_t is record
        limit : std_logic_vector(15 downto 0);        -- Table limit (16 bits)
        base  : word_t;                               -- Table base address (32 bits)
    end record dtr_read_t;

    constant DTR_READ_RESET : dtr_read_t := (
        limit => (others => '0'),
        base  => (others => '0')
    );

    -- System segment (LDTR/TR) access record (write interface)
    type sys_seg_access_t is record
        wr_sel   : std_logic;                          -- Write selector
        sel_in   : std_logic_vector(15 downto 0);      -- Selector value
        wr_desc  : std_logic;                          -- Write cached descriptor
        desc_out : seg_desc_t;                         -- Descriptor to write
    end record sys_seg_access_t;

    constant SYS_SEG_ACCESS_RESET : sys_seg_access_t := (
        wr_sel   => '0',
        sel_in   => (others => '0'),
        wr_desc  => '0',
        desc_out => SEG_DESC_RESET
    );

    -- System segment (LDTR/TR) read record
    type sys_seg_read_t is record
        sel    : std_logic_vector(15 downto 0);        -- Selector
        base   : word_t;                               -- Cached base address
        lim    : std_logic_vector(19 downto 0);        -- Cached limit
        rights : std_logic_vector(7 downto 0);         -- Access rights (TR only; LDTR = x"00")
    end record sys_seg_read_t;

    constant SYS_SEG_READ_RESET : sys_seg_read_t := (
        sel    => (others => '0'),
        base   => (others => '0'),
        lim    => (others => '0'),
        rights => (others => '0')
    );

    ---------------------------------------------------------------------------
    -- Microcode Field Accessor Functions
    ---------------------------------------------------------------------------
    -- These inline the bit extraction from uinstr_t, replacing signal aliases

    function ui_alu_op(ui : uinstr_t) return std_logic_vector;
    function ui_src_a(ui : uinstr_t) return reg_addr_t;
    function ui_src_b(ui : uinstr_t) return reg_addr_t;
    function ui_dst(ui : uinstr_t) return reg_addr_t;
    function ui_dst_we(ui : uinstr_t) return std_logic;
    function ui_use_imm(ui : uinstr_t) return std_logic;
    function ui_mem_rd(ui : uinstr_t) return std_logic;
    function ui_mem_wr(ui : uinstr_t) return std_logic;
    function ui_upd_flags(ui : uinstr_t) return std_logic;
    function ui_end_instr(ui : uinstr_t) return std_logic;
    function ui_next_ua(ui : uinstr_t) return std_logic_vector;
    function ui_result_sel(ui : uinstr_t) return std_logic_vector;
    function ui_special(ui : uinstr_t) return std_logic_vector;

    ---------------------------------------------------------------------------
    -- BCD Conversion Functions (for FBLD/FBSTP)
    ---------------------------------------------------------------------------
    -- 80-bit packed BCD format:
    --   [79]    Sign (0 = positive, 1 = negative)
    --   [78:72] Unused (7 bits, should be 0)
    --   [71:0]  18 BCD digits (4 bits each), digit 17 is bits 71:68, digit 0 is bits 3:0
    -- Range: -999,999,999,999,999,999 to +999,999,999,999,999,999

    -- Convert 80-bit packed BCD to ext80 floating point
    function bcd80_to_ext80(bcd : std_logic_vector(79 downto 0)) return fpu_reg_t;

    -- Convert ext80 floating point to 80-bit packed BCD
    -- Returns invalid result (all 1s) if out of range or NaN/Inf
    function ext80_to_bcd80(val : fpu_reg_t) return std_logic_vector;

    -- Safe to_integer: returns 0 when input contains metavalues ('U','X')
    -- Prevents NUMERIC_STD.TO_INTEGER metavalue warnings in simulation
    function safe_to_nat(v : unsigned) return natural;
    function safe_to_nat(v : std_logic_vector) return natural;

end package pkg_types;

package body pkg_types is

    ---------------------------------------------------------------------------
    -- ALU Functions
    ---------------------------------------------------------------------------

    function alu_op_encode(op : alu_op_t) return std_logic_vector is
    begin
        case op is
            when ALU_NOP  => return "00000";
            when ALU_ADD  => return "00001";
            when ALU_ADC  => return "00010";
            when ALU_SUB  => return "00011";
            when ALU_SBB  => return "00100";
            when ALU_AND  => return "00101";
            when ALU_OR   => return "00110";
            when ALU_XOR  => return "00111";
            when ALU_NOT  => return "01000";
            when ALU_NEG  => return "01001";
            when ALU_INC  => return "01010";
            when ALU_DEC  => return "01011";
            when ALU_SHL  => return "01100";
            when ALU_SHR  => return "01101";
            when ALU_SAR  => return "01110";
            when ALU_ROL  => return "01111";
            when ALU_ROR  => return "10000";
            when ALU_RCL  => return "10001";
            when ALU_RCR  => return "10010";
            when ALU_CMP  => return "10011";
            when ALU_TEST => return "10100";
            when ALU_MUL  => return "10101";
            when ALU_IMUL => return "10110";
            when ALU_DIV  => return "10111";
            when ALU_IDIV => return "11000";
            when ALU_SHLD => return "11001";
            when ALU_SHRD => return "11010";
            when ALU_BSF   => return "11011";
            when ALU_BSR   => return "11100";
            when ALU_BSWAP => return "11101";
            when ALU_CBW   => return "11110";
            when ALU_CWD   => return "11111";
            when others    => return "00000";
        end case;
    end function;

    function alu_op_decode(code : std_logic_vector(4 downto 0)) return alu_op_t is
    begin
        case code is
            when "00000" => return ALU_NOP;
            when "00001" => return ALU_ADD;
            when "00010" => return ALU_ADC;
            when "00011" => return ALU_SUB;
            when "00100" => return ALU_SBB;
            when "00101" => return ALU_AND;
            when "00110" => return ALU_OR;
            when "00111" => return ALU_XOR;
            when "01000" => return ALU_NOT;
            when "01001" => return ALU_NEG;
            when "01010" => return ALU_INC;
            when "01011" => return ALU_DEC;
            when "01100" => return ALU_SHL;
            when "01101" => return ALU_SHR;
            when "01110" => return ALU_SAR;
            when "01111" => return ALU_ROL;
            when "10000" => return ALU_ROR;
            when "10001" => return ALU_RCL;
            when "10010" => return ALU_RCR;
            when "10011" => return ALU_CMP;
            when "10100" => return ALU_TEST;
            when "10101" => return ALU_MUL;
            when "10110" => return ALU_IMUL;
            when "10111" => return ALU_DIV;
            when "11000" => return ALU_IDIV;
            when "11001" => return ALU_SHLD;
            when "11010" => return ALU_SHRD;
            when "11011" => return ALU_BSF;
            when "11100" => return ALU_BSR;
            when "11101" => return ALU_BSWAP;
            when "11110" => return ALU_CBW;
            when "11111" => return ALU_CWD;
            when others  => return ALU_NOP;
        end case;
    end function;

    function log2(val : natural) return natural is
        variable temp : natural := val;
        variable result : natural := 0;
    begin
        while temp > 1 loop
            temp := temp / 2;
            result := result + 1;
        end loop;
        return result;
    end function;

    function to_word(val : integer) return word_t is
    begin
        return std_logic_vector(to_signed(val, 32));
    end function;

    function parity(v : std_logic_vector) return std_logic is
        variable p : std_logic := '0';
    begin
        for i in v'range loop
            p := p xor v(i);
        end loop;
        return not p;  -- x86 parity is 1 if even number of 1s
    end function;

    ---------------------------------------------------------------------------
    -- FPU Format Conversion Functions
    ---------------------------------------------------------------------------
    -- IEEE 754 single-precision (32-bit):
    --   [31]    Sign
    --   [30:23] Exponent (biased by 127)
    --   [22:0]  Mantissa (implicit 1. for normalized)
    --
    -- IEEE 754 double-precision (64-bit):
    --   [63]    Sign
    --   [62:52] Exponent (biased by 1023)
    --   [51:0]  Mantissa (implicit 1. for normalized)
    --
    -- x87 80-bit extended:
    --   [79]    Sign
    --   [78:64] Exponent (biased by 16383)
    --   [63]    Integer bit (explicit 1 for normalized)
    --   [62:0]  Mantissa fraction

    function float32_to_ext80(f32 : std_logic_vector(31 downto 0)) return fpu_reg_t is
        variable sign    : std_logic;
        variable exp32   : unsigned(7 downto 0);
        variable mant32  : unsigned(22 downto 0);
        variable exp80   : unsigned(14 downto 0);
        variable mant80  : unsigned(63 downto 0);
        variable result  : fpu_reg_t;
    begin
        sign   := f32(31);
        exp32  := unsigned(f32(30 downto 23));
        mant32 := unsigned(f32(22 downto 0));

        if exp32 = 0 and mant32 = 0 then
            -- Zero
            result := (others => '0');
            result(79) := sign;  -- Preserve sign of zero
        elsif exp32 = 0 then
            -- Denormalized (subnormal) - simplified: treat as zero for now
            result := (others => '0');
            result(79) := sign;
        elsif exp32 = 255 then
            -- Infinity or NaN
            result(79) := sign;
            result(78 downto 64) := (others => '1');  -- All 1s exponent
            result(63) := '1';  -- Integer bit
            result(62 downto 40) := std_logic_vector(mant32);  -- Preserve NaN payload
            result(39 downto 0) := (others => '0');
        else
            -- Normalized number
            -- Adjust exponent: ext_exp = (f32_exp - 127) + 16383
            exp80 := resize(exp32, 15) + 16256;  -- 16383 - 127 = 16256
            mant80(63) := '1';  -- Integer bit (explicit)
            mant80(62 downto 40) := mant32;  -- 23 mantissa bits
            mant80(39 downto 0) := (others => '0');  -- Pad with zeros

            result(79) := sign;
            result(78 downto 64) := std_logic_vector(exp80);
            result(63 downto 0) := std_logic_vector(mant80);
        end if;

        return result;
    end function;

    function float64_to_ext80(f64 : std_logic_vector(63 downto 0)) return fpu_reg_t is
        variable sign    : std_logic;
        variable exp64   : unsigned(10 downto 0);
        variable mant64  : unsigned(51 downto 0);
        variable exp80   : unsigned(14 downto 0);
        variable mant80  : unsigned(63 downto 0);
        variable result  : fpu_reg_t;
    begin
        sign   := f64(63);
        exp64  := unsigned(f64(62 downto 52));
        mant64 := unsigned(f64(51 downto 0));

        if exp64 = 0 and mant64 = 0 then
            -- Zero
            result := (others => '0');
            result(79) := sign;
        elsif exp64 = 0 then
            -- Denormalized - treat as zero for now
            result := (others => '0');
            result(79) := sign;
        elsif exp64 = 2047 then
            -- Infinity or NaN
            result(79) := sign;
            result(78 downto 64) := (others => '1');
            result(63) := '1';
            result(62 downto 11) := std_logic_vector(mant64);
            result(10 downto 0) := (others => '0');
        else
            -- Normalized number
            -- Adjust exponent: ext_exp = (f64_exp - 1023) + 16383 = f64_exp + 15360
            exp80 := resize(exp64, 15) + 15360;
            mant80(63) := '1';  -- Integer bit
            mant80(62 downto 11) := mant64;  -- 52 mantissa bits
            mant80(10 downto 0) := (others => '0');  -- Pad with zeros

            result(79) := sign;
            result(78 downto 64) := std_logic_vector(exp80);
            result(63 downto 0) := std_logic_vector(mant80);
        end if;

        return result;
    end function;

    function ext80_to_float32(ext : fpu_reg_t) return std_logic_vector is
        variable sign    : std_logic;
        variable exp80   : unsigned(14 downto 0);
        variable mant80  : unsigned(63 downto 0);
        variable exp32   : unsigned(7 downto 0);
        variable mant32  : unsigned(22 downto 0);
        variable guard   : std_logic;
        variable sticky  : std_logic;
        variable round_up : std_logic;
        variable result  : std_logic_vector(31 downto 0);
    begin
        sign   := ext(79);
        exp80  := unsigned(ext(78 downto 64));
        mant80 := unsigned(ext(63 downto 0));

        if exp80 = 0 then
            -- Zero or denormal
            result := sign & "00000000" & "00000000000000000000000";
        elsif exp80 = 32767 then
            -- Infinity or NaN
            result(31) := sign;
            result(30 downto 23) := (others => '1');  -- Exp = 255
            result(22 downto 0) := std_logic_vector(mant80(62 downto 40));
        elsif exp80 < 16256 then
            -- Underflow to zero (exp80 - 16256 < 0 means f32_exp < 1)
            result := sign & "00000000" & "00000000000000000000000";
        elsif exp80 > 16510 then
            -- Overflow to infinity (exp80 - 16256 > 254)
            result := sign & "11111111" & "00000000000000000000000";
        else
            -- Normal range: f32_exp = exp80 - 16256
            exp32 := resize(exp80 - 16256, 8);
            mant32 := mant80(62 downto 40);  -- Take top 23 bits of fraction

            -- Round-to-nearest-even: check guard bit (39) and sticky bits (38 downto 0)
            guard := mant80(39);
            if mant80(38 downto 0) = 0 then
                sticky := '0';
            else
                sticky := '1';
            end if;
            -- Round up if guard=1 and (sticky=1 or LSB of mantissa is 1)
            round_up := guard and (sticky or mant32(0));
            if round_up = '1' then
                mant32 := mant32 + 1;
                -- Handle mantissa overflow (carry into exponent)
                if mant32 = 0 then
                    exp32 := exp32 + 1;
                end if;
            end if;

            result := sign & std_logic_vector(exp32) & std_logic_vector(mant32);
        end if;

        return result;
    end function;

    function ext80_to_float64(ext : fpu_reg_t) return std_logic_vector is
        variable sign    : std_logic;
        variable exp80   : unsigned(14 downto 0);
        variable mant80  : unsigned(63 downto 0);
        variable exp64   : unsigned(10 downto 0);
        variable mant64  : unsigned(51 downto 0);
        variable result  : std_logic_vector(63 downto 0);
    begin
        sign   := ext(79);
        exp80  := unsigned(ext(78 downto 64));
        mant80 := unsigned(ext(63 downto 0));

        if exp80 = 0 then
            -- Zero or denormal
            result := sign & "00000000000" & (51 downto 0 => '0');
        elsif exp80 = 32767 then
            -- Infinity or NaN
            result(63) := sign;
            result(62 downto 52) := (others => '1');  -- Exp = 2047
            result(51 downto 0) := std_logic_vector(mant80(62 downto 11));
        elsif exp80 < 15360 then
            -- Underflow to zero
            result := sign & "00000000000" & (51 downto 0 => '0');
        elsif exp80 > 17406 then
            -- Overflow to infinity (exp80 - 15360 > 2046)
            result := sign & "11111111111" & (51 downto 0 => '0');
        else
            -- Normal range: f64_exp = exp80 - 15360
            exp64 := resize(exp80 - 15360, 11);
            mant64 := mant80(62 downto 11);  -- Take top 52 bits of fraction
            result := sign & std_logic_vector(exp64) & std_logic_vector(mant64);
        end if;

        return result;
    end function;

    function int16_to_ext80(i16 : std_logic_vector(15 downto 0)) return fpu_reg_t is
        variable sign    : std_logic;
        variable abs_val : unsigned(15 downto 0);
        variable exp80   : unsigned(14 downto 0);
        variable mant80  : unsigned(63 downto 0);
        variable result  : fpu_reg_t;
        variable shift_cnt : natural;
    begin
        if signed(i16) < 0 then
            sign := '1';
            abs_val := unsigned(-signed(i16));
        else
            sign := '0';
            abs_val := unsigned(i16);
        end if;

        if abs_val = 0 then
            result := (others => '0');
        else
            -- Find position of highest set bit
            shift_cnt := 0;
            for i in 15 downto 0 loop
                if abs_val(i) = '1' then
                    shift_cnt := 15 - i;
                    exit;
                end if;
            end loop;

            -- Normalize: shift left so MSB is in bit 15, then place in bit 63
            mant80 := (others => '0');
            mant80(63 downto 48) := shift_left(abs_val, shift_cnt);
            -- Exponent = bias + (15 - shift_cnt) = 16383 + 15 - shift_cnt
            exp80 := to_unsigned(16398 - shift_cnt, 15);

            result(79) := sign;
            result(78 downto 64) := std_logic_vector(exp80);
            result(63 downto 0) := std_logic_vector(mant80);
        end if;

        return result;
    end function;

    function int32_to_ext80(i32 : std_logic_vector(31 downto 0)) return fpu_reg_t is
        variable sign    : std_logic;
        variable abs_val : unsigned(31 downto 0);
        variable exp80   : unsigned(14 downto 0);
        variable mant80  : unsigned(63 downto 0);
        variable result  : fpu_reg_t;
        variable shift_cnt : natural;
    begin
        if signed(i32) < 0 then
            sign := '1';
            abs_val := unsigned(-signed(i32));
        else
            sign := '0';
            abs_val := unsigned(i32);
        end if;

        if abs_val = 0 then
            result := (others => '0');
        else
            -- Find position of highest set bit
            shift_cnt := 0;
            for i in 31 downto 0 loop
                if abs_val(i) = '1' then
                    shift_cnt := 31 - i;
                    exit;
                end if;
            end loop;

            -- Normalize: shift left so MSB is in bit 31
            mant80 := (others => '0');
            mant80(63 downto 32) := shift_left(abs_val, shift_cnt);
            -- Exponent = bias + (31 - shift_cnt) = 16383 + 31 - shift_cnt
            exp80 := to_unsigned(16414 - shift_cnt, 15);

            result(79) := sign;
            result(78 downto 64) := std_logic_vector(exp80);
            result(63 downto 0) := std_logic_vector(mant80);
        end if;

        return result;
    end function;

    function int64_to_ext80(i64 : std_logic_vector(63 downto 0)) return fpu_reg_t is
        variable sign    : std_logic;
        variable abs_val : unsigned(63 downto 0);
        variable exp80   : unsigned(14 downto 0);
        variable mant80  : unsigned(63 downto 0);
        variable result  : fpu_reg_t;
        variable shift_cnt : natural;
    begin
        if signed(i64) < 0 then
            sign := '1';
            abs_val := unsigned(-signed(i64));
        else
            sign := '0';
            abs_val := unsigned(i64);
        end if;

        if abs_val = 0 then
            result := (others => '0');
        else
            -- Find position of highest set bit
            shift_cnt := 0;
            for i in 63 downto 0 loop
                if abs_val(i) = '1' then
                    shift_cnt := 63 - i;
                    exit;
                end if;
            end loop;

            -- Normalize: shift left so MSB is in bit 63
            mant80 := shift_left(abs_val, shift_cnt);
            -- Exponent = bias + (63 - shift_cnt) = 16383 + 63 - shift_cnt
            exp80 := to_unsigned(16446 - shift_cnt, 15);

            result(79) := sign;
            result(78 downto 64) := std_logic_vector(exp80);
            result(63 downto 0) := std_logic_vector(mant80);
        end if;

        return result;
    end function;

    function ext80_to_int16(ext : fpu_reg_t) return std_logic_vector is
        variable sign    : std_logic;
        variable exp80   : unsigned(14 downto 0);
        variable mant80  : unsigned(63 downto 0);
        variable shift_r : natural;
        variable int_val : signed(15 downto 0);
        variable result  : std_logic_vector(15 downto 0);
    begin
        sign   := ext(79);
        exp80  := unsigned(ext(78 downto 64));
        mant80 := unsigned(ext(63 downto 0));

        if exp80 < 16383 then
            -- Value < 1, truncate to 0
            result := (others => '0');
        elsif exp80 > 16398 then
            -- Overflow (> 2^15), saturate to max
            if sign = '1' then
                result := x"8000";  -- INT16_MIN
            else
                result := x"7FFF";  -- INT16_MAX
            end if;
        else
            -- Shift right to get integer part
            -- Exponent = 16383 means 2^0, exponent = 16398 means 2^15
            shift_r := 63 - safe_to_nat(exp80 - 16383);
            if shift_r > 63 then
                int_val := (others => '0');
            else
                int_val := signed(shift_right(mant80, shift_r)(15 downto 0));
            end if;
            if sign = '1' then
                int_val := -int_val;
            end if;
            result := std_logic_vector(int_val);
        end if;

        return result;
    end function;

    function ext80_to_int32(ext : fpu_reg_t) return std_logic_vector is
        variable sign    : std_logic;
        variable exp80   : unsigned(14 downto 0);
        variable mant80  : unsigned(63 downto 0);
        variable shift_r : natural;
        variable int_val : signed(31 downto 0);
        variable result  : std_logic_vector(31 downto 0);
    begin
        sign   := ext(79);
        exp80  := unsigned(ext(78 downto 64));
        mant80 := unsigned(ext(63 downto 0));

        if exp80 < 16383 then
            -- Value < 1, truncate to 0
            result := (others => '0');
        elsif exp80 > 16414 then
            -- Overflow (> 2^31), saturate to max
            if sign = '1' then
                result := x"80000000";  -- INT_MIN
            else
                result := x"7FFFFFFF";  -- INT_MAX
            end if;
        else
            -- Shift right to get integer part
            -- Exponent = 16383 means 2^0, so int bit in position 63 represents 1
            -- Exponent = 16414 means 2^31
            shift_r := 63 - safe_to_nat(exp80 - 16383);
            if shift_r > 63 then
                int_val := (others => '0');
            else
                int_val := signed(shift_right(mant80, shift_r)(31 downto 0));
            end if;
            if sign = '1' then
                int_val := -int_val;
            end if;
            result := std_logic_vector(int_val);
        end if;

        return result;
    end function;

    function ext80_to_int64(ext : fpu_reg_t) return std_logic_vector is
        variable sign    : std_logic;
        variable exp80   : unsigned(14 downto 0);
        variable mant80  : unsigned(63 downto 0);
        variable shift_r : natural;
        variable int_val : signed(63 downto 0);
        variable result  : std_logic_vector(63 downto 0);
    begin
        sign   := ext(79);
        exp80  := unsigned(ext(78 downto 64));
        mant80 := unsigned(ext(63 downto 0));

        if exp80 < 16383 then
            -- Value < 1, truncate to 0
            result := (others => '0');
        elsif exp80 > 16446 then
            -- Overflow (> 2^63), saturate to max
            if sign = '1' then
                result := x"8000000000000000";  -- INT64_MIN
            else
                result := x"7FFFFFFFFFFFFFFF";  -- INT64_MAX
            end if;
        else
            -- Shift right to get integer part
            -- Exponent = 16383 means 2^0, exponent = 16446 means 2^63
            shift_r := 63 - safe_to_nat(exp80 - 16383);
            if shift_r > 63 then
                int_val := (others => '0');
            else
                int_val := signed(shift_right(mant80, shift_r));
            end if;
            if sign = '1' then
                int_val := -int_val;
            end if;
            result := std_logic_vector(int_val);
        end if;

        return result;
    end function;

    ---------------------------------------------------------------------------
    -- ext80 Arithmetic Helper Functions
    ---------------------------------------------------------------------------

    function ext80_unpack(x : fpu_reg_t) return ext80_unpacked_t is
        variable result : ext80_unpacked_t;
    begin
        result.sign := x(79);
        result.exp  := unsigned(x(78 downto 64));
        result.mant := unsigned(x(63 downto 0));
        -- Classification is done separately by ext80_classify
        result.class := EXT80_NORMAL;  -- Placeholder, caller should use ext80_classify
        return result;
    end function;

    function ext80_classify(x : ext80_unpacked_t) return ext80_class_t is
        variable int_bit : std_logic;
    begin
        int_bit := x.mant(EXT80_INT_BIT);

        if x.exp = EXT80_EXP_ZERO then
            -- Exponent is zero
            if x.mant = EXT80_MANT_ZERO then
                return EXT80_ZERO;
            elsif int_bit = '0' then
                return EXT80_DENORMAL;
            else
                -- Integer bit set with zero exponent: pseudo-denormal (unsupported)
                return EXT80_UNSUPPORTED;
            end if;

        elsif x.exp = EXT80_EXP_INF then
            -- Exponent is all 1s
            if x.mant = EXT80_MANT_ONE then
                -- Mantissa = 1.0 (only integer bit set)
                return EXT80_INFINITY;
            elsif int_bit = '1' then
                -- Integer bit set, fraction non-zero
                if x.mant(62) = '1' then
                    return EXT80_QNAN;  -- Quiet NaN (bit 62 set)
                else
                    return EXT80_SNAN;  -- Signaling NaN (bit 62 clear)
                end if;
            else
                -- Integer bit clear with max exponent: pseudo-infinity/NaN
                return EXT80_UNSUPPORTED;
            end if;

        else
            -- Normal exponent range
            if int_bit = '1' then
                return EXT80_NORMAL;
            else
                -- Integer bit clear with non-zero exponent: unnormal (unsupported)
                return EXT80_UNSUPPORTED;
            end if;
        end if;
    end function;

    function ext80_pack(x : ext80_unpacked_t) return fpu_reg_t is
        variable result : fpu_reg_t;
    begin
        result(79) := x.sign;
        result(78 downto 64) := std_logic_vector(x.exp);
        result(63 downto 0) := std_logic_vector(x.mant);
        return result;
    end function;

    function ext80_negate(x : fpu_reg_t) return fpu_reg_t is
        variable result : fpu_reg_t;
    begin
        result := x;
        result(79) := not x(79);  -- Flip sign bit
        return result;
    end function;

    function ext80_abs(x : fpu_reg_t) return fpu_reg_t is
        variable result : fpu_reg_t;
    begin
        result := x;
        result(79) := '0';  -- Clear sign bit
        return result;
    end function;

    ---------------------------------------------------------------------------
    -- ext80_normalize: Normalize raw result
    -- Shifts mantissa so MSB (bit 66) = 1, adjusts exponent accordingly
    -- Handles denormal results (exponent underflow to 0)
    ---------------------------------------------------------------------------
    function ext80_normalize(x : ext80_raw_result_t) return ext80_raw_result_t is
        variable result : ext80_raw_result_t;
        variable lz_cnt : natural;
        variable shift_amt : natural;
        variable new_exp : signed(16 downto 0);
    begin
        result := x;

        -- Don't normalize special values
        if x.class /= EXT80_NORMAL then
            return result;
        end if;

        -- Handle zero mantissa
        if x.mant = 0 then
            result.class := EXT80_ZERO;
            result.exp := (others => '0');
            return result;
        end if;

        -- Count leading zeros in 67-bit mantissa
        lz_cnt := 0;
        for i in 66 downto 0 loop
            if x.mant(i) = '1' then
                exit;
            end if;
            lz_cnt := lz_cnt + 1;
        end loop;

        -- Normalize: shift left to place MSB at bit 66
        if lz_cnt > 0 then
            shift_amt := lz_cnt;
            new_exp := x.exp - shift_amt;

            -- Check for underflow (result becomes denormal or zero)
            if new_exp < 1 then
                -- Shift less to create denormal, or set to zero
                if x.exp >= 1 then
                    -- Can partially normalize
                    shift_amt := to_integer(x.exp) - 1;
                    if shift_amt > 0 then
                        result.mant := shift_left(x.mant, shift_amt);
                    end if;
                    result.exp := to_signed(0, 17);  -- Denormal exponent
                    result.class := EXT80_DENORMAL;
                else
                    -- Already underflowed, stays as is
                    result.mant := x.mant;
                    result.exp := x.exp;
                end if;
            else
                result.mant := shift_left(x.mant, shift_amt);
                result.exp := new_exp;
            end if;
        end if;

        -- Check for overflow (exponent too large)
        if result.exp > 32766 then
            result.class := EXT80_INFINITY;
            result.exp := to_signed(32767, 17);
            result.mant := (66 => '1', others => '0');  -- Infinity mantissa
        end if;

        return result;
    end function;

    ---------------------------------------------------------------------------
    -- ext80_round: Round 67-bit mantissa to 64-bit according to rounding mode
    -- Input: normalized raw result with guard/round/sticky bits
    -- Output: packed ext80 result with exception flags
    ---------------------------------------------------------------------------
    function ext80_round(
        x     : ext80_raw_result_t;
        rmode : std_logic_vector(1 downto 0)
    ) return ext80_result_t is
        variable result     : ext80_result_t;
        variable mant64     : unsigned(63 downto 0);
        variable guard_bit  : std_logic;
        variable round_bit  : std_logic;
        variable sticky_bit : std_logic;
        variable do_round   : boolean;
        variable exp_out    : unsigned(14 downto 0);
        variable overflow   : boolean;
        variable underflow  : boolean;
        variable inexact    : boolean;
        variable raw        : ext80_raw_result_t;
    begin
        result.flags := FPU_EXC_NONE;
        raw := x;

        -- Handle special cases first
        case raw.class is
            when EXT80_ZERO =>
                result.value := (others => '0');
                result.value(79) := raw.sign;
                return result;

            when EXT80_INFINITY =>
                if raw.sign = '0' then
                    result.value := EXT80_POS_INF;
                else
                    result.value := EXT80_NEG_INF;
                end if;
                result.flags.oe := '1';  -- Overflow
                return result;

            when EXT80_QNAN | EXT80_SNAN =>
                result.value := EXT80_INDEF_QNAN;
                return result;

            when EXT80_UNSUPPORTED =>
                result.value := EXT80_INDEF_QNAN;
                result.flags.ie := '1';  -- Invalid
                return result;

            when EXT80_DENORMAL =>
                -- Denormal: underflow exception, continue to pack
                result.flags.ue := '1';
                result.flags.de := '1';

            when EXT80_NORMAL =>
                null;  -- Continue processing
        end case;

        -- Extract mantissa and rounding bits
        -- mant[66:3] = 64-bit mantissa, [2]=guard, [1]=round, [0]=sticky
        mant64 := raw.mant(66 downto 3);
        guard_bit := raw.mant(2);
        round_bit := raw.mant(1);
        sticky_bit := raw.mant(0);

        inexact := (guard_bit = '1') or (round_bit = '1') or (sticky_bit = '1');

        -- Determine if we should round up based on rounding mode
        do_round := false;
        case rmode is
            when FPU_RND_NEAREST =>
                -- Round to nearest, ties to even
                if guard_bit = '1' then
                    if (round_bit = '1') or (sticky_bit = '1') then
                        do_round := true;  -- > 0.5, round up
                    else
                        -- Exactly 0.5, round to even (round up if LSB is 1)
                        do_round := (mant64(0) = '1');
                    end if;
                end if;

            when FPU_RND_DOWN =>
                -- Round toward -infinity
                if raw.sign = '1' and inexact then
                    do_round := true;
                end if;

            when FPU_RND_UP =>
                -- Round toward +infinity
                if raw.sign = '0' and inexact then
                    do_round := true;
                end if;

            when FPU_RND_TRUNC =>
                -- Round toward zero (truncate)
                do_round := false;

            when others =>
                do_round := false;
        end case;

        -- Apply rounding
        if do_round then
            mant64 := mant64 + 1;
            -- Check for mantissa overflow (carry out)
            if mant64 = 0 then
                -- Mantissa wrapped, increment exponent
                mant64(63) := '1';
                raw.exp := raw.exp + 1;
            end if;
        end if;

        -- Check for exponent overflow/underflow
        overflow := (raw.exp > 32766);
        underflow := (raw.exp < 1) and (raw.class = EXT80_NORMAL);

        if overflow then
            -- Overflow to infinity
            if raw.sign = '0' then
                result.value := EXT80_POS_INF;
            else
                result.value := EXT80_NEG_INF;
            end if;
            result.flags.oe := '1';
            if inexact then
                result.flags.pe := '1';
            end if;
        elsif underflow then
            -- Underflow to denormal or zero
            result.flags.ue := '1';
            if raw.exp < -63 then
                -- Completely underflowed to zero
                result.value := (others => '0');
                result.value(79) := raw.sign;
            else
                -- Denormal result
                exp_out := (others => '0');
                result.value(79) := raw.sign;
                result.value(78 downto 64) := std_logic_vector(exp_out);
                result.value(63 downto 0) := std_logic_vector(mant64);
            end if;
            if inexact then
                result.flags.pe := '1';
            end if;
        else
            -- Normal result
            if raw.exp < 0 then
                exp_out := (others => '0');
            else
                exp_out := unsigned(raw.exp(14 downto 0));
            end if;
            result.value(79) := raw.sign;
            result.value(78 downto 64) := std_logic_vector(exp_out);
            result.value(63 downto 0) := std_logic_vector(mant64);
            if inexact then
                result.flags.pe := '1';
            end if;
        end if;

        return result;
    end function;

    ---------------------------------------------------------------------------
    -- Microcode Field Accessor Function Implementations
    ---------------------------------------------------------------------------

    function ui_alu_op(ui : uinstr_t) return std_logic_vector is
    begin
        return ui(UINSTR_ALU_OP_HI downto UINSTR_ALU_OP_LO);
    end function;

    function ui_src_a(ui : uinstr_t) return reg_addr_t is
    begin
        return ui(UINSTR_SRC_A_HI downto UINSTR_SRC_A_LO);
    end function;

    function ui_src_b(ui : uinstr_t) return reg_addr_t is
    begin
        return ui(UINSTR_SRC_B_HI downto UINSTR_SRC_B_LO);
    end function;

    function ui_dst(ui : uinstr_t) return reg_addr_t is
    begin
        return ui(UINSTR_DST_HI downto UINSTR_DST_LO);
    end function;

    function ui_dst_we(ui : uinstr_t) return std_logic is
    begin
        return ui(UINSTR_DST_WE);
    end function;

    function ui_use_imm(ui : uinstr_t) return std_logic is
    begin
        return ui(UINSTR_USE_IMM);
    end function;

    function ui_mem_rd(ui : uinstr_t) return std_logic is
    begin
        return ui(UINSTR_MEM_RD);
    end function;

    function ui_mem_wr(ui : uinstr_t) return std_logic is
    begin
        return ui(UINSTR_MEM_WR);
    end function;

    function ui_upd_flags(ui : uinstr_t) return std_logic is
    begin
        return ui(UINSTR_UPD_FLAGS);
    end function;

    function ui_end_instr(ui : uinstr_t) return std_logic is
    begin
        return ui(UINSTR_END_INSTR);
    end function;

    function ui_next_ua(ui : uinstr_t) return std_logic_vector is
    begin
        return ui(UINSTR_NEXT_UA_HI downto UINSTR_NEXT_UA_LO);
    end function;

    function ui_result_sel(ui : uinstr_t) return std_logic_vector is
    begin
        return ui(UINSTR_RESULT_SEL_HI downto UINSTR_RESULT_SEL_LO);
    end function;

    function ui_special(ui : uinstr_t) return std_logic_vector is
    begin
        return ui(UINSTR_SPECIAL_HI downto UINSTR_SPECIAL_LO);
    end function;

    ---------------------------------------------------------------------------
    -- BCD Conversion Functions (for FBLD/FBSTP)
    ---------------------------------------------------------------------------

    -- Convert 80-bit packed BCD to ext80 floating point
    -- BCD format: sign(1) + unused(7) + 18 BCD digits(72) = 80 bits
    -- Each BCD digit is 4 bits; digit 17 (MSD) is bits 71:68, digit 0 (LSD) is bits 3:0
    function bcd80_to_ext80(bcd : std_logic_vector(79 downto 0)) return fpu_reg_t is
        variable sign      : std_logic;
        variable digit     : unsigned(3 downto 0);
        variable int_value : unsigned(63 downto 0);
        variable temp      : unsigned(67 downto 0);  -- Extra bits for multiplication
        variable result    : fpu_reg_t;
        variable exp80     : unsigned(14 downto 0);
        variable mant80    : unsigned(63 downto 0);
        variable shift_cnt : natural;
    begin
        sign := bcd(79);
        int_value := (others => '0');

        -- Convert BCD to binary: accumulate digit * 10^position
        -- Process from MSD (digit 17) to LSD (digit 0)
        -- int_value = int_value * 10 + digit
        for i in 17 downto 0 loop
            digit := unsigned(bcd(i*4+3 downto i*4));
            -- Multiply by 10: val*10 = val*8 + val*2
            temp := resize(int_value, 68);
            int_value := resize(shift_left(temp, 3) + shift_left(temp, 1), 64);
            int_value := int_value + resize(digit, 64);
        end loop;

        -- Convert unsigned 64-bit integer to ext80
        if int_value = 0 then
            -- Zero
            result := (others => '0');
            result(79) := sign;  -- Preserve sign
        else
            -- Find position of highest set bit
            shift_cnt := 0;
            for i in 63 downto 0 loop
                if int_value(i) = '1' then
                    shift_cnt := 63 - i;
                    exit;
                end if;
            end loop;

            -- Normalize: shift left so MSB is in bit 63
            mant80 := shift_left(int_value, shift_cnt);
            -- Exponent = bias + (63 - shift_cnt) = 16383 + 63 - shift_cnt
            exp80 := to_unsigned(16446 - shift_cnt, 15);

            result(79) := sign;
            result(78 downto 64) := std_logic_vector(exp80);
            result(63 downto 0) := std_logic_vector(mant80);
        end if;

        return result;
    end function;

    -- Convert ext80 floating point to 80-bit packed BCD
    -- Returns value with all 1s in BCD digits if out of range, NaN, or Inf
    function ext80_to_bcd80(val : fpu_reg_t) return std_logic_vector is
        variable sign     : std_logic;
        variable exp80    : unsigned(14 downto 0);
        variable mant80   : unsigned(63 downto 0);
        variable int_val  : unsigned(63 downto 0);
        variable bcd_out  : std_logic_vector(79 downto 0);
        variable digit    : unsigned(3 downto 0);
        variable temp_val : unsigned(63 downto 0);
        variable exp_unb  : signed(15 downto 0);  -- Unbiased exponent
        variable shift_r  : natural;
        constant MAX_BCD  : unsigned(63 downto 0) := x"0DE0B6B3A763FFFF";  -- 999,999,999,999,999,999
    begin
        sign   := val(79);
        exp80  := unsigned(val(78 downto 64));
        mant80 := unsigned(val(63 downto 0));

        -- Initialize result with sign
        bcd_out := (others => '0');
        bcd_out(79) := sign;

        -- Handle special cases
        if exp80 = 32767 then
            -- Infinity or NaN: return indefinite (all 1s in digits)
            bcd_out(71 downto 0) := (others => '1');
            return bcd_out;
        end if;

        if exp80 = 0 then
            -- Zero or denormal: return 0
            return bcd_out;
        end if;

        -- Get unbiased exponent
        exp_unb := signed("0" & exp80) - 16383;

        -- If exponent is negative, value < 1, truncate to 0
        if exp_unb < 0 then
            return bcd_out;
        end if;

        -- If exponent > 63, value is too large for 64-bit integer
        if exp_unb > 63 then
            -- Out of BCD range: return indefinite
            bcd_out(71 downto 0) := (others => '1');
            return bcd_out;
        end if;

        -- Convert to integer by shifting right
        -- The mantissa has the integer bit at position 63
        -- After shifting, integer value = mantissa >> (63 - exp_unb)
        shift_r := 63 - safe_to_nat(unsigned(exp_unb));
        int_val := shift_right(mant80, shift_r);

        -- Check if value exceeds BCD range (18 decimal digits)
        if int_val > MAX_BCD then
            bcd_out(71 downto 0) := (others => '1');
            return bcd_out;
        end if;

        -- Convert binary to BCD: extract each digit
        temp_val := int_val;
        for i in 0 to 17 loop
            -- digit = temp_val mod 10
            digit := resize(temp_val mod 10, 4);
            bcd_out(i*4+3 downto i*4) := std_logic_vector(digit);
            -- temp_val = temp_val / 10
            temp_val := temp_val / 10;
        end loop;

        return bcd_out;
    end function;

    function safe_to_nat(v : unsigned) return natural is
    begin
        return work.safe_numeric_pkg.safe_to_nat(v);
    end function;

    function safe_to_nat(v : std_logic_vector) return natural is
    begin
        return work.safe_numeric_pkg.safe_to_nat(v);
    end function;

end package body pkg_types;
