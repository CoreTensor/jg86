// SPDX-FileCopyrightText: 2026 CoreTensor Inc.
// SPDX-License-Identifier: CERN-OHL-P-2.0
//
// jg86 (i686) ECP5 PLL wrapper — Yosys synthesis glue only (not RTL source)
// GHDL's synthesis plugin crashes on ECP5 PLL hard macros, so the
// PLL must be added at the Yosys level.
//
// PLL: 12 MHz -> 15 MHz
// f_pfd = 12/4 = 3 MHz, f_vco = 3 * 5 * 40 = 600 MHz, f_out = 600/40 = 15 MHz

module jg86_ecp5_top (
    input  wire       clk_i,
    output wire [7:0] led_o
);
    wire sys_clk;
    wire pll_lock;

    EHXPLLL #(
        .PLLRST_ENA      ("DISABLED"),
        .INTFB_WAKE      ("DISABLED"),
        .STDBY_ENABLE    ("DISABLED"),
        .DPHASE_SOURCE   ("DISABLED"),
        .OUTDIVIDER_MUXA ("DIVA"),
        .OUTDIVIDER_MUXB ("DIVB"),
        .OUTDIVIDER_MUXC ("DIVC"),
        .OUTDIVIDER_MUXD ("DIVD"),
        .CLKI_DIV        (4),
        .CLKFB_DIV       (5),
        .CLKOP_DIV       (40),
        .CLKOP_ENABLE    ("ENABLED"),
        .CLKOP_CPHASE    (39),
        .CLKOP_FPHASE    (0),
        .FEEDBK_PATH     ("CLKOP"),
        .CLKOS_ENABLE    ("DISABLED"),
        .CLKOS_DIV       (1),
        .CLKOS_CPHASE    (0),
        .CLKOS_FPHASE    (0),
        .CLKOS2_ENABLE   ("DISABLED"),
        .CLKOS2_DIV      (1),
        .CLKOS2_CPHASE   (0),
        .CLKOS2_FPHASE   (0),
        .CLKOS3_ENABLE   ("DISABLED"),
        .CLKOS3_DIV      (1),
        .CLKOS3_CPHASE   (0),
        .CLKOS3_FPHASE   (0)
    ) u_pll (
        .CLKI         (clk_i),
        .CLKFB        (sys_clk),
        .RST          (1'b0),
        .STDBY        (1'b0),
        .PLLWAKESYNC  (1'b0),
        .PHASESEL1    (1'b0),
        .PHASESEL0    (1'b0),
        .PHASEDIR     (1'b0),
        .PHASESTEP    (1'b0),
        .PHASELOADREG (1'b0),
        .ENCLKOP      (1'b1),
        .ENCLKOS      (1'b0),
        .ENCLKOS2     (1'b0),
        .ENCLKOS3     (1'b0),
        .CLKOP        (sys_clk),
        .CLKOS        (),
        .CLKOS2       (),
        .CLKOS3       (),
        .LOCK         (pll_lock),
        .INTLOCK      (),
        .REFCLK       (),
        .CLKINTFB     ()
    );

    // VHDL SoC Core (elaborated by GHDL, renamed by Yosys)
    jg86_ecp5_core u_core (
        .sys_clk  (sys_clk),
        .pll_lock (pll_lock),
        .led_o    (led_o)
    );

endmodule
