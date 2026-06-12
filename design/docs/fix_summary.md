# PHANTOM NoC — Fix Summary

## What Was Wrong

### 1. `oe_y_legal` West-direction bug (OE + PHANTOM)
The OE turn-model legality check for West→North/West→South used `(cur_c != dst_c)` instead of `(cur_c % 2 == 0)`. This allowed illegal Y-first routing at even columns whenever the destination column differed from the current column — most of the time. Fixed in both `noc_top_oe.sv:76` and `noc_top_phantom.sv:152`.

### 2. OE: No XY bias → Complement near-livelock
Without a congestion threshold, OE's purely competitive scoring caused packets to oscillate between X and Y on Complement traffic, never making progress. Added XY-bias: (a) low congestion (≤1 total) forces X, (b) Y only chosen when `s_y + 1 < s_x` (at least 2 fifo slots less congested than X).

### 3. PHANTOM: Full-weight stigma overwhelmed fifo_count
Stigma (4-bit, 0-15) had the same weight as fifo_count (0-4). Under Complement cross-traffic, uniform stigma accumulation made scores artificially equal, triggering XY-fallback and suppressing adaptivity. Fixed: `stigma >> 2` in score computation.

### 4. PHANTOM: 2-hop lookahead suppressed score differences
The downstream FIFO lookahead `(fifo_count[next][in_port] >> 1)` added similar offsets to both X and Y scores under heavy congestion, reducing the relative difference. Removed.

## Results (tb_mesh_quick, all 3 DUTs)

| DUT | Exhaustive | Flood | Hotspot | Complement | Transpose | BitReversal |
|-----|-----------|-------|---------|------------|-----------|-------------|
| XY | 256/256 | 256/256 | 256/256 | **256/256** | 256/256 | 256/256 |
| OE | 256/256 | 256/256 | 256/256 | **256/256** | 256/256 | 256/256 |
| PH | 256/256 | 256/256 | 256/256 | **256/256** | 256/256 | 256/256 |

## Files Changed
- `noc_top_oe.sv:76` — `oe_y_legal` West check fix
- `noc_top_oe.sv:115-126` — XY bias in `choose_dir`
- `noc_top_phantom.sv:152` — `oe_y_legal` West check fix
- `noc_top_phantom.sv:193-211` — stigma weight reduced, 2-hop lookahead removed, simplified scoring
- `noc_top_phantom.sv` — stall boost inverted to blocked-direction (minor)
- `Final_report.md` — updated with fix descriptions and final results
