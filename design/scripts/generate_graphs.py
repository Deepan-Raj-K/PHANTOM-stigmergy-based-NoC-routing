import matplotlib
matplotlib.use('Agg')
matplotlib.rcParams['font.family'] = 'Times New Roman'
matplotlib.rcParams['font.size'] = 9

import matplotlib.pyplot as plt
import numpy as np
import csv

# ── Read dataset ──────────────────────────────────────────────────────
rows = []
with open('paper_data_8x8.csv') as f:
    reader = csv.reader(f)
    for r in reader:
        if r and not r[0].startswith('#'):
            rows.append(r)

data = []
for r in rows:
    e = {
        'dut': r[0].strip(),
        'decay': r[1].strip(),
        'pat': r[2].strip(),
        'sent': int(r[3]),
        'rcvd': int(r[4]),
        'deliv': int(r[5]),
        'cyc': int(r[6]),
        'tp': int(r[7]),
        'avg_lat': float(r[8]),
        'max_lat': float(r[9]),
        'avg_hop': float(r[10]),
    }
    data.append(e)

patterns = ['Exhaustive', 'Flood', 'Hotspot', 'Complement', 'Transpose', 'BitReversal']

def get(dut, decay, pat):
    for e in data:
        if e['dut'] == dut and e['decay'] == decay and e['pat'] == pat:
            return e
    return None

# Shared style constants
bar_width = 0.22
dpi_val = 600
hatch_styles = ['', '///', '\\\\']
colors_ieee = ['#4C72B0', '#DD8452', '#55A868']  # B&W-safe via hatching

def format_ax(ax, ylabel, title, no_grid=True):
    ax.set_ylabel(ylabel, fontsize=10)
    ax.set_title(title, fontsize=11, fontweight='bold')
    ax.tick_params(axis='both', labelsize=9)
    if no_grid:
        ax.grid(False)
    ax.set_axisbelow(True)

# ═══════════════════════════════════════════════════════════════════════
#  G1: AvgLat comparison — XY vs OE vs PH (DECAY_PD=8) — grouped bar
# ═══════════════════════════════════════════════════════════════════════
fig, ax = plt.subplots(figsize=(7.0, 2.8))
x = np.arange(len(patterns))

xy_vals  = [get('XY', '-', p)['avg_lat'] for p in patterns]
oe_vals  = [get('OE', '-', p)['avg_lat'] for p in patterns]
ph_vals  = [get('PH', '8', p)['avg_lat'] for p in patterns]

b1 = ax.bar(x - bar_width, xy_vals, bar_width, label='XY',         color='#4C72B0', edgecolor='k', linewidth=0.5, hatch='')
b2 = ax.bar(x,             oe_vals, bar_width, label='OE',          color='#DD8452', edgecolor='k', linewidth=0.5, hatch='///')
b3 = ax.bar(x + bar_width, ph_vals, bar_width, label='PHANTOM',    color='#55A868', edgecolor='k', linewidth=0.5, hatch='\\\\')

ax.set_xticks(x)
ax.set_xticklabels(['Exhst', 'Flood', 'Hotsp', 'Compl', 'Trans', 'BitRev'], fontsize=9)
format_ax(ax, 'Average Latency (cycles)', '')
ax.legend(fontsize=8, loc='upper left', framealpha=0.85)
plt.tight_layout(pad=0.5)
fig.savefig('g1_avg_lat_comparison.png', dpi=dpi_val)
plt.close()
print('G1 saved')

# ═══════════════════════════════════════════════════════════════════════
#  G2: MaxLat comparison — XY vs OE vs PH (DECAY_PD=8) — grouped bar
# ═══════════════════════════════════════════════════════════════════════
fig, ax = plt.subplots(figsize=(7.0, 2.8))

xy_m  = [get('XY', '-', p)['max_lat'] for p in patterns]
oe_m  = [get('OE', '-', p)['max_lat'] for p in patterns]
ph_m  = [get('PH', '8', p)['max_lat'] for p in patterns]

ax.bar(x - bar_width, xy_m, bar_width, label='XY',         color='#4C72B0', edgecolor='k', linewidth=0.5, hatch='')
ax.bar(x,             oe_m, bar_width, label='OE',          color='#DD8452', edgecolor='k', linewidth=0.5, hatch='///')
ax.bar(x + bar_width, ph_m, bar_width, label='PHANTOM',    color='#55A868', edgecolor='k', linewidth=0.5, hatch='\\\\')

ax.set_xticks(x)
ax.set_xticklabels(['Exhst', 'Flood', 'Hotsp', 'Compl', 'Trans', 'BitRev'], fontsize=9)
format_ax(ax, 'Max Latency (cycles)', '')
ax.legend(fontsize=8, loc='upper left', framealpha=0.85)
plt.tight_layout(pad=0.5)
fig.savefig('g2_max_lat_comparison.png', dpi=dpi_val)
plt.close()
print('G2 saved')

# ═══════════════════════════════════════════════════════════════════════
#  G3: DECAY_PD sweep — AvgLat vs DECAY_PD (PH only) — line chart
# ═══════════════════════════════════════════════════════════════════════
fig, ax = plt.subplots(figsize=(4.8, 2.8))
decay_vals = ['4', '8', '16', '32']
markers = ['o', 's', 'D', '^', 'v', '<']
line_styles = ['-', '--', '-.', ':', '-', '--']

for i, pat in enumerate(patterns):
    lat_vals = [get('PH', d, pat)['avg_lat'] for d in decay_vals]
    ax.plot(decay_vals, lat_vals, marker=markers[i], linestyle=line_styles[i],
            label=pat, linewidth=1.5, markersize=5)

ax.set_xlabel('DECAY_PD (cycles)', fontsize=10)
format_ax(ax, 'Average Latency (cycles)', '')
ax.legend(fontsize=7, loc='upper left', framealpha=0.85)
plt.tight_layout(pad=0.5)
fig.savefig('g3_decay_vs_avg_lat.png', dpi=dpi_val)
plt.close()
print('G3 saved')

# ═══════════════════════════════════════════════════════════════════════
#  G4: Throughput (TP) comparison — XY vs OE vs PH (DECAY=8) — bar
# ═══════════════════════════════════════════════════════════════════════
fig, ax = plt.subplots(figsize=(7.0, 2.8))

xy_tp  = [get('XY', '-', p)['tp'] for p in patterns]
oe_tp  = [get('OE', '-', p)['tp'] for p in patterns]
ph_tp  = [get('PH', '8', p)['tp'] for p in patterns]

ax.bar(x - bar_width, xy_tp, bar_width, label='XY',         color='#4C72B0', edgecolor='k', linewidth=0.5, hatch='')
ax.bar(x,             oe_tp, bar_width, label='OE',          color='#DD8452', edgecolor='k', linewidth=0.5, hatch='///')
ax.bar(x + bar_width, ph_tp, bar_width, label='PHANTOM',    color='#55A868', edgecolor='k', linewidth=0.5, hatch='\\\\')

ax.set_xticks(x)
ax.set_xticklabels(['Exhst', 'Flood', 'Hotsp', 'Compl', 'Trans', 'BitRev'], fontsize=9)
ax.set_ylim(0, 1100)
format_ax(ax, 'Throughput (pkts/1000 cyc/node)', '')
ax.legend(fontsize=8, loc='lower left', framealpha=0.85)
plt.tight_layout(pad=0.5)
fig.savefig('g4_throughput_comparison.png', dpi=dpi_val)
plt.close()
print('G4 saved')

# ═══════════════════════════════════════════════════════════════════════
#  G5: AvgHop comparison — XY vs OE vs PH (DECAY=8) — bar
# ═══════════════════════════════════════════════════════════════════════
fig, ax = plt.subplots(figsize=(7.0, 2.8))

xy_h  = [get('XY', '-', p)['avg_hop'] for p in patterns]
oe_h  = [get('OE', '-', p)['avg_hop'] for p in patterns]
ph_h  = [get('PH', '8', p)['avg_hop'] for p in patterns]

ax.bar(x - bar_width, xy_h, bar_width, label='XY',         color='#4C72B0', edgecolor='k', linewidth=0.5, hatch='')
ax.bar(x,             oe_h, bar_width, label='OE',          color='#DD8452', edgecolor='k', linewidth=0.5, hatch='///')
ax.bar(x + bar_width, ph_h, bar_width, label='PHANTOM',    color='#55A868', edgecolor='k', linewidth=0.5, hatch='\\\\')

ax.set_xticks(x)
ax.set_xticklabels(['Exhst', 'Flood', 'Hotsp', 'Compl', 'Trans', 'BitRev'], fontsize=9)
format_ax(ax, 'Average Hops', '')
ax.legend(fontsize=8, loc='upper left', framealpha=0.85)
plt.tight_layout(pad=0.5)
fig.savefig('g5_avg_hop_comparison.png', dpi=dpi_val)
plt.close()
print('G5 saved')

# ═══════════════════════════════════════════════════════════════════════
#  G6: DECAY_PD sweep — MaxLat vs DECAY_PD (PH only) — line chart
# ═══════════════════════════════════════════════════════════════════════
fig, ax = plt.subplots(figsize=(4.8, 2.8))

for i, pat in enumerate(patterns):
    ml_vals = [get('PH', d, pat)['max_lat'] for d in decay_vals]
    ax.plot(decay_vals, ml_vals, marker=markers[i], linestyle=line_styles[i],
            label=pat, linewidth=1.5, markersize=5)

ax.set_xlabel('DECAY_PD (cycles)', fontsize=10)
format_ax(ax, 'Max Latency (cycles)', '')
ax.legend(fontsize=7, loc='upper left', framealpha=0.85)
plt.tight_layout(pad=0.5)
fig.savefig('g6_decay_vs_max_lat.png', dpi=dpi_val)
plt.close()
print('G6 saved')

print('\nAll 6 IEEE-format graphs generated at 600 dpi.')
