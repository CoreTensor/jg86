/*
 * SPDX-FileCopyrightText: 2026 CoreTensor Inc.
 * SPDX-License-Identifier: CERN-OHL-S-2.0
 */

/* jg86 (i686) ECP5 boot ROM linker script
 *
 * .text at 0x0000 — raw ROM image (4KB).
 * Reset vector at offset 0xFF0 maps to physical 0xFFFFFFF0.
 * Boot ROM is mapped at 0xFFFF0000 (64KB alias, 4KB actual).
 */
ENTRY(_start)

SECTIONS {
    . = 0x0000;
    .text : { *(.text) *(.text.*) }
}
