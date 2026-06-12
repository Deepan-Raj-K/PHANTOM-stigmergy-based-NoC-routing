`timescale 1ns/1ps
module tb_mesh_concurrent;
    parameter integer N          = 4;
    parameter integer DUT_SELECT = 0;
    parameter integer FIFO_DEPTH = 4;
    parameter integer DECAY_PD   = 16;
    parameter integer STIG_W     = 4;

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
            noc_top_xy #(.N(N), .FIFO_DEPTH(FIFO_DEPTH)) i(
                .clk(clk), .rst(rst),
                .node_in_data(in_data), .node_in_valid(in_valid),
                .node_in_ready(in_ready),
                .node_out_data(out_data), .node_out_valid(out_valid)
            );
        end else if (DUT_SELECT == 1) begin : dut
            noc_top_oe #(.N(N), .FIFO_DEPTH(FIFO_DEPTH)) i(
                .clk(clk), .rst(rst),
                .node_in_data(in_data), .node_in_valid(in_valid),
                .node_in_ready(in_ready),
                .node_out_data(out_data), .node_out_valid(out_valid)
            );
        end else begin : dut
            noc_top_phantom #(.N(N), .FIFO_DEPTH(FIFO_DEPTH),
                              .DECAY_PD(DECAY_PD), .STIG_W(STIG_W)) i(
                .clk(clk), .rst(rst),
                .node_in_data(in_data), .node_in_valid(in_valid),
                .node_in_ready(in_ready),
                .node_out_data(out_data), .node_out_valid(out_valid)
            );
        end
    endgenerate

    reg [3:0] pattern;

    integer out_rcvd;
    integer out_sum_lat;
    integer out_max_lat;
    integer out_cnt_lat;
    integer out_sum_hop;
    integer out_cnt_hop;
    integer eff_rcvd;

    reg           seen_valid [0:N-1][0:N-1];
    reg [PKT-1:0] last_data  [0:N-1][0:N-1];

    always @(posedge clk) begin : monitor_blk
        integer mi, mj;
        integer lat, dr, dc, sr, sc, h;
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
                                out_rcvd <= out_rcvd + 1;
                                lat = cycle_cnt - out_data[mi][mj][PKT-1:PKT-32];
                                out_sum_lat <= out_sum_lat + lat;
                                out_cnt_lat <= out_cnt_lat + 1;
                                if (lat > out_max_lat) out_max_lat <= lat;
                                sr = out_data[mi][mj][PKT-32-1:PKT-32-AW];
                                sc = out_data[mi][mj][PKT-32-AW-1:PKT-32-2*AW];
                                h  = ((mi > sr) ? (mi - sr) : (sr - mi)) +
                                     ((mj > sc) ? (mj - sc) : (sc - mj));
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

    integer in_pkt [0:N-1][0:N-1];

    always @(posedge clk) begin : inject_blk
        integer sr, sc;
        if (rst) begin
            for (sr = 0; sr < N; sr = sr + 1)
                for (sc = 0; sc < N; sc = sc + 1)
                    in_pkt[sr][sc] <= 0;
        end else begin
            for (sr = 0; sr < N; sr = sr + 1)
                for (sc = 0; sc < N; sc = sc + 1) begin
                    if (in_pkt[sr][sc] == 0)
                        in_pkt[sr][sc] <= 1;
                    else if (in_pkt[sr][sc] <= N*N && in_ready[sr][sc])
                        in_pkt[sr][sc] <= in_pkt[sr][sc] + 1;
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

    always @(*) begin : drive_blk
        integer sr, sc, pkt_idx, dr, dc, idx, rev;
        for (sr = 0; sr < N; sr = sr + 1)
            for (sc = 0; sc < N; sc = sc + 1) begin
                pkt_idx = in_pkt[sr][sc];
                dr = 0;
                dc = 0;
                if (pkt_idx >= 1 && pkt_idx <= N*N) begin
                    case (pattern)
                        4'd0: begin
                            dr = (pkt_idx - 1) / N;
                            dc = (pkt_idx - 1) % N;
                        end
                        4'd1: begin
                            dr = (pkt_idx - 1) / N;
                            dc = (pkt_idx - 1) % N;
                        end
                        4'd2: begin
                            dr = 0;
                            dc = 0;
                        end
                        4'd3: begin
                            dr = N - 1 - sr;
                            dc = N - 1 - sc;
                        end
                        4'd4: begin
                            dr = sc;
                            dc = sr;
                        end
                        4'd5: begin
                            idx = sr * N + sc;
                            rev = bit_rev(idx);
                            dr  = rev / N;
                            dc  = rev % N;
                        end
                        default: begin
                            dr = (pkt_idx - 1) / N;
                            dc = (pkt_idx - 1) % N;
                        end
                    endcase
                    in_valid[sr][sc] = 1'b1;
                    in_data [sr][sc] = {cycle_cnt[31:0],
                                        sr[AW-1:0], sc[AW-1:0],
                                        dr[AW-1:0], dc[AW-1:0]};
                end else begin
                    in_valid[sr][sc] = 1'b0;
                    in_data [sr][sc] = {PKT{1'b0}};
                end
            end
    end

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

    integer expected;
    integer wait_cyc;
    integer al, ml, tp, ah, del;
    integer test_start_cyc;

    initial begin
        pattern = 4'd0;
        rst = 1'b1;
        repeat(10) @(posedge clk);
        rst = 1'b0;
        @(posedge clk);
        test_start_cyc = cycle_cnt;

        expected = N*N*N*N;
        wait_cyc = 0;
        while (out_rcvd < expected && wait_cyc < 500000) begin
            @(posedge clk);
            wait_cyc = wait_cyc + 1;
        end

        repeat(500) @(posedge clk);

        eff_rcvd = out_rcvd;
        if (eff_rcvd > expected) eff_rcvd = expected;

        al  = (out_cnt_lat > 0) ? (out_sum_lat * 10) / out_cnt_lat : 0;
        ml  = out_max_lat;
        tp  = (cycle_cnt > test_start_cyc) ? (eff_rcvd * 1000) / (cycle_cnt - test_start_cyc) : 0;
        ah  = (out_cnt_hop > 0) ? (out_sum_hop * 10) / out_cnt_hop : 0;
        del = (expected > 0) ? (eff_rcvd * 100) / expected : 0;
        if (del > 100) del = 100;

        $display("CSV,N=%0d,DUT=%0s,Phase=Concurrent,Sent=%0d,Rcvd=%0d,DelivPct=%0d,TotCyc=%0d,TP_milli=%0d,AvgLat_deci=%0d,MaxLat=%0d,AvgHop_deci=%0d",
                 N, dut_name(DUT_SELECT), expected, eff_rcvd, del,
                 (cycle_cnt - test_start_cyc), tp, al, ml, ah);

        $display("DONE");
        $finish;
    end

    initial begin
        #500000000;
        $display("WATCHDOG");
        $finish;
    end
endmodule