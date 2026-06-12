`timescale 1ns/1ps
module tb_latency_sweep;
    parameter integer N             = 4;
    parameter integer DUT_SELECT    = 2;
    parameter integer FIFO_DEPTH    = 4;
    parameter integer DECAY_PD      = 16;
    parameter integer STIG_W        = 4;
    parameter integer WARMUP_CYCLES = 1000;
    parameter integer MEAS_CYCLES   = 10000;

    localparam integer AW  = $clog2(N);
    localparam integer PKT = 32 + 4*AW;

    reg clk;
    reg rst;
    initial clk = 1'b0;
    always #5 clk = ~clk;

    integer cycle_cnt;
    always @(posedge clk) begin
        if (rst) cycle_cnt <= 0;
        else     cycle_cnt <= cycle_cnt + 1;
    end

    reg  [PKT-1:0] in_data  [0:N-1][0:N-1];
    reg            in_valid [0:N-1][0:N-1];
    wire           in_ready [0:N-1][0:N-1];
    wire [PKT-1:0] out_data [0:N-1][0:N-1];
    wire           out_valid[0:N-1][0:N-1];

    generate
        if (DUT_SELECT == 0) begin : dut
            noc_top_xy #(.N(N),.FIFO_DEPTH(FIFO_DEPTH)) i(
                .clk(clk),.rst(rst),
                .node_in_data(in_data),.node_in_valid(in_valid),
                .node_in_ready(in_ready),
                .node_out_data(out_data),.node_out_valid(out_valid));
        end else if (DUT_SELECT == 1) begin : dut
            noc_top_oe #(.N(N),.FIFO_DEPTH(FIFO_DEPTH)) i(
                .clk(clk),.rst(rst),
                .node_in_data(in_data),.node_in_valid(in_valid),
                .node_in_ready(in_ready),
                .node_out_data(out_data),.node_out_valid(out_valid));
        end else begin : dut
            noc_top_phantom #(.N(N),.FIFO_DEPTH(FIFO_DEPTH),
                              .DECAY_PD(DECAY_PD),.STIG_W(STIG_W)) i(
                .clk(clk),.rst(rst),
                .node_in_data(in_data),.node_in_valid(in_valid),
                .node_in_ready(in_ready),
                .node_out_data(out_data),.node_out_valid(out_valid));
        end
    endgenerate

    reg [3:0] pattern;
    reg [6:0] inj_rate;
    reg       inj_en;

    integer out_rcvd;
    integer out_sum_lat;
    integer out_max_lat;
    integer out_cnt_lat;
    integer out_sum_hop;
    integer out_cnt_hop;
    integer eff_rcvd_meas;

    reg           seen_valid [0:N-1][0:N-1];
    reg [PKT-1:0] last_data  [0:N-1][0:N-1];

    always @(posedge clk) begin : monitor_blk
        integer mi, mj, lat, dr, dc, sr, sc, h;
        if (rst) begin
            out_rcvd    <= 0;
            out_sum_lat <= 0;
            out_max_lat <= 0;
            out_cnt_lat <= 0;
            out_sum_hop <= 0;
            out_cnt_hop <= 0;
            for (mi = 0; mi < N; mi = mi + 1)
                for (mj = 0; mj < N; mj = mj + 1) begin
                    seen_valid[mi][mj] <= 1'b0;
                    last_data [mi][mj] <= {PKT{1'b0}};
                end
        end else begin
            for (mi = 0; mi < N; mi = mi + 1)
                for (mj = 0; mj < N; mj = mj + 1) begin
                    if (out_valid[mi][mj]) begin
                        dr = out_data[mi][mj][2*AW-1:AW];
                        dc = out_data[mi][mj][AW-1:0];
                        if (dr == mi && dc == mj) begin
                            if (!seen_valid[mi][mj] || (out_data[mi][mj] != last_data[mi][mj])) begin
                                out_rcvd    <= out_rcvd + 1;
                                lat          = cycle_cnt - out_data[mi][mj][PKT-1:PKT-32];
                                out_sum_lat <= out_sum_lat + lat;
                                out_cnt_lat <= out_cnt_lat + 1;
                                if (lat > out_max_lat) out_max_lat <= lat;
                                sr = out_data[mi][mj][PKT-32-1:PKT-32-AW];
                                sc = out_data[mi][mj][PKT-32-AW-1:PKT-32-2*AW];
                                h  = ((mi>sr)?(mi-sr):(sr-mi)) + ((mj>sc)?(mj-sc):(sc-mj));
                                out_sum_hop <= out_sum_hop + h;
                                out_cnt_hop <= out_cnt_hop + 1;
                            end
                            seen_valid[mi][mj] <= 1'b1;
                            last_data [mi][mj] <= out_data[mi][mj];
                        end else begin
                            seen_valid[mi][mj] <= 1'b0;
                        end
                    end else begin
                        seen_valid[mi][mj] <= 1'b0;
                    end
                end
        end
    end

    function [2*AW-1:0] bit_rev;
        input [2*AW-1:0] x;
        integer k;
        begin
            bit_rev = 0;
            for (k = 0; k < 2*AW; k = k + 1)
                bit_rev[2*AW-1-k] = x[k];
        end
    endfunction

    integer src_state [0:N-1][0:N-1];
    integer src_dr    [0:N-1][0:N-1];
    integer src_dc    [0:N-1][0:N-1];
    integer offered_total;

    always @(posedge clk) begin : inject_blk
        integer sr, sc, rnd, dr, dc, idx, rev;
        integer this_cycle_offered;
        if (rst) begin
            for (sr = 0; sr < N; sr = sr + 1)
                for (sc = 0; sc < N; sc = sc + 1) begin
                    src_state[sr][sc] <= 0;
                    src_dr   [sr][sc] <= 0;
                    src_dc   [sr][sc] <= 0;
                end
            offered_total <= 0;
        end else if (inj_en) begin
            this_cycle_offered = 0;
            for (sr = 0; sr < N; sr = sr + 1)
                for (sc = 0; sc < N; sc = sc + 1) begin
                    if (src_state[sr][sc] == 1) begin
                        if (in_ready[sr][sc])
                            src_state[sr][sc] <= 0;
                    end else begin
                        rnd = $urandom_range(0, 99);
                        if (rnd < inj_rate) begin
                            dr = 0; dc = 0;
                            case (pattern)
                                4'd0: begin dr = $urandom_range(0, N-1); dc = $urandom_range(0, N-1); end
                                4'd1: begin dr = N - 1 - sr; dc = N - 1 - sc; end
                                4'd2: begin dr = sc; dc = sr; end
                                4'd3: begin idx = sr * N + sc; rev = bit_rev(idx); dr = rev / N; dc = rev % N; end
                                4'd4: begin dr = 0; dc = 0; end
                                4'd5: begin dr = $urandom_range(0, N-1); dc = $urandom_range(0, N-1); end
                                default: begin dr = $urandom_range(0, N-1); dc = $urandom_range(0, N-1); end
                            endcase
                            src_dr   [sr][sc] <= dr;
                            src_dc   [sr][sc] <= dc;
                            src_state[sr][sc] <= 1;
                            this_cycle_offered = this_cycle_offered + 1;
                        end
                    end
                end
            offered_total <= offered_total + this_cycle_offered;
        end
    end

    always @(*) begin : drive_blk
        integer sr, sc;
        for (sr = 0; sr < N; sr = sr + 1)
            for (sc = 0; sc < N; sc = sc + 1) begin
                if (src_state[sr][sc] == 1) begin
                    in_valid[sr][sc] = 1'b1;
                    in_data [sr][sc] = {cycle_cnt[31:0],
                                        sr[AW-1:0], sc[AW-1:0],
                                        src_dr[sr][sc][AW-1:0],
                                        src_dc[sr][sc][AW-1:0]};
                end else begin
                    in_valid[sr][sc] = 1'b0;
                    in_data [sr][sc] = {PKT{1'b0}};
                end
            end
    end

    function [127:0] pat_name;
        input [3:0] pat;
        begin
            case (pat)
                4'd0: pat_name = "UniformRandom";
                4'd1: pat_name = "Complement";
                4'd2: pat_name = "Transpose";
                4'd3: pat_name = "BitReversal";
                4'd4: pat_name = "Hotspot";
                4'd5: pat_name = "Flood";
                default: pat_name = "Unknown";
            endcase
        end
    endfunction

    function [15:0] dut_name;
        input integer sel;
        begin
            case (sel)
                0: dut_name = "XY";
                1: dut_name = "OE";
                2: dut_name = "PH";
                default: dut_name = "??";
            endcase
        end
    endfunction

    integer snap_rcvd_before, snap_lat_before, snap_cnt_lat_before;
    integer snap_hop_before, snap_cnt_hop_before, snap_offered_before;
    integer snap_rcvd_after, snap_lat_after, snap_cnt_lat_after;
    integer snap_hop_after, snap_cnt_hop_after, snap_offered_after;

    integer meas_rcvd, meas_lat, meas_cnt_lat, meas_hop, meas_cnt_hop, meas_offered;
    integer tp, al, ml, ah, del;

    integer pat_idx, rate_idx;

    initial begin
        pattern = 4'd0;
        inj_rate = 7'd0;
        inj_en   = 1'b0;
        rst      = 1'b1;
        repeat(10) @(posedge clk);

        for (pat_idx = 0; pat_idx < 6; pat_idx = pat_idx + 1) begin
            for (rate_idx = 5; rate_idx <= 95; rate_idx = rate_idx + 5) begin
                pattern  = pat_idx[3:0];
                inj_rate = rate_idx[6:0];
                inj_en   = 1'b0;

                rst = 1'b1;
                repeat(10) @(posedge clk);
                rst = 1'b0;
                @(posedge clk);

                inj_en = 1'b1;
                repeat(WARMUP_CYCLES) @(posedge clk);

                @(posedge clk);
                snap_rcvd_before    = out_rcvd;
                snap_lat_before     = out_sum_lat;
                snap_cnt_lat_before = out_cnt_lat;
                snap_hop_before     = out_sum_hop;
                snap_cnt_hop_before = out_cnt_hop;
                snap_offered_before = offered_total;

                repeat(MEAS_CYCLES) @(posedge clk);

                @(posedge clk);
                snap_rcvd_after    = out_rcvd;
                snap_lat_after     = out_sum_lat;
                snap_cnt_lat_after = out_cnt_lat;
                snap_hop_after     = out_sum_hop;
                snap_cnt_hop_after = out_cnt_hop;
                snap_offered_after = offered_total;

                inj_en = 1'b0;

                repeat(5000) @(posedge clk);

                meas_rcvd    = snap_rcvd_after    - snap_rcvd_before;
                meas_lat     = snap_lat_after     - snap_lat_before;
                meas_cnt_lat = snap_cnt_lat_after - snap_cnt_lat_before;
                meas_hop     = snap_hop_after     - snap_hop_before;
                meas_cnt_hop = snap_cnt_hop_after - snap_cnt_hop_before;
                meas_offered = snap_offered_after - snap_offered_before;

                tp = ((N*N) * MEAS_CYCLES > 0) ? (meas_rcvd * 1000) / ((N*N) * MEAS_CYCLES) : 0;
                al = (meas_cnt_lat > 0) ? (meas_lat * 10) / meas_cnt_lat : 0;
                ml = out_max_lat;
                ah = (meas_cnt_hop > 0) ? (meas_hop * 10) / meas_cnt_hop : 0;

                eff_rcvd_meas = meas_rcvd;
                if (eff_rcvd_meas > meas_offered) eff_rcvd_meas = meas_offered;

                del = (meas_offered > 0) ? (eff_rcvd_meas * 100) / meas_offered : 0;
                if (del > 100) del = 100;

                $display("SWEEP,N=%0d,DUT=%0s,Pattern=%0s,InjRatePct=%0d,Offered=%0d,Rcvd=%0d,DelivPct=%0d,TP_milli=%0d,AvgLat_deci=%0d,MaxLat=%0d,AvgHop_deci=%0d",
                         N, dut_name(DUT_SELECT), pat_name(pattern),
                         rate_idx, meas_offered, eff_rcvd_meas, del,
                         tp, al, ml, ah);
            end
        end

        $display("DONE");
        $finish;
    end

    initial begin
        #2000000000;
        $display("WATCHDOG");
        $finish;
    end
endmodule