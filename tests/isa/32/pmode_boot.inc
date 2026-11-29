; SPDX-FileCopyrightText: 2026 CoreTensor Inc.
; SPDX-License-Identifier: CERN-OHL-S-2.0
;
; jg86 Protected Mode Bootstrap for 32-bit Tests
; Include this at the start of 32-bit test templates.
;
; After bootstrap completes:
;   - CPU is in 32-bit protected mode
;   - CS = 0x08 (32-bit code segment, base=0, limit=4GB)
;   - DS = ES = SS = 0x10 (32-bit data segment, base=0, limit=4GB)
;   - ESP = 0x8000
;   - Test code follows immediately (BITS 32 already set)
;
; Memory layout:
;   0x0000 - Bootstrap code (16-bit real mode)
;   0x0040 - GDT (Global Descriptor Table, 5 entries: null, code, data, LDT, TSS)
;   0x0070 - Protected mode entry + segment setup
;   0x0090 - Test code starts here
;   0x3000 - LDT (referenced by GDT entry 3, selector 0x18)
;   0x4000 - TSS (referenced by GDT entry 4, selector 0x20)

BITS 16
ORG 0

; ===========================================================================
; 16-bit Real Mode Bootstrap
; ===========================================================================
_boot_start:
    cli                         ; Disable interrupts during mode switch

    ; Load GDT
    lgdt [_gdt_descriptor]      ; 0F 01 16 xx xx

    ; Enable protected mode: set CR0.PE = 1
    mov eax, cr0                ; 0F 20 C0
    or al, 1                    ; 0C 01
    mov cr0, eax                ; 0F 22 C0

    ; Far jump to 32-bit code segment to flush prefetch and load CS
    jmp dword 0x08:_pmode_entry ; EA xx xx xx xx 08 00

; ===========================================================================
; GDT - Global Descriptor Table (at offset 0x40)
; ===========================================================================
    times (0x40 - ($ - _boot_start)) db 0

_gdt_start:
    ; Entry 0: Null descriptor (required)
    dq 0x0000000000000000

    ; Entry 1: 32-bit Code Segment (selector 0x08)
    ; Base=0, Limit=4GB, Execute/Read, DPL=0
    dw 0xFFFF       ; Limit[15:0]
    dw 0x0000       ; Base[15:0]
    db 0x00         ; Base[23:16]
    db 0x9A         ; P=1, DPL=0, S=1, Type=1010 (code exec/read)
    db 0xCF         ; G=1, D=1, Limit[19:16]=F
    db 0x00         ; Base[31:24]

    ; Entry 2: 32-bit Data Segment (selector 0x10)
    ; Base=0, Limit=4GB, Read/Write, DPL=0
    dw 0xFFFF       ; Limit[15:0]
    dw 0x0000       ; Base[15:0]
    db 0x00         ; Base[23:16]
    db 0x92         ; P=1, DPL=0, S=1, Type=0010 (data read/write)
    db 0xCF         ; G=1, D=1, Limit[19:16]=F
    db 0x00         ; Base[31:24]

    ; Entry 3: LDT Descriptor (selector 0x18)
    ; Points to minimal LDT at 0x3000, limit=7 (one entry)
    dw 0x0007       ; Limit[15:0] = 7
    dw 0x3000       ; Base[15:0] = 0x3000
    db 0x00         ; Base[23:16] = 0
    db 0x82         ; P=1, DPL=0, S=0, Type=0010 (LDT)
    db 0x00         ; G=0, Limit[19:16]=0
    db 0x00         ; Base[31:24] = 0

    ; Entry 4: TSS Descriptor (selector 0x20)
    ; Points to minimal TSS at 0x4000, limit=103 (minimum 32-bit TSS)
    dw 0x0067       ; Limit[15:0] = 103
    dw 0x4000       ; Base[15:0] = 0x4000
    db 0x00         ; Base[23:16] = 0
    db 0x89         ; P=1, DPL=0, S=0, Type=1001 (32-bit TSS available)
    db 0x00         ; G=0, Limit[19:16]=0
    db 0x00         ; Base[31:24] = 0

_gdt_end:

_gdt_descriptor:
    dw _gdt_end - _gdt_start - 1   ; GDT limit
    dd _gdt_start                   ; GDT base

; ===========================================================================
; 32-bit Protected Mode Entry (at offset 0x70)
; ===========================================================================
    times (0x70 - ($ - _boot_start)) db 0

BITS 32
_pmode_entry:
    ; Set up data segment registers
    mov ax, 0x10
    mov ds, ax
    mov es, ax
    mov ss, ax
    mov esp, 0x8000
    ; Normalize registers for difftest (EDX is QEMU-model dependent at reset)
    xor edx, edx

    ; Fall through to test code at 0x80
    jmp _test_entry

; ===========================================================================
; Test Code Entry (at offset 0x90)
; ===========================================================================
    times (0x90 - ($ - _boot_start)) db 0

_test_entry:
; Test code follows immediately after %include of this file
