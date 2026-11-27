/*
 * Copyright (c) 2026 Pedro Rito
 * SPDX-License-Identifier: Apache-2.0
 *
 * Author: Pedro Rito. Design generated with AI assistance using Grok Bot.
 *
 * Tiny Tapeout SKY130 1x1 — 4-band graphic audio equalizer.
 * Top module: tt_um_pedrorito_eq
 *
 *   ui_in[3:0]  — band enables (several at once; all on = passthrough)
 *   uo_out      — 7-seg volume 1-9 (blank if quiet): [6:0]=a-g, [7]=dp
 *   uio         — Digilent Pmod I2S2 (see pinout in info.yaml)
 *
 * Clock: 25 MHz. Sample rate fs = 25e6/512 = 48.828125 kHz.
 */

`default_nettype none

`ifndef EW
`define EW 10
`endif

module tt_um_pedrorito_eq (
    input  wire [7:0] ui_in,
    output wire [7:0] uo_out,
    input  wire [7:0] uio_in,
    output wire [7:0] uio_out,
    output wire [7:0] uio_oe,
    input  wire       ena,
    input  wire       clk,
    input  wire       rst_n
);
    // Pmod I2S2: [0] DAC MCLK  [1] DAC LRCK  [2] DAC SCLK  [3] DAC SDIN
    //            [4] ADC MCLK  [5] ADC LRCK  [6] ADC SCLK  [7] ADC SDOUT (in)
    assign uio_oe = 8'b01111111;

    wire mclk, lrck, sclk, dac_sdin;
    assign uio_out = {1'b0, sclk, lrck, mclk, dac_sdin, sclk, lrck, mclk};

    wire signed [15:0] rx_mono;
    wire [15:0]        y_out;
    wire               sample_tick;
    wire [3:0]         vol;

    i2s_phy u_i2s (
        .clk(clk),
        .rst_n(rst_n),
        .adc_sdout(uio_in[7]),
        .dac_sample(y_out),
        .mclk(mclk),
        .lrck(lrck),
        .sclk(sclk),
        .dac_sdin(dac_sdin),
        .rx_mono(rx_mono),
        .sample_tick(sample_tick)
    );

    eq_core #(.EW(`EW)) u_eq (
        .clk(clk),
        .rst_n(rst_n),
        .sample_tick(sample_tick),
        .x_in(rx_mono),
        .enable(ui_in[3:0]),
        .y_out(y_out),
        .vol(vol)
    );

    // 7-seg: [0]a [1]b [2]c [3]d [4]e [5]f [6]g [7]dp, active high.
    // Volume 1-9; 0 / silence is blank. Decimal point off.
    reg [6:0] segs;
    always @(*) begin
        case (vol)
            4'd1: segs = 7'b0000110;
            4'd2: segs = 7'b1011011;
            4'd3: segs = 7'b1001111;
            4'd4: segs = 7'b1100110;
            4'd5: segs = 7'b1101101;
            4'd6: segs = 7'b1111101;
            4'd7: segs = 7'b0000111;
            4'd8: segs = 7'b1111111;
            4'd9: segs = 7'b1101111;
            default: segs = 7'b0000000;
        endcase
    end
    assign uo_out = {1'b0, segs};

    wire _unused = &{ena, uio_in[6:0], ui_in[7:4], sample_tick};
endmodule

`default_nettype wire
