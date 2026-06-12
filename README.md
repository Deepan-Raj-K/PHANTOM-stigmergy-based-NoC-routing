# PHANTOM — Stigmergy-Based Adaptive NoC Routing

N×N mesh/torus Network-on-Chip router implementing **XY**, **Odd-Even**, and **PHANTOM** (stigmergy-inspired) adaptive routing algorithms in synthesizable SystemVerilog.

## Overview

PHANTOM uses a scoring function that combines long-term congestion memory (stigma), instantaneous FIFO occupancy, and 1-hop lookahead to make adaptive minimal routing decisions. Achieves +6% throughput over XY on exhaustive traffic in a 4×4 mesh.

## Algorithm

```
score(d) = (stigma[d] × 2) - fifo_count[d]   (with OE turn restrictions)
```

- **Stigma**: Long-term memory — increments on successful forward, decays (right-shift) every 16 cycles
- **FIFO count**: Instant congestion at the current node's output port
- **OE restrictions**: Odd-Even turn model for deadlock-free minimal routing

## Repository Structure

```
├── design/
│   ├── rtl/
│   │   ├── noc_top_phantom.sv    # PHANTOM adaptive routing
│   │   ├── noc_top_oe.sv         # Odd-Even routing
│   │   └── noc_top_xy.sv         # XY dimension-order routing
│   │
│   ├── sim/
│   │   ├── tb_mesh_compare.sv    # XY vs OE vs PHANTOM comparison
│   │   ├── tb_mesh_concurrent.sv # Concurrent traffic test
│   │   ├── tb_mesh_drain.sv      # Drain-cycle testbench
│   │   └── tb_latency_sweep.sv   # Latency vs injection rate sweep
│   │
│   ├── scripts/
│   │   └── generate_graphs.py    # Plot results from CSV data
│   │
│   ├── results/
│   │   ├── paper_data.csv        # 4×4 mesh/torus results
│   │   └── paper_data_8x8.csv    # 8×8 mesh results
│   │
│   └── docs/
│       ├── PHANTOM_NoC_IEEE_Paper_Updated_On_21_05.pdf  # IEEE paper
│       └── graphs/                # Performance plots (PNG)
│           ├── g1_avg_lat_comparison.png
│           ├── g2_max_lat_comparison.png
│           ├── g3_decay_vs_avg_lat.png
│           ├── g4_throughput_comparison.png
│           ├── g5_avg_hop_comparison.png
│           └── g6_decay_vs_max_lat.png
│
└── .gitignore
```

## Parameters

| Parameter | Default | Description |
|-----------|---------|-------------|
| `N` | 4 | Mesh dimension (N×N routers) |
| `FIFO_DEPTH` | 4 | Entries per port FIFO |
| `DECAY_PD` | 16 | Stigma decay period (cycles) |
| `STIG_W` | 4 | Stigma counter width (bits) |
| `MODE` | 2 | 0=XY, 1=OE, 2=PHANTOM |

## Performance (4×4 Mesh, FIFO_DEPTH=4)

| Pattern | XY | OE | PHANTOM |
|---------|----|----|---------|
| Exhaustive unicast | 15.06 p/c | 15.06 p/c | **16.00 p/c (+6%)** |
| Flood (rotating dst) | 4.41 p/c | 4.41 p/c | 4.41 p/c |
| Hotspot (all→[0,0]) | 1.10 p/c | 1.10 p/c | 1.10 p/c |

## Simulation

```bash
# ModelSim (set PATH to modelsim_ase/win32aloem)
vlog -quiet -work work design/rtl/noc_top_phantom.sv design/rtl/noc_top_oe.sv design/rtl/noc_top_xy.sv design/sim/tb_mesh_compare.sv
vsim -c -voptargs="+acc" tb_mesh_compare -do "run -all; exit"

# Quick test (PHANTOM only)
vlog -quiet -work work design/rtl/noc_top_phantom.sv
vsim -c -voptargs="+acc" tb_mesh_drain -do "run -all; exit"
```
