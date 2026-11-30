# SPDX-FileCopyrightText: 2026 CoreTensor Inc.
# SPDX-License-Identifier: CERN-OHL-P-2.0
#
# jg86 (i686) FPGA minimal test — 16-bit real mode
# Assembler: i686-linux-gnu-as --32 (.code16 directive handles 16-bit encoding)
#
# Boot ROM layout (4KB at 0xFFFF0000):
#   0x000: _start — boot canary + knight rider LED sweep
#   0xFF0: reset vector — jmp _start (near jump within CS.base)
#
# I/O port 0x80 (POST diagnostic) → 8-bit LED register in board wrapper
# LEDs are active-low in hardware; board wrapper inverts.
# Software writes desired pattern directly (1 = LED on).

    .code16
    .text

    .globl _start

# =========================================================================
# Entry point (ROM offset 0x000)
# =========================================================================
_start:
    cli

    # --- Boot canary: all data LEDs on (0x7F = bits 6:0) ---
    mov     $0x80, %dx
    mov     $0x7F, %al
    out     %al, (%dx)

    # Delay ~500ms at 15 MHz
    mov     $0x250000, %ecx
1:  dec     %ecx
    jnz     1b

    # --- Knight rider sweep (back and forth forever) ---
sweep:
    # Forward sweep: LED0 → LED6
    mov     $0x01, %bl          # current LED bit
forward:
    mov     %bl, %al
    out     %al, (%dx)          # dx still 0x80

    # Delay ~100ms
    mov     $0x0B0000, %ecx
2:  dec     %ecx
    jnz     2b

    shl     $1, %bl
    cmp     $0x40, %bl          # reached LED6?
    jbe     forward

    # Reverse sweep: LED6 → LED0
    mov     $0x40, %bl
reverse:
    mov     %bl, %al
    out     %al, (%dx)

    # Delay ~100ms
    mov     $0x0B0000, %ecx
3:  dec     %ecx
    jnz     3b

    shr     $1, %bl
    cmp     $0x01, %bl
    jae     reverse

    jmp     sweep

# =========================================================================
# Reset vector (ROM offset 0xFF0 → physical 0xFFFFFFF0)
# Near jump stays within CS.base=0xFFFF0000
# =========================================================================
    .org 0xFF0
reset_vector:
    jmp     _start
