`timescale 1ns/1ps
module tb_mesh_compare;
    parameter integer N          = 4;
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

    wire           in_rdy_0  [0:N-1][0:N-1];
    wire [PKT-1:0] out_d_0   [0:N-1][0:N-1];
    wire           out_v_0   [0:N-1][0:N-1];
    noc_top_xy #(.N(N),.FIFO_DEPTH(FIFO_DEPTH)) dut0(
        .clk(clk),.rst(rst),
        .node_in_data(in_data),.node_in_valid(in_valid),
        .node_in_ready(in_rdy_0),
        .node_out_data(out_d_0),.node_out_valid(out_v_0));

    wire           in_rdy_1  [0:N-1][0:N-1];
    wire [PKT-1:0] out_d_1   [0:N-1][0:N-1];
    wire           out_v_1   [0:N-1][0:N-1];
    noc_top_oe #(.N(N),.FIFO_DEPTH(FIFO_DEPTH)) dut1(
        .clk(clk),.rst(rst),
        .node_in_data(in_data),.node_in_valid(in_valid),
        .node_in_ready(in_rdy_1),
        .node_out_data(out_d_1),.node_out_valid(out_v_1));

    wire           in_rdy_2  [0:N-1][0:N-1];
    wire [PKT-1:0] out_d_2   [0:N-1][0:N-1];
    wire           out_v_2   [0:N-1][0:N-1];
    noc_top_phantom #(.N(N),.FIFO_DEPTH(FIFO_DEPTH),
                      .DECAY_PD(DECAY_PD),.STIG_W(STIG_W)) dut2(
        .clk(clk),.rst(rst),
        .node_in_data(in_data),.node_in_valid(in_valid),
        .node_in_ready(in_rdy_2),
        .node_out_data(out_d_2),.node_out_valid(out_v_2));

    integer rcvd_0, sum_lat_0, max_lat_0, cnt_lat_0, sum_hop_0, cnt_hop_0;
    integer rcvd_1, sum_lat_1, max_lat_1, cnt_lat_1, sum_hop_1, cnt_hop_1;
    integer rcvd_2, sum_lat_2, max_lat_2, cnt_lat_2, sum_hop_2, cnt_hop_2;
    integer eff_rcvd_0, eff_rcvd_1, eff_rcvd_2;

    reg           seen_v_0 [0:N-1][0:N-1]; reg [PKT-1:0] last_d_0 [0:N-1][0:N-1];
    reg           seen_v_1 [0:N-1][0:N-1]; reg [PKT-1:0] last_d_1 [0:N-1][0:N-1];
    reg           seen_v_2 [0:N-1][0:N-1]; reg [PKT-1:0] last_d_2 [0:N-1][0:N-1];

    always @(posedge clk) begin : mon0
        integer mi, mj, lat, dr, dc, sr, sc, h;
        if (rst) begin
            rcvd_0 <= 0; sum_lat_0 <= 0; max_lat_0 <= 0; cnt_lat_0 <= 0; sum_hop_0 <= 0; cnt_hop_0 <= 0;
            for (mi=0; mi<N; mi=mi+1) for (mj=0; mj<N; mj=mj+1) begin seen_v_0[mi][mj] <= 0; last_d_0[mi][mj] <= 0; end
        end else begin
            for (mi=0; mi<N; mi=mi+1) for (mj=0; mj<N; mj=mj+1) begin
                if (out_v_0[mi][mj]) begin
                    dr = out_d_0[mi][mj][2*AW-1:AW]; dc = out_d_0[mi][mj][AW-1:0];
                    if (dr == mi && dc == mj) begin
                        if (!seen_v_0[mi][mj] || (out_d_0[mi][mj] != last_d_0[mi][mj])) begin
                            rcvd_0 <= rcvd_0 + 1;
                            lat = cycle_cnt - out_d_0[mi][mj][PKT-1:PKT-32];
                            sum_lat_0 <= sum_lat_0 + lat; cnt_lat_0 <= cnt_lat_0 + 1; if (lat > max_lat_0) max_lat_0 <= lat;
                            sr = out_d_0[mi][mj][PKT-32-1:PKT-32-AW]; sc = out_d_0[mi][mj][PKT-32-AW-1:PKT-32-2*AW];
                            h  = ((mi>sr)?(mi-sr):(sr-mi)) + ((mj>sc)?(mj-sc):(sc-mj));
                            sum_hop_0 <= sum_hop_0 + h; cnt_hop_0 <= cnt_hop_0 + 1;
                        end
                        seen_v_0[mi][mj] <= 1; last_d_0[mi][mj] <= out_d_0[mi][mj];
                    end else seen_v_0[mi][mj] <= 0;
                end else seen_v_0[mi][mj] <= 0;
            end
        end
    end

    always @(posedge clk) begin : mon1
        integer mi, mj, lat, dr, dc, sr, sc, h;
        if (rst) begin
            rcvd_1 <= 0; sum_lat_1 <= 0; max_lat_1 <= 0; cnt_lat_1 <= 0; sum_hop_1 <= 0; cnt_hop_1 <= 0;
            for (mi=0; mi<N; mi=mi+1) for (mj=0; mj<N; mj=mj+1) begin seen_v_1[mi][mj] <= 0; last_d_1[mi][mj] <= 0; end
        end else begin
            for (mi=0; mi<N; mi=mi+1) for (mj=0; mj<N; mj=mj+1) begin
                if (out_v_1[mi][mj]) begin
                    dr = out_d_1[mi][mj][2*AW-1:AW]; dc = out_d_1[mi][mj][AW-1:0];
                    if (dr == mi && dc == mj) begin
                        if (!seen_v_1[mi][mj] || (out_d_1[mi][mj] != last_d_1[mi][mj])) begin
                            rcvd_1 <= rcvd_1 + 1;
                            lat = cycle_cnt - out_d_1[mi][mj][PKT-1:PKT-32];
                            sum_lat_1 <= sum_lat_1 + lat; cnt_lat_1 <= cnt_lat_1 + 1; if (lat > max_lat_1) max_lat_1 <= lat;
                            sr = out_d_1[mi][mj][PKT-32-1:PKT-32-AW]; sc = out_d_1[mi][mj][PKT-32-AW-1:PKT-32-2*AW];
                            h  = ((mi>sr)?(mi-sr):(sr-mi)) + ((mj>sc)?(mj-sc):(sc-mj));
                            sum_hop_1 <= sum_hop_1 + h; cnt_hop_1 <= cnt_hop_1 + 1;
                        end
                        seen_v_1[mi][mj] <= 1; last_d_1[mi][mj] <= out_d_1[mi][mj];
                    end else seen_v_1[mi][mj] <= 0;
                end else seen_v_1[mi][mj] <= 0;
            end
        end
    end

    always @(posedge clk) begin : mon2
        integer mi, mj, lat, dr, dc, sr, sc, h;
        if (rst) begin
            rcvd_2 <= 0; sum_lat_2 <= 0; max_lat_2 <= 0; cnt_lat_2 <= 0; sum_hop_2 <= 0; cnt_hop_2 <= 0;
            for (mi=0; mi<N; mi=mi+1) for (mj=0; mj<N; mj=mj+1) begin seen_v_2[mi][mj] <= 0; last_d_2[mi][mj] <= 0; end
        end else begin
            for (mi=0; mi<N; mi=mi+1) for (mj=0; mj<N; mj=mj+1) begin
                if (out_v_2[mi][mj]) begin
                    dr = out_d_2[mi][mj][2*AW-1:AW]; dc = out_d_2[mi][mj][AW-1:0];
                    if (dr == mi && dc == mj) begin
                        if (!seen_v_2[mi][mj] || (out_d_2[mi][mj] != last_d_2[mi][mj])) begin
                            rcvd_2 <= rcvd_2 + 1;
                            lat = cycle_cnt - out_d_2[mi][mj][PKT-1:PKT-32];
                            sum_lat_2 <= sum_lat_2 + lat; cnt_lat_2 <= cnt_lat_2 + 1; if (lat > max_lat_2) max_lat_2 <= lat;
                            sr = out_d_2[mi][mj][PKT-32-1:PKT-32-AW]; sc = out_d_2[mi][mj][PKT-32-AW-1:PKT-32-2*AW];
                            h  = ((mi>sr)?(mi-sr):(sr-mi)) + ((mj>sc)?(mj-sc):(sc-mj));
                            sum_hop_2 <= sum_hop_2 + h; cnt_hop_2 <= cnt_hop_2 + 1;
                        end
                        seen_v_2[mi][mj] <= 1; last_d_2[mi][mj] <= out_d_2[mi][mj];
                    end else seen_v_2[mi][mj] <= 0;
                end else seen_v_2[mi][mj] <= 0;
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
                    else if (in_pkt[sr][sc] <= N*N && in_rdy_0[sr][sc] && in_rdy_1[sr][sc] && in_rdy_2[sr][sc])
                        in_pkt[sr][sc] <= in_pkt[sr][sc] + 1;
                end
        end
    end

    always @(*) begin : drive_blk
        integer sr, sc, pkt_idx, dr, dc;
        for (sr = 0; sr < N; sr = sr + 1)
            for (sc = 0; sc < N; sc = sc + 1) begin
                pkt_idx = in_pkt[sr][sc];
                if (pkt_idx >= 1 && pkt_idx <= N*N) begin
                    dr = (pkt_idx - 1) / N;
                    dc = (pkt_idx - 1) % N;
                    in_valid[sr][sc] = 1'b1;
                    in_data [sr][sc] = {cycle_cnt[31:0], sr[AW-1:0], sc[AW-1:0], dr[AW-1:0], dc[AW-1:0]};
                end else begin
                    in_valid[sr][sc] = 1'b0;
                    in_data [sr][sc] = {PKT{1'b0}};
                end
            end
    end

    integer expected;
    integer wait_cyc;
    integer test_start_cyc;

    initial begin
        rst = 1'b1;
        repeat(10) @(posedge clk);
        rst = 1'b0;
        @(posedge clk);
        test_start_cyc = cycle_cnt;

        expected = N*N*N*N;
        wait_cyc = 0;
        while ((rcvd_0 < expected || rcvd_1 < expected || rcvd_2 < expected) && wait_cyc < 500000) begin
            @(posedge clk);
            wait_cyc = wait_cyc + 1;
        end

        repeat(1000) @(posedge clk);

        begin
            integer al, ml, tp, ah, del;
            al  = (cnt_lat_0 > 0) ? (sum_lat_0 * 10) / cnt_lat_0 : 0;
            ml  = max_lat_0;
            tp  = (cycle_cnt > test_start_cyc) ? (rcvd_0 * 1000) / (cycle_cnt - test_start_cyc) : 0;
            ah  = (cnt_hop_0 > 0) ? (sum_hop_0 * 10) / cnt_hop_0 : 0;
            eff_rcvd_0 = rcvd_0;
            if (eff_rcvd_0 > expected) eff_rcvd_0 = expected;
            del = (expected > 0) ? (eff_rcvd_0 * 100) / expected : 0;
            if (del > 100) del = 100;
            $display("CSV,N=%0d,DUT=XY,Phase=Exhaustive,Sent=%0d,Rcvd=%0d,DelivPct=%0d,TotCyc=%0d,TP_milli=%0d,AvgLat_deci=%0d,MaxLat=%0d,AvgHop_deci=%0d",
                     N, expected, eff_rcvd_0, del,
                     (cycle_cnt - test_start_cyc), tp, al, ml, ah);
        end

        begin
            integer al, ml, tp, ah, del;
            al  = (cnt_lat_1 > 0) ? (sum_lat_1 * 10) / cnt_lat_1 : 0;
            ml  = max_lat_1;
            tp  = (cycle_cnt > test_start_cyc) ? (rcvd_1 * 1000) / (cycle_cnt - test_start_cyc) : 0;
            ah  = (cnt_hop_1 > 0) ? (sum_hop_1 * 10) / cnt_hop_1 : 0;
            eff_rcvd_1 = rcvd_1;
            if (eff_rcvd_1 > expected) eff_rcvd_1 = expected;
            del = (expected > 0) ? (eff_rcvd_1 * 100) / expected : 0;
            if (del > 100) del = 100;
            $display("CSV,N=%0d,DUT=OE,Phase=Exhaustive,Sent=%0d,Rcvd=%0d,DelivPct=%0d,TotCyc=%0d,TP_milli=%0d,AvgLat_deci=%0d,MaxLat=%0d,AvgHop_deci=%0d",
                     N, expected, eff_rcvd_1, del,
                     (cycle_cnt - test_start_cyc), tp, al, ml, ah);
        end

        begin
            integer al, ml, tp, ah, del;
            al  = (cnt_lat_2 > 0) ? (sum_lat_2 * 10) / cnt_lat_2 : 0;
            ml  = max_lat_2;
            tp  = (cycle_cnt > test_start_cyc) ? (rcvd_2 * 1000) / (cycle_cnt - test_start_cyc) : 0;
            ah  = (cnt_hop_2 > 0) ? (sum_hop_2 * 10) / cnt_hop_2 : 0;
            eff_rcvd_2 = rcvd_2;
            if (eff_rcvd_2 > expected) eff_rcvd_2 = expected;
            del = (expected > 0) ? (eff_rcvd_2 * 100) / expected : 0;
            if (del > 100) del = 100;
            $display("CSV,N=%0d,DUT=PH,Phase=Exhaustive,Sent=%0d,Rcvd=%0d,DelivPct=%0d,TotCyc=%0d,TP_milli=%0d,AvgLat_deci=%0d,MaxLat=%0d,AvgHop_deci=%0d",
                     N, expected, eff_rcvd_2, del,
                     (cycle_cnt - test_start_cyc), tp, al, ml, ah);
        end

        $display("DONE");
        $finish;
    end

    initial begin
        #500000000;
        $display("WATCHDOG");
        $finish;
    end
endmodule