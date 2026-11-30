; SPDX-FileCopyrightText: 2026 CoreTensor Inc.
; SPDX-License-Identifier: CERN-OHL-P-2.0
;
; Test program for FPU microsequencer
; Simple add operation: OUT = A + B

ENTRY:
    LOAD R0, A          ; Load input A
    LOAD R1, B          ; Load input B
    ADD  R2, R0, R1     ; R2 = R0 + R1
    LOAD OUT, R2        ; Output result
    DONE                ; Complete
