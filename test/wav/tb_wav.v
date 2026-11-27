`default_nettype none
`timescale 1ns / 1ns

/*
 * Copyright (c) 2026 Pedro Rito
 * SPDX-License-Identifier: Apache-2.0
 *
 * Author: Pedro Rito. Design generated with AI assistance using Grok Bot.
 *
 * File-driven I2S testbench for WAV simulation. Bit-bangs the real uio
 * I2S pins (same slot timing as test/test.py) so the run stays in Verilog
 * and is much faster than a cocotb-per-clock loop.
 *
 * Plusargs:
 *   +IN=in.hex     input samples, one signed 16-bit hex word per line
 *   +OUT=out.hex   output samples, same format
 *   +VOL=vol.txt   optional per-sample 7-seg volume (0-9)
 *   +UI=15         ui_in[3:0] band enables as an integer (15 = all on)
 *   +N=nnn         number of input samples (default: all of IN)
 *   +WAVES         dump waves.fst (slow and large; off by default)
 */

module tb_wav;

    reg clk = 1'b0;
    always #20 clk = ~clk; // 25 MHz, 40 ns period

    reg rst_n = 1'b0;
    reg ena   = 1'b1;
    reg  [7:0] ui_in  = 8'd0;
    reg  [7:0] uio_in = 8'd0;
    wire [7:0] uo_out;
    wire [7:0] uio_out;
    wire [7:0] uio_oe;

    tt_um_pedrorito_eq dut (
        .ui_in  (ui_in),
        .uo_out (uo_out),
        .uio_in (uio_in),
        .uio_out(uio_out),
        .uio_oe (uio_oe),
        .ena    (ena),
        .clk    (clk),
        .rst_n  (rst_n)
    );

    wire lrck = uio_out[1];
    wire sclk = uio_out[2];
    wire sdin = uio_out[3];

    function automatic [3:0] vol_of;
        input [7:0] uo;
        begin
            case (uo[6:0])
                7'b0000110: vol_of = 4'd1;
                7'b1011011: vol_of = 4'd2;
                7'b1001111: vol_of = 4'd3;
                7'b1100110: vol_of = 4'd4;
                7'b1101101: vol_of = 4'd5;
                7'b1111101: vol_of = 4'd6;
                7'b0000111: vol_of = 4'd7;
                7'b1111111: vol_of = 4'd8;
                7'b1101111: vol_of = 4'd9;
                default:    vol_of = 4'd0;
            endcase
        end
    endfunction

    integer fin, fout, fvol, n_want, n_sent, n_written, n_frame, slot, rec, status;
    integer have_vol, ui_val, eof_seen;
    reg [8*256-1:0] in_path, out_path, vol_path;
    reg signed [15:0] in_s, cap_l, cap_r;

    initial begin
        in_path  = "in.hex";
        out_path = "out.hex";
        vol_path = "";
        ui_val   = 15;
        n_want   = -1;
        have_vol = 0;

        status = $value$plusargs("IN=%s", in_path);
        status = $value$plusargs("OUT=%s", out_path);
        if ($value$plusargs("VOL=%s", vol_path)) have_vol = 1;
        status = $value$plusargs("UI=%d", ui_val);
        status = $value$plusargs("N=%d", n_want);
        if ($test$plusargs("WAVES")) begin
            $dumpfile("waves.fst");
            $dumpvars(0, tb_wav);
        end

        ui_in  = {4'd0, ui_val[3:0]};
        uio_in = 8'd0;
        rst_n  = 1'b0;
        repeat (8) @(posedge clk);
        rst_n  = 1'b1;
        repeat (2) @(posedge clk);

        fin = $fopen(in_path, "r");
        if (fin == 0) begin
            $display("ERROR: cannot open input %0s", in_path);
            $finish;
        end
        fout = $fopen(out_path, "w");
        if (fout == 0) begin
            $display("ERROR: cannot open output %0s", out_path);
            $finish;
        end
        if (have_vol) begin
            fvol = $fopen(vol_path, "w");
            if (fvol == 0) begin
                $display("ERROR: cannot open volume log %0s", vol_path);
                $finish;
            end
            $fwrite(fvol, "index\tvolume\n");
        end

        n_sent    = 0;
        n_written = 0;
        n_frame   = 0;
        eof_seen  = 0;

        @(negedge lrck);

        // The EQ presents input sample i on I2S frame i+1, same as test/test.py.
        while (!eof_seen || (n_written < n_sent)) begin
            in_s = 16'sd0;
            if (!eof_seen && (n_want < 0 || n_sent < n_want)) begin
                status = $fscanf(fin, "%h\n", in_s);
                if (status == 1) begin
                    n_sent = n_sent + 1;
                end else begin
                    in_s = 16'sd0;
                    eof_seen = 1;
                end
            end else begin
                eof_seen = 1;
            end

            cap_l = 16'sd0;
            cap_r = 16'sd0;
            for (slot = 0; slot < 64; slot = slot + 1) begin
                rec = 0;
                if (slot >= 1 && slot <= 16)
                    rec = in_s[16 - slot];
                else if (slot >= 33 && slot <= 48)
                    rec = in_s[16 - (slot - 32)];
                uio_in[7] = rec[0];
                @(posedge sclk);
                if (slot >= 1 && slot <= 16)
                    cap_l = {cap_l[14:0], sdin};
                else if (slot >= 33 && slot <= 48)
                    cap_r = {cap_r[14:0], sdin};
                if (slot < 63)
                    @(negedge sclk);
            end

            if (n_frame > 0 && n_written < n_sent) begin
                $fwrite(fout, "%04x\n", cap_l[15:0]);
                if (have_vol)
                    $fwrite(fvol, "%0d\t%0d\n", n_written, vol_of(uo_out));
                n_written = n_written + 1;
            end

            n_frame = n_frame + 1;
            @(negedge lrck);
        end

        $display("WAV TB done: sent=%0d written=%0d ui=%0d frames=%0d",
                 n_sent, n_written, ui_val[3:0], n_frame);
        $fclose(fin);
        $fclose(fout);
        if (have_vol) $fclose(fvol);
        $finish;
    end
endmodule

`default_nettype wire
