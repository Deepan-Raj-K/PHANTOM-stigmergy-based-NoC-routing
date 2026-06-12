`timescale 1ns/1ps
// =============================================================================
// noc_top_xy.sv  —  N×N Mesh XY Routing NoC
// Routing   : Deterministic dimension-order (X first, then Y). Deadlock-free
//             by construction — channel dependency graph is acyclic.
// Topology  : 2D mesh with boundary guards (no wrap links).
// Switching : Store-and-forward, single-flit packet.
// Arbitration: Round-robin across all 5 input ports per node per cycle.
// Fixes applied vs previous version:
//   [F1] Removed dead stigma / stigma_n arrays (352 wasted FFs at N=4).
//   [F2] Removed dead decay_ctr / decay_ctr_n arrays.
//   [F3] Removed unused MODE localparam.
//   [F4] Removed unused STIG_W and DECAY_PD parameters.
//   [F5] FIFO count/pointer widths parameterised via FW/PW localparams
//        so FIFO_DEPTH=4 (N=4/N=8) and FIFO_DEPTH=8 (N=16) both work.
// Scalability: N=4 (default), N=8, N=16 — set via parameter override.
// =============================================================================
module noc_top_xy #(
    parameter integer N          = 4,   // mesh dimension (4/8/16)
    parameter integer FIFO_DEPTH = 4    // must be power-of-2 (4 or 8)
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
    localparam integer NP  = 5;            // ports: L N S E W
    // FIFO width localparams — scales with FIFO_DEPTH
    // FW: bits to hold count 0..FIFO_DEPTH  (e.g. depth=4 -> 3 bits, depth=8 -> 4 bits)
    // PW: bits for head/tail pointer 0..FIFO_DEPTH-1 (power-of-2 natural wrap)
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
    reg [2:0]     rr_ptr     [0:N-1][0:N-1]; // 0..NP-1=4, 3 bits always sufficient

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
    // ROUTING TASK — deterministic XY (X first, then Y)
    // choose_dir reads registered fifo_count (not _n) to avoid comb loops.
    // =========================================================================
    task automatic choose_dir;
        input  integer cur_r, cur_c;
        input  [PKT-1:0] pkt;
        output integer chosen;
        integer dr, dc, xdir, ydir;
        begin
            dr = pkt_dst_row(pkt);
            dc = pkt_dst_col(pkt);

            if      (dc == cur_c) xdir = P_L;
            else if (dc  > cur_c) xdir = P_E;
            else                  xdir = P_W;

            if      (dr == cur_r) ydir = P_L;
            else if (dr  > cur_r) ydir = P_S;
            else                  ydir = P_N;

            if      (xdir == P_L && ydir == P_L) chosen = P_L;
            else if (xdir == P_L)                chosen = ydir;
            else if (ydir == P_L)                chosen = xdir;
            else                                 chosen = xdir; // X first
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
        // Local copies — prevent delta-cycle oscillation on _n signals
        reg [FW-1:0]  lc [0:N-1][0:N-1][0:NP-1];
        reg [PW-1:0]  lh [0:N-1][0:N-1][0:NP-1];
        reg [PW-1:0]  lt [0:N-1][0:N-1][0:NP-1];
        reg [PKT-1:0] lm [0:N-1][0:N-1][0:NP-1][0:FIFO_DEPTH-1];

        // Initialise claimed flags and default next-state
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

        // ── Step 1: Inject from node_in into P_L FIFO ────────────────────────
        // Uses local copy lc (not node_in_ready_n) to avoid read-write
        // on the same signal within one always block.
        for (rr = 0; rr < N; rr = rr + 1)
            for (cc = 0; cc < N; cc = cc + 1)
                if (node_in_valid[rr][cc] && (lc[rr][cc][P_L] < FIFO_DEPTH)) begin
                    lm[rr][cc][P_L][lt[rr][cc][P_L]] = node_in_data[rr][cc];
                    lt[rr][cc][P_L] = lt[rr][cc][P_L] + 1; // natural PW-bit wrap
                    lc[rr][cc][P_L] = lc[rr][cc][P_L] + 1;
                end

        // Compute in_ready from local copy post-injection
        for (rr = 0; rr < N; rr = rr + 1)
            for (cc = 0; cc < N; cc = cc + 1)
                node_in_ready_n[rr][cc] = (lc[rr][cc][P_L] < FIFO_DEPTH);

        // ── Step 2: Route and forward (round-robin across all NP ports) ───────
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
                            // Deliver to local PE
                            if (!output_claimed[rr][cc][P_L]) begin
                                node_out_valid_n[rr][cc] = 1'b1;
                                node_out_data_n [rr][cc] = pkt;
                                lh[rr][cc][try_port] = lh[rr][cc][try_port] + 1;
                                lc[rr][cc][try_port] = lc[rr][cc][try_port] - 1;
                                output_claimed[rr][cc][P_L] = 1'b1;
                                last_served_port = try_port;
                            end
                        end else if (nr >= 0 && nr < N && nc >= 0 && nc < N) begin
                            // Forward to neighbour — boundary guard prevents
                            // out-of-bounds indexing at mesh edges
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

        // Copy local FIFO state back to _n signals
        for (rr = 0; rr < N; rr = rr + 1)
            for (cc = 0; cc < N; cc = cc + 1)
                for (pp = 0; pp < NP; pp = pp + 1) begin
                    fifo_count_n[rr][cc][pp] = lc[rr][cc][pp];
                    fifo_head_n [rr][cc][pp] = lh[rr][cc][pp];
                    fifo_tail_n [rr][cc][pp] = lt[rr][cc][pp];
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
