/*
 * Copyright (c) 2026 Pedro Rito
 * SPDX-License-Identifier: Apache-2.0
 *
 * Author: Pedro Rito. Design generated with AI assistance using Grok Bot.
 *
 * I2S master for the Digilent Pmod I2S2 (CS4344 DAC + CS5343 ADC).
 * clk is assumed 25 MHz:
 *   MCLK = clk/2     = 12.5 MHz  = 256*fs
 *   SCLK = clk/8     = 3.125 MHz =  64*fs
 *   LRCK = clk/512   = 48.828125 kHz
 * 16-bit samples, standard I2S (1-SCLK delay), 32-bit slots.
 * Mono = (L+R)/2; the same sample is sent on both TX channels.
 */

`default_nettype none

module i2s_phy (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        adc_sdout,
    input  wire [15:0] dac_sample,
    output wire        mclk,
    output wire        lrck,
    output wire        sclk,
    output reg         dac_sdin,
    output reg  signed [15:0] rx_mono,
    output reg         sample_tick
);
    reg [8:0] cnt;
    always @(posedge clk) begin
        if (!rst_n) cnt <= 9'd0;
        else        cnt <= cnt + 9'd1;
    end

    assign mclk = cnt[0];
    assign sclk = cnt[2];
    assign lrck = cnt[8];

    wire sclk_rise = (cnt[2:0] == 3'd4);
    wire sclk_fall = (cnt[2:0] == 3'd0);
    wire [5:0] slot = cnt[8:3]; // 0..63 SCLK periods per frame

    reg [15:0] rx_sr, rx_l, tx_sr;
    wire signed [15:0] rx_r_w  = $signed({rx_sr[14:0], adc_sdout});
    wire signed [16:0] rx_sum  = $signed({rx_l[15], rx_l}) + $signed({rx_r_w[15], rx_r_w});

    always @(posedge clk) begin
        if (!rst_n) begin
            rx_sr       <= 16'd0;
            rx_l        <= 16'd0;
            tx_sr       <= 16'd0;
            rx_mono     <= 16'sd0;
            dac_sdin    <= 1'b0;
            sample_tick <= 1'b0;
        end else begin
            sample_tick <= 1'b0;
            if (sclk_rise) begin
                if ((slot >= 6'd1 && slot <= 6'd16) || (slot >= 6'd33 && slot <= 6'd48))
                    rx_sr <= {rx_sr[14:0], adc_sdout};
                if (slot == 6'd16)
                    rx_l <= {rx_sr[14:0], adc_sdout};
                if (slot == 6'd48) begin
                    // 17-bit (L+R) before >>1: a 16-bit add overflows when
                    // both channels are correlated and |L|+|R| > 32767
                    // (the WAV bench sends the same mono sample on L and R,
                    // so that wraps at ±16384 / -6 dBFS and sounds like noise).
                    rx_mono     <= rx_sum[16:1];
                    sample_tick <= 1'b1;
                end
            end
            if (sclk_fall) begin
                // I2S 1-SCLK delay: load on slot 0/32, first data bit on slot 1/33.
                if (slot == 6'd0 || slot == 6'd32) begin
                    tx_sr    <= dac_sample;
                    dac_sdin <= 1'b0;
                end else if ((slot >= 6'd1 && slot <= 6'd16) ||
                             (slot >= 6'd33 && slot <= 6'd48)) begin
                    dac_sdin <= tx_sr[15];
                    tx_sr    <= {tx_sr[14:0], 1'b0};
                end else begin
                    dac_sdin <= 1'b0;
                end
            end
        end
    end
endmodule

`default_nettype wire
