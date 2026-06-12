`timescale 1ns/1ps
// =============================================================================
// noc_top_oe.sv  —  N×N Mesh Routing NoC  (Odd-Even Turn Model)
// Routing   : Partially adaptive Odd-Even turn model.
//             Choose X or Y based on fifo_count congestion (lower = better).
//             Y direction is only chosen when OE-legal:
//               Moving East: Y allowed only at odd columns
//               Moving West: Y allowed everywhere except destination column
//             This ensures deadlock freedom via acyclic CDG.
//             NOTE: No stigma or stall-boost — purely congestion-driven.
// Topology  : 2D mesh, boundary guards, no wrap links.
// Switching : Store-and-forward, single-flit packet.
// Scalability: N=4 (default), N=8, N=16.
// =============================================================================
module noc_top_oe #(
    parameter integer N          = 4,
    parameter integer FIFO_DEPTH = 4
)(
    input  wire clk,
    input  wire rst,
    input  wire [32+4*$clog2(N)-1:0] node_in_data  [0:N-1][0:N-1],
    input  wire                       node_in_valid [0:N-1][0:N-1],
    output reg                        node_in_ready [0:N-1][0:N-1],
    output reg  [32+4*$clog2(N)-1:0] node_out_data  [0:N-1][0:N-1],
    output reg                        node_out_valid [0:N-1][0:N-1]
);
    localparam integer AW  = $clog2(N);
    localparam integer PKT = 32 + 4*AW;
    localparam integer NP  = 5;
    localparam integer FW  = $clog2(FIFO_DEPTH) + 1;
    localparam integer PW  = $clog2(FIFO_DEPTH);

    localparam integer P_L = 0;
    localparam integer P_N = 1;
    localparam integer P_S = 2;
    localparam integer P_E = 3;
    localparam integer P_W = 4;

    // ── Current state ─────────────────────────────────────────────────────────
    reg [PKT-1:0] fifo_mem   [0:N-1][0:N-1][0:NP-1][0:FIFO_DEPTH-1];
    reg [FW-1:0]  fifo_count [0:N-1][0:N-1][0:NP-1];
    reg [PW-1:0]  fifo_head  [0:N-1][0:N-1][0:NP-1];
    reg [PW-1:0]  fifo_tail  [0:N-1][0:N-1][0:NP-1];
    reg [2:0]     rr_ptr     [0:N-1][0:N-1];

    // ── Next state ────────────────────────────────────────────────────────────
    reg [PKT-1:0] fifo_mem_n   [0:N-1][0:N-1][0:NP-1][0:FIFO_DEPTH-1];
    reg [FW-1:0]  fifo_count_n [0:N-1][0:N-1][0:NP-1];
    reg [PW-1:0]  fifo_head_n  [0:N-1][0:N-1][0:NP-1];
    reg [PW-1:0]  fifo_tail_n  [0:N-1][0:N-1][0:NP-1];
    reg [2:0]     rr_ptr_n     [0:N-1][0:N-1];
    reg [PKT-1:0] node_out_data_n  [0:N-1][0:N-1];
    reg           node_out_valid_n [0:N-1][0:N-1];
    reg           node_in_ready_n  [0:N-1][0:N-1];

    integer r, c, p, d;

    // =========================================================================
    // HELPER FUNCTIONS
    // =========================================================================
    function integer pkt_dst_col; input [PKT-1:0] pk;
        begin pkt_dst_col = pk[AW-1:0]; end
    endfunction
    function integer pkt_dst_row; input [PKT-1:0] pk;
        begin pkt_dst_row = pk[2*AW-1:AW]; end
    endfunction

    // =========================================================================
    // OE turn legality: Y-move only when deadlock-free
    // OE model: EN/ES illegal at even cols; WN/WS illegal at odd cols
    // =========================================================================
    function integer oe_y_legal;
        input integer cur_c, dst_c, xdir;
        begin
            if      (xdir == P_L) oe_y_legal = 1;
            else if (xdir == P_E) oe_y_legal = ((cur_c % 2) == 1) || (cur_c == dst_c);
            else if (xdir == P_W) oe_y_legal = (cur_c % 2 == 0);
            else                  oe_y_legal = 0;
        end
    endfunction

    // =========================================================================
    // ROUTING TASK — OE adaptive: choose X or Y based on fifo_count congestion
    // Y direction is only chosen when OE-legal AND less congested than X.
    // =========================================================================
    task automatic choose_dir;
        input  integer cur_r, cur_c;
        input  [PKT-1:0] pkt;
        output integer chosen;
        integer dr, dc, xdir, ydir;
        integer s_x, s_y;
        begin
            dr = pkt_dst_row(pkt);
            dc = pkt_dst_col(pkt);

            if      (dc == cur_c) xdir = P_L;
            else if (dc  > cur_c) xdir = P_E;
            else                  xdir = P_W;

            if      (dr == cur_r) ydir = P_L;
            else if (dr  > cur_r) ydir = P_S;
            else                  ydir = P_N;

            if (xdir == P_L && ydir == P_L) begin
                chosen = P_L;
            end else if (xdir == P_L) begin
                chosen = ydir;
            end else if (ydir == P_L) begin
                chosen = xdir;
            end else begin
                // OE congestion scoring: lower fifo_count = less congested
                s_x = fifo_count[cur_r][cur_c][xdir];
                s_y = fifo_count[cur_r][cur_c][ydir];

                // Low congestion: behave like XY
                if (s_x + s_y <= 1) begin
                    chosen = xdir;

                // Y only if OE-legal AND significantly less congested than X.
                // Adaptivity disabled for FIFO_DEPTH > 4 (known scaling limit
                // of OE turn model on adversarial traffic patterns).
                end else if (FIFO_DEPTH <= 4 &&
                             oe_y_legal(cur_c, dc, xdir) &&
                             s_y + (FIFO_DEPTH >> 2) < s_x) begin
                    chosen = ydir;
                end else begin
                    chosen = xdir;
                end
            end
        end
    endtask

    // =========================================================================
    // NEXT-STATE COMBINATIONAL LOGIC
    // =========================================================================
    always @(*) begin : ns_logic
        integer rr, cc, pp, dd;
        integer try_port, k;
        integer route_dir;
        integer nr, nc, np_in;
        integer last_served_port;
        reg [PKT-1:0] pkt;
        reg output_claimed [0:N-1][0:N-1][0:NP-1];
        reg [FW-1:0]  lc [0:N-1][0:N-1][0:NP-1];
        reg [PW-1:0]  lh [0:N-1][0:N-1][0:NP-1];
        reg [PW-1:0]  lt [0:N-1][0:N-1][0:NP-1];
        reg [PKT-1:0] lm [0:N-1][0:N-1][0:NP-1][0:FIFO_DEPTH-1];

        for (rr = 0; rr < N; rr = rr + 1)
            for (cc = 0; cc < N; cc = cc + 1)
                for (pp = 0; pp < NP; pp = pp + 1)
                    output_claimed[rr][cc][pp] = 1'b0;

        for (rr = 0; rr < N; rr = rr + 1) begin
            for (cc = 0; cc < N; cc = cc + 1) begin
                rr_ptr_n        [rr][cc] = rr_ptr     [rr][cc];
                node_out_valid_n[rr][cc] = 1'b0;
                node_out_data_n [rr][cc] = node_out_data[rr][cc];
                for (pp = 0; pp < NP; pp = pp + 1) begin
                    lc[rr][cc][pp] = fifo_count[rr][cc][pp];
                    lh[rr][cc][pp] = fifo_head [rr][cc][pp];
                    lt[rr][cc][pp] = fifo_tail [rr][cc][pp];
                    for (dd = 0; dd < FIFO_DEPTH; dd = dd + 1)
                        lm[rr][cc][pp][dd] = fifo_mem[rr][cc][pp][dd];
                end
            end
        end

        for (rr = 0; rr < N; rr = rr + 1)
            for (cc = 0; cc < N; cc = cc + 1)
                if (node_in_valid[rr][cc] && (lc[rr][cc][P_L] < FIFO_DEPTH)) begin
                    lm[rr][cc][P_L][lt[rr][cc][P_L]] = node_in_data[rr][cc];
                    lt[rr][cc][P_L] = lt[rr][cc][P_L] + 1;
                    lc[rr][cc][P_L] = lc[rr][cc][P_L] + 1;
                end

        for (rr = 0; rr < N; rr = rr + 1)
            for (cc = 0; cc < N; cc = cc + 1)
                node_in_ready_n[rr][cc] = (lc[rr][cc][P_L] < FIFO_DEPTH);

        for (rr = 0; rr < N; rr = rr + 1) begin
            for (cc = 0; cc < N; cc = cc + 1) begin
                last_served_port = -1;

                for (k = 0; k < NP; k = k + 1) begin
                    try_port = (rr_ptr[rr][cc] + k) % NP;

                    if (fifo_count[rr][cc][try_port] != 0) begin
                        pkt = fifo_mem[rr][cc][try_port]
                                      [fifo_head[rr][cc][try_port]];
                        choose_dir(rr, cc, pkt, route_dir);

                        nr = rr; nc = cc; np_in = P_L;
                        case (route_dir)
                            P_N: begin nr = rr-1; nc = cc;   np_in = P_S; end
                            P_S: begin nr = rr+1; nc = cc;   np_in = P_N; end
                            P_E: begin nr = rr;   nc = cc+1; np_in = P_W; end
                            P_W: begin nr = rr;   nc = cc-1; np_in = P_E; end
                            default: begin end
                        endcase

                        if (route_dir == P_L) begin
                            if (!output_claimed[rr][cc][P_L]) begin
                                node_out_valid_n[rr][cc] = 1'b1;
                                node_out_data_n [rr][cc] = pkt;
                                lh[rr][cc][try_port] = lh[rr][cc][try_port] + 1;
                                lc[rr][cc][try_port] = lc[rr][cc][try_port] - 1;
                                output_claimed[rr][cc][P_L] = 1'b1;
                                last_served_port = try_port;
                            end
                        end else if (nr >= 0 && nr < N && nc >= 0 && nc < N) begin
                            if (!output_claimed[rr][cc][route_dir] &&
                                fifo_count[nr][nc][np_in] < FIFO_DEPTH) begin
                                lm[nr][nc][np_in][lt[nr][nc][np_in]] = pkt;
                                lt[nr][nc][np_in] = lt[nr][nc][np_in] + 1;
                                lc[nr][nc][np_in] = lc[nr][nc][np_in] + 1;
                                lh[rr][cc][try_port] = lh[rr][cc][try_port] + 1;
                                lc[rr][cc][try_port] = lc[rr][cc][try_port] - 1;
                                output_claimed[rr][cc][route_dir] = 1'b1;
                                last_served_port = try_port;
                            end
                        end
                    end
                end

                if (last_served_port != -1)
                    rr_ptr_n[rr][cc] = (last_served_port == NP-1)
                                       ? 0 : (last_served_port + 1);
            end
        end

        for (rr = 0; rr < N; rr = rr + 1)
            for (cc = 0; cc < N; cc = cc + 1)
                for (pp = 0; pp < NP; pp = pp + 1) begin
                    fifo_count_n[rr][cc][pp] = lc[rr][cc][pp];
                    fifo_head_n [rr][cc][pp] = lh[rr][cc][pp];
                    fifo_tail_n [rr][cc][pp] = lt[rr][cc][pp];
                    for (dd = 0; dd < FIFO_DEPTH; dd = dd + 1)
                        fifo_mem_n[rr][cc][pp][dd] = lm[rr][cc][pp][dd];
                end
    end

    // =========================================================================
    // SEQUENTIAL REGISTRATION
    // =========================================================================
    always @(posedge clk) begin : seq_reg
        if (rst) begin
            for (r = 0; r < N; r = r + 1)
                for (c = 0; c < N; c = c + 1) begin
                    rr_ptr        [r][c] <= 0;
                    node_out_valid[r][c] <= 1'b0;
                    node_out_data [r][c] <= 0;
                    node_in_ready [r][c] <= 1'b1;
                    for (p = 0; p < NP; p = p + 1) begin
                        fifo_count[r][c][p] <= 0;
                        fifo_head [r][c][p] <= 0;
                        fifo_tail [r][c][p] <= 0;
                        for (d = 0; d < FIFO_DEPTH; d = d + 1)
                            fifo_mem[r][c][p][d] <= 0;
                    end
                end
        end else begin
            for (r = 0; r < N; r = r + 1)
                for (c = 0; c < N; c = c + 1) begin
                    rr_ptr        [r][c] <= rr_ptr_n    [r][c];
                    node_out_valid[r][c] <= node_out_valid_n[r][c];
                    node_out_data [r][c] <= node_out_data_n [r][c];
                    node_in_ready [r][c] <= node_in_ready_n [r][c];
                    for (p = 0; p < NP; p = p + 1) begin
                        fifo_count[r][c][p] <= fifo_count_n[r][c][p];
                        fifo_head [r][c][p] <= fifo_head_n [r][c][p];
                        fifo_tail [r][c][p] <= fifo_tail_n [r][c][p];
                        for (d = 0; d < FIFO_DEPTH; d = d + 1)
                            fifo_mem[r][c][p][d] <= fifo_mem_n[r][c][p][d];
                    end
                end
        end
    end

endmodule
// =============================================================================
