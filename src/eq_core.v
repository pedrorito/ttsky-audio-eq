/*
 * Copyright (c) 2026 Pedro Rito
 * SPDX-License-Identifier: Apache-2.0
 *
 * 4-band complementary 1st-order IIR graphic EQ, multiplierless (shift-add),
 * one shared add/sub. Internal width EW (default 12). The mixed result is
 * left-justified into a 16-bit I2S word.
 *
 * Splits (fs = 48.828125 kHz): k=6,3,1
 *   (~122 Hz, ~1.04 kHz, ~5.39 kHz)
 * Bands: low / low-mid / high-mid / high. All enables on => passthrough.
 *
 * Volume: 16-bit peak envelope of the output (abs + slow decay),
 * log-mapped by highest set bit: bit15->9 ... bit7->1, else 0 (blank).
 */

`default_nettype none

`ifndef EW
`define EW 12
`endif

module eq_core #(
    parameter integer EW = `EW,
    parameter integer NS = 3,
    parameter integer NB = 4
) (
    input  wire               clk,
    input  wire               rst_n,
    input  wire               sample_tick,
    input  wire signed [15:0] x_in,
    input  wire [NB-1:0]      enable,
    output reg  [15:0]        y_out,
    output reg  [3:0]         vol
);
    localparam [3:0]
        ST_IDLE  = 4'd0,
        ST_FSUB  = 4'd1,
        ST_FADD  = 4'd2,
        ST_MBAND = 4'd3,
        ST_MADD  = 4'd4,
        ST_ENV   = 4'd5;

    function automatic [2:0] k_of;
        input [1:0] i;
        begin
            case (i)
                2'd0: k_of = 3'd6;
                2'd1: k_of = 3'd3;
                default: k_of = 3'd1;
            endcase
        end
    endfunction

    function automatic signed [EW-1:0] shk;
        input signed [EW-1:0] d;
        input [1:0] i;
        begin
            case (k_of(i))
                3'd1: shk = d >>> 1;
                3'd3: shk = d >>> 3;
                default: shk = d >>> 6;
            endcase
        end
    endfunction

    function automatic [15:0] abs16;
        input [15:0] v;
        begin
            abs16 = v[15] ? ((~v) + 16'd1) : v;
        end
    endfunction

    // bit15->9, bit14->8, ... bit7->1, else 0
    function automatic [3:0] vol_of;
        input [15:0] e;
        begin
            casez (e)
                16'b1??????????????? : vol_of = 4'd9;
                16'b01?????????????? : vol_of = 4'd8;
                16'b001????????????? : vol_of = 4'd7;
                16'b0001???????????? : vol_of = 4'd6;
                16'b00001??????????? : vol_of = 4'd5;
                16'b000001?????????? : vol_of = 4'd4;
                16'b0000001????????? : vol_of = 4'd3;
                16'b00000001???????? : vol_of = 4'd2;
                16'b000000001??????? : vol_of = 4'd1;
                default              : vol_of = 4'd0;
            endcase
        end
    endfunction

    reg [3:0]         st;
    reg [1:0]         idx;
    reg signed [EW-1:0] x_s, acc, t;
    reg signed [EW-1:0] y [0:NS-1];
    reg [15:0]        env;
    reg [7:0]         decay_div;

    reg  signed [EW-1:0] op_a, op_b;
    reg                  op_sub;
    wire signed [EW-1:0] sum = op_a + (op_sub ? ~op_b : op_b)
                              + $signed({{(EW-1){1'b0}}, op_sub});

    wire signed [EW-1:0] y_i  = y[idx];
    wire signed [EW-1:0] y_im = (idx == 2'd0) ? {EW{1'b0}} : y[idx - 2'd1];
    wire signed [EW-1:0] y_hi = y[NS-1];

    always @(*) begin
        op_a   = {EW{1'b0}};
        op_b   = {EW{1'b0}};
        op_sub = 1'b0;
        case (st)
            ST_FSUB: begin
                op_a = x_s; op_b = y_i; op_sub = 1'b1;
            end
            ST_FADD: begin
                op_a = y_i; op_b = shk(acc, idx);
            end
            ST_MBAND: begin
                if (idx == 2'd3) begin
                    op_a = x_s; op_b = y_hi; op_sub = 1'b1;
                end else begin
                    op_a = y_i; op_b = y_im; op_sub = 1'b1;
                end
            end
            ST_MADD: begin
                op_a = acc; op_b = enable[idx] ? t : {EW{1'b0}};
            end
            default: ;
        endcase
    end

    integer j;
    always @(posedge clk) begin
        if (!rst_n) begin
            st        <= ST_IDLE;
            idx       <= 2'd0;
            x_s       <= {EW{1'b0}};
            acc       <= {EW{1'b0}};
            t         <= {EW{1'b0}};
            env       <= 16'd0;
            decay_div <= 8'd0;
            y_out     <= 16'd0;
            vol       <= 4'd0;
            for (j = 0; j < NS; j = j + 1) y[j] <= {EW{1'b0}};
        end else case (st)
            ST_IDLE: if (sample_tick) begin
                x_s <= x_in[15 -: EW];
                idx <= 2'd0;
                acc <= {EW{1'b0}};
                st  <= ST_FSUB;
            end
            ST_FSUB: begin
                acc <= sum;
                st  <= ST_FADD;
            end
            ST_FADD: begin
                y[idx] <= sum;
                if (idx == 2'd2) begin
                    idx <= 2'd0;
                    acc <= {EW{1'b0}};
                    st  <= ST_MBAND;
                end else begin
                    idx <= idx + 2'd1;
                    st  <= ST_FSUB;
                end
            end
            ST_MBAND: begin
                t  <= (idx == 2'd0) ? y[0] : sum;
                st <= ST_MADD;
            end
            ST_MADD: begin
                acc <= sum;
                if (idx == 2'd3) begin
                    y_out <= {sum, {(16-EW){1'b0}}};
                    st    <= ST_ENV;
                end else begin
                    idx <= idx + 2'd1;
                    st  <= ST_MBAND;
                end
            end
            ST_ENV: begin
                // y_out holds the new sample (left-justified). Peak hold
                // with a slow decay: every 256 samples, env -= env>>4
                // (time constant ~84 ms at 48.8 kHz).
                begin : env_upd
                    reg [15:0] a, nxt, dcy;
                    a   = abs16(y_out);
                    dcy = env >> 4;
                    if (dcy == 16'd0) dcy = 16'd1;
                    if (a > env) nxt = a;
                    else if (decay_div == 8'd0) nxt = (env > dcy) ? (env - dcy) : 16'd0;
                    else nxt = env;
                    env       <= nxt;
                    vol       <= vol_of(nxt);
                    decay_div <= decay_div + 8'd1;
                end
                st <= ST_IDLE;
            end
            default: st <= ST_IDLE;
        endcase
    end
endmodule

`default_nettype wire
