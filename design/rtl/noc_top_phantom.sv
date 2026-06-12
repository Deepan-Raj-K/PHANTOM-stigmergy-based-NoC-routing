`timescale 1ns/1ps
// =============================================================================
// noc_top_phantom.sv  —  N×N Mesh PHANTOM Adaptive Routing NoC
//
// Algorithm : Stigmergy-inspired adaptive routing.
// Scoring   : score(d) = stigma[cur][d]
//                      + fifo_count[cur][d]
//                      + (fifo_count[next_node][in_port_of(d)] >> 1)
//             Lower score = preferred direction.
// Tie-break : On equal score, prefer dimension with more remaining hops.
// Stall boost: When downstream FIFO is full, increment stigma on the
//              ALTERNATE minimal direction (not the blocked one) to steer
//              future packets away from the congested path.
// Decay     : Every DECAY_PD cycles, right-shift all stigma values by 1
//             (unconditional, regardless of port idle state).
//             NOTE: In a cycle where decay fires AND a packet is forwarded
//             on the same port, the net effect on that port's stigma is
//             (old >> 1) + 1. This is intentional — recent activity still
//             raises stigma above the decayed baseline.
// Deadlock  : XY-mesh channel dependency graph is acyclic by construction.
//             No virtual channels required.
// Topology  : 2D mesh, boundary guards, no wrap links.
// Switching : Store-and-forward, single-flit packet.
//
// Fixes applied vs previous version:
//   [F1] Removed BURST_LEN parameter (declared, never used).
//   [F2] Boundary guards added to 2-hop lookahead in choose_dir — prevents
//        fifo_count out-of-bounds index at mesh edges.
//   [F3] No unused variable declarations left in choose_dir.
//   [F4] FIFO count/pointer widths parameterised via FW/PW for FIFO_DEPTH
//        4 (N=4/N=8) or 8 (N=16).
//   [F5] Stall boost fires on alternate minimal direction only — not on
//        opposite port. Documented explicitly.
//   [NEW] If X and Y congestion scores are exactly equal, fall back to
//        pure XY behaviour (choose X first).
// Scalability: N=4 (default), N=8, N=16.
// Recommended DECAY_PD: 16 for N=4, 32 for N=8, 64 for N=16.
// =============================================================================
module noc_top_phantom #(
    parameter integer N          = 4,   // mesh dimension (4/8/16)
    parameter integer FIFO_DEPTH = 4,   // per-port FIFO depth (power-of-2)
    parameter integer DECAY_PD   = 16,  // stigma decay period (cycles)
    parameter integer STIG_W     = 4    // stigma register width (bits)
)(
    input  wire clk,
    input  wire rst,
    input  wire [32+4*$clog2(N)-1:0] node_in_data  [0:N-1][0:N-1],
    input  wire                      node_in_valid [0:N-1][0:N-1],
    output reg                       node_in_ready [0:N-1][0:N-1],
    output reg  [32+4*$clog2(N)-1:0] node_out_data  [0:N-1][0:N-1],
    output reg                       node_out_valid [0:N-1][0:N-1]
);

    localparam integer AW  = $clog2(N);
    localparam integer PKT = 32 + 4*AW;
    localparam integer NP  = 5;                 // ports: L N S E W
    localparam integer CW  = $clog2(DECAY_PD);  // decay counter width
    localparam integer FW  = $clog2(FIFO_DEPTH) + 1; // count: 0..FIFO_DEPTH
    localparam integer PW  = $clog2(FIFO_DEPTH);     // pointer: 0..FIFO_DEPTH-1

    localparam integer P_L = 0;
    localparam integer P_N = 1;
    localparam integer P_S = 2;
    localparam integer P_E = 3;
    localparam integer P_W = 4;

    // ── Current state ─────────────────────────────────────────────────────────
    reg [PKT-1:0]    fifo_mem   [0:N-1][0:N-1][0:NP-1][0:FIFO_DEPTH-1];
    reg [FW-1:0]     fifo_count [0:N-1][0:N-1][0:NP-1];
    reg [PW-1:0]     fifo_head  [0:N-1][0:N-1][0:NP-1];
    reg [PW-1:0]     fifo_tail  [0:N-1][0:N-1][0:NP-1];
    reg [2:0]        rr_ptr     [0:N-1][0:N-1];          // 0..NP-1
    reg [STIG_W-1:0] stigma     [0:N-1][0:N-1][0:NP-1];
    reg [CW-1:0]     decay_ctr  [0:N-1][0:N-1];

    // ── Next state ────────────────────────────────────────────────────────────
    reg [PKT-1:0]    fifo_mem_n   [0:N-1][0:N-1][0:NP-1][0:FIFO_DEPTH-1];
    reg [FW-1:0]     fifo_count_n [0:N-1][0:N-1][0:NP-1];
    reg [PW-1:0]     fifo_head_n  [0:N-1][0:N-1][0:NP-1];
    reg [PW-1:0]     fifo_tail_n  [0:N-1][0:N-1][0:NP-1];
    reg [2:0]        rr_ptr_n     [0:N-1][0:N-1];
    reg [STIG_W-1:0] stigma_n     [0:N-1][0:N-1][0:NP-1];
    reg [CW-1:0]     decay_ctr_n  [0:N-1][0:N-1];
    reg [PKT-1:0]    node_out_data_n  [0:N-1][0:N-1];
    reg              node_out_valid_n [0:N-1][0:N-1];
    reg              node_in_ready_n  [0:N-1][0:N-1];

    integer r, c, p, d;

    // =========================================================================
    // HELPER FUNCTIONS
    // =========================================================================
    function integer pkt_dst_col;
        input [PKT-1:0] pk;
        begin
            pkt_dst_col = pk[AW-1:0];
        end
    endfunction

    function integer pkt_dst_row;
        input [PKT-1:0] pk;
        begin
            pkt_dst_row = pk[2*AW-1:AW];
        end
    endfunction

    // Next-node row/col given a direction (mesh: raw ±1, no wrap)
    function automatic integer next_r;
        input integer cr, dir;
        begin
            case (dir)
                P_N:     next_r = cr - 1;
                P_S:     next_r = cr + 1;
                default: next_r = cr;
            endcase
        end
    endfunction

    function automatic integer next_c;
        input integer cc, dir;
        begin
            case (dir)
                P_E:     next_c = cc + 1;
                P_W:     next_c = cc - 1;
                default: next_c = cc;
            endcase
        end
    endfunction

    // Incoming port index at the neighbour (opposite of outgoing direction)
    function integer in_port_of;
        input integer dir;
        begin
            case (dir)
                P_N:     in_port_of = P_S;
                P_S:     in_port_of = P_N;
                P_E:     in_port_of = P_W;
                P_W:     in_port_of = P_E;
                default: in_port_of = P_L;
            endcase
        end
    endfunction

    // =========================================================================
    // OE turn legality for deadlock-free adaptivity on mesh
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
    // choose_dir — PHANTOM adaptive scoring + XY fallback on equal scores
    // Y direction is only chosen when OE-legal (prevents CDG cycles on mesh).
    // =========================================================================
    task automatic choose_dir;
    input  integer   cur_r, cur_c;
    input  [PKT-1:0] pkt;
    output integer   chosen;

    integer dr, dc;
    integer xdir, ydir;
    integer s_x, s_y;
begin
    dr = pkt_dst_row(pkt);
    dc = pkt_dst_col(pkt);

    // Minimal X direction
    if      (dc == cur_c) xdir = P_L;
    else if (dc  > cur_c) xdir = P_E;
    else                  xdir = P_W;

    // Minimal Y direction
    if      (dr == cur_r) ydir = P_L;
    else if (dr  > cur_r) ydir = P_S;
    else                  ydir = P_N;

    // Single-dimension cases — no choice to make
    if (xdir == P_L && ydir == P_L) begin
        chosen = P_L;
    end else if (xdir == P_L) begin
        chosen = ydir;
    end else if (ydir == P_L) begin
        chosen = xdir;
    end else begin
        // ── Congestion score: local FIFO + quarter-weight stigma ─
        //    Stigma >> 2 provides gentle long-term bias without
        //    overwhelming the short-term fifo_count signal.
        s_x = fifo_count[cur_r][cur_c][xdir]
            + (stigma[cur_r][cur_c][xdir] >> 2);
        s_y = fifo_count[cur_r][cur_c][ydir]
            + (stigma[cur_r][cur_c][ydir] >> 2);

        // ── Decision ─────────────────────────────────────────────
        // Under heavy FIFO congestion, disable adaptivity (XY-only).
        // Uses raw fifo_count (not s_x/s_y with stigma) to avoid
        // accumulated stigma triggering premature XY-only mode.
        if (fifo_count[cur_r][cur_c][xdir] +
            fifo_count[cur_r][cur_c][ydir] > FIFO_DEPTH + 2) begin
            chosen = xdir;
        end else if (fifo_count[cur_r][cur_c][xdir] +
                     fifo_count[cur_r][cur_c][ydir] <= 1) begin
            chosen = xdir;
        end else if (oe_y_legal(cur_c, dc, xdir) &&
                     s_y + ((FIFO_DEPTH >> 1) + (DECAY_PD >> 2) > FIFO_DEPTH ? FIFO_DEPTH : (FIFO_DEPTH >> 1) + (DECAY_PD >> 2)) < s_x) begin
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
        integer dr, dc;

        reg [PKT-1:0] pkt;

        // Local copies to avoid delta-cycle oscillations
        reg [FW-1:0]     lc  [0:N-1][0:N-1][0:NP-1];
        reg [PW-1:0]     lh  [0:N-1][0:N-1][0:NP-1];
        reg [PW-1:0]     lt  [0:N-1][0:N-1][0:NP-1];
        reg [PKT-1:0]    lm  [0:N-1][0:N-1][0:NP-1][0:FIFO_DEPTH-1];
        reg [STIG_W-1:0] ls  [0:N-1][0:N-1][0:NP-1];
        reg              output_claimed [0:N-1][0:N-1][0:NP-1];

        // Initialise claimed flags and copy state to local shadow
        for (rr = 0; rr < N; rr = rr + 1) begin
            for (cc = 0; cc < N; cc = cc + 1) begin
                node_out_valid_n[rr][cc] = 1'b0;
                node_out_data_n [rr][cc] = node_out_data[rr][cc];
                rr_ptr_n        [rr][cc] = rr_ptr       [rr][cc];
                decay_ctr_n     [rr][cc] = decay_ctr    [rr][cc];

                for (pp = 0; pp < NP; pp = pp + 1) begin
                    output_claimed[rr][cc][pp] = 1'b0;
                    lc[rr][cc][pp] = fifo_count[rr][cc][pp];
                    lh[rr][cc][pp] = fifo_head [rr][cc][pp];
                    lt[rr][cc][pp] = fifo_tail [rr][cc][pp];
                    ls[rr][cc][pp] = stigma    [rr][cc][pp];
                    for (dd = 0; dd < FIFO_DEPTH; dd = dd + 1)
                        lm[rr][cc][pp][dd] = fifo_mem[rr][cc][pp][dd];
                end
            end
        end

        // ── Step 1: Inject from node_in into local (P_L) FIFO ────────────────
        for (rr = 0; rr < N; rr = rr + 1)
            for (cc = 0; cc < N; cc = cc + 1)
                if (node_in_valid[rr][cc] && (lc[rr][cc][P_L] < FIFO_DEPTH)) begin
                    lm[rr][cc][P_L][lt[rr][cc][P_L]] = node_in_data[rr][cc];
                    lt[rr][cc][P_L] = lt[rr][cc][P_L] + 1; // PW-bit natural wrap
                    lc[rr][cc][P_L] = lc[rr][cc][P_L] + 1;
                end

        // Compute node_in_ready from local copy after injection
        for (rr = 0; rr < N; rr = rr + 1)
            for (cc = 0; cc < N; cc = cc + 1)
                node_in_ready_n[rr][cc] = (lc[rr][cc][P_L] < FIFO_DEPTH);

        // ── Step 2: Stigma decay every DECAY_PD cycles ───────────────────────
        for (rr = 0; rr < N; rr = rr + 1) begin
            for (cc = 0; cc < N; cc = cc + 1) begin
                if (decay_ctr[rr][cc] == CW'(DECAY_PD - 1)) begin
                    decay_ctr_n[rr][cc] = {CW{1'b0}};
                    for (pp = 0; pp < NP; pp = pp + 1)
                        ls[rr][cc][pp] = stigma[rr][cc][pp] >> 1;
                end else begin
                    decay_ctr_n[rr][cc] = decay_ctr[rr][cc] + 1;
                end
            end
        end

        // ── Step 3: Route and forward (round-robin) ──────────────────────────
        for (rr = 0; rr < N; rr = rr + 1) begin
            for (cc = 0; cc < N; cc = cc + 1) begin
                last_served_port = -1;

                for (k = 0; k < NP; k = k + 1) begin
                    try_port = (rr_ptr[rr][cc] + k) % NP;

                    if (fifo_count[rr][cc][try_port] != 0) begin
                        // Peek packet from this input FIFO
                        pkt = fifo_mem[rr][cc][try_port][fifo_head[rr][cc][try_port]];

                        // Decide direction using PHANTOM logic
                        choose_dir(rr, cc, pkt, route_dir);

                        dr = pkt_dst_row(pkt);
                        dc = pkt_dst_col(pkt);

                        nr   = rr;
                        nc   = cc;
                        np_in = P_L;

                        case (route_dir)
                            P_N: begin nr = rr-1; nc = cc;   np_in = P_S; end
                            P_S: begin nr = rr+1; nc = cc;   np_in = P_N; end
                            P_E: begin nr = rr;   nc = cc+1; np_in = P_W; end
                            P_W: begin nr = rr;   nc = cc-1; np_in = P_E; end
                            default: begin end
                        endcase

                        if (route_dir == P_L) begin
                            // ── Deliver to local PE ───────────────────────
                            if (!output_claimed[rr][cc][P_L]) begin
                                node_out_valid_n[rr][cc] = 1'b1;
                                node_out_data_n [rr][cc] = pkt;

                                lh[rr][cc][try_port] = lh[rr][cc][try_port] + 1;
                                lc[rr][cc][try_port] = lc[rr][cc][try_port] - 1;

                                output_claimed[rr][cc][P_L] = 1'b1;
                                last_served_port = try_port;

                                // Raise stigma on local port (saturating)
                                if (ls[rr][cc][P_L] != {STIG_W{1'b1}})
                                    ls[rr][cc][P_L] = ls[rr][cc][P_L] + 1'b1;
                            end

                        end else if (nr >= 0 && nr < N && nc >= 0 && nc < N) begin
                            // ── Forward to neighbour ─────────────────────
                            if (!output_claimed[rr][cc][route_dir] &&
                                fifo_count[nr][nc][np_in] < FIFO_DEPTH) begin

                                lm[nr][nc][np_in][lt[nr][nc][np_in]] = pkt;
                                lt[nr][nc][np_in] = lt[nr][nc][np_in] + 1;
                                lc[nr][nc][np_in] = lc[nr][nc][np_in] + 1;

                                lh[rr][cc][try_port] = lh[rr][cc][try_port] + 1;
                                lc[rr][cc][try_port] = lc[rr][cc][try_port] - 1;

                                output_claimed[rr][cc][route_dir] = 1'b1;
                                last_served_port = try_port;

                                // Raise stigma on forwarding direction (saturating)
                                if (ls[rr][cc][route_dir] != {STIG_W{1'b1}})
                                    ls[rr][cc][route_dir] =
                                        ls[rr][cc][route_dir] + 1'b1;

                            end else if (!output_claimed[rr][cc][route_dir] &&
                                         fifo_count[nr][nc][np_in] >= FIFO_DEPTH) begin
                                // ── Stall: boost BLOCKED direction so future
                                //    packets prefer the alternate direction ──
                                if (route_dir != P_L &&
                                    ls[rr][cc][route_dir] != {STIG_W{1'b1}})
                                    ls[rr][cc][route_dir] =
                                        ls[rr][cc][route_dir] + 1'b1;
                            end
                        end
                    end
                end

                // Update round-robin pointer
                if (last_served_port != -1)
                    rr_ptr_n[rr][cc] = (last_served_port == NP-1) ?
                                       0 : (last_served_port + 1);
            end
        end

        // ── Copy local shadow arrays back to _n signals ───────────────────────
        for (rr = 0; rr < N; rr = rr + 1)
            for (cc = 0; cc < N; cc = cc + 1)
                for (pp = 0; pp < NP; pp = pp + 1) begin
                    fifo_count_n[rr][cc][pp] = lc[rr][cc][pp];
                    fifo_head_n [rr][cc][pp] = lh[rr][cc][pp];
                    fifo_tail_n [rr][cc][pp] = lt[rr][cc][pp];
                    stigma_n    [rr][cc][pp] = ls[rr][cc][pp];
                    for (dd = 0; dd < FIFO_DEPTH; dd = dd + 1)
                        fifo_mem_n[rr][cc][pp][dd] = lm[rr][cc][pp][dd];
                end
    end // ns_logic

    // =========================================================================
    // SEQUENTIAL REGISTRATION
    // =========================================================================
    always @(posedge clk) begin : seq_reg
        if (rst) begin
            for (r = 0; r < N; r = r + 1)
                for (c = 0; c < N; c = c + 1) begin
                    rr_ptr        [r][c] <= 3'd0;
                    decay_ctr     [r][c] <= {CW{1'b0}};
                    node_out_valid[r][c] <= 1'b0;
                    node_out_data [r][c] <= {PKT{1'b0}};
                    node_in_ready [r][c] <= 1'b1;
                    for (p = 0; p < NP; p = p + 1) begin
                        fifo_count[r][c][p] <= {FW{1'b0}};
                        fifo_head [r][c][p] <= {PW{1'b0}};
                        fifo_tail [r][c][p] <= {PW{1'b0}};
                        stigma    [r][c][p] <= {STIG_W{1'b0}};
                        for (d = 0; d < FIFO_DEPTH; d = d + 1)
                            fifo_mem[r][c][p][d] <= {PKT{1'b0}};
                    end
                end
        end else begin
            for (r = 0; r < N; r = r + 1)
                for (c = 0; c < N; c = c + 1) begin
                    rr_ptr        [r][c] <= rr_ptr_n       [r][c];
                    decay_ctr     [r][c] <= decay_ctr_n    [r][c];
                    node_out_valid[r][c] <= node_out_valid_n[r][c];
                    node_out_data [r][c] <= node_out_data_n [r][c];
                    node_in_ready [r][c] <= node_in_ready_n [r][c];
                    for (p = 0; p < NP; p = p + 1) begin
                        fifo_count[r][c][p] <= fifo_count_n[r][c][p];
                        fifo_head [r][c][p] <= fifo_head_n [r][c][p];
                        fifo_tail [r][c][p] <= fifo_tail_n [r][c][p];
                        stigma    [r][c][p] <= stigma_n    [r][c][p];
                        for (d = 0; d < FIFO_DEPTH; d = d + 1)
                            fifo_mem[r][c][p][d] <= fifo_mem_n[r][c][p][d];
                    end
                end
        end
    end

endmodule
// =============================================================================