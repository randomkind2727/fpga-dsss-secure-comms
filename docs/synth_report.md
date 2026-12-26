# Open-Source Yosys Synthesis Report

Synthesized using `Yosys 0.33 (git sha1 2584903a060)` with `synth_xilinx -flatten -noiopad` (7-series Xilinx cell mapping, no I/O buffers).

> **Scope & Disclaimer**: These figures are **open-source Yosys logic synthesis estimates** (cell, LUT, and FF counts before placement, routing, and physical packing). They are **NOT** Vivado post-implementation utilization, **NOT** RFSoC/Zynq hardware timing sign-off, and do **NOT** report WNS/TNS/Fmax.

## Summary Table (Xilinx 7-Series Primitive Mapping)

| Module | Total Cells | LUTs (`LUT1–6`) | Flip-Flops (`FD*`) | `MUXF7/8` | `CARRY4` | Wire Bits |
| :--- | :---: | :---: | :---: | :---: | :---: | :---: |
| `aes128_core` | 4,788 | 2,777 | 522 | 960 | 2 | 12,748 |
| `viterbi_dec_hard` | 767 | 458 | 110 | 32 | 46 | 1,711 |
| `async_fifo_cdc` | 108 | 20 | 40 | 0 | 4 | 198 |
| `tactical_link_top` | 10,728 | 5,227 | 2,141 | 1,092 | 82 | 29,210 |

## Notes on Architecture Sizing
- **`aes128_core`**: Shares a single 4-byte `SubWord(RotWord)` path across both forward and inverse key expansion (zero 11x128-bit key schedule RAM — saves 1,280 FFs). Full FIPS-197 forward S-box + inverse S-box LUTs account for most combinational LUTs; `tactical_link_top` instantiates two cores (TX encrypt + RX decrypt).
- **`viterbi_dec_hard`**: Uses a compact `TB_DEPTH=16` sliding-window survivor shift register (64 FFs) and normalized 8-bit path metrics (32 FFs).
- **`async_fifo_cdc`**: Parameterized default `DATA_WIDTH=8, ADDR_WIDTH=4` (depth 16); synthesized standalone here as distributed RAM (`RAM32M`/`FD*`) + Gray-code pointers and 2-FF `ASYNC_REG` synchronizers.

## Raw Yosys `stat` Output

<details><summary><code>aes128_core</code></summary>

```text
=== aes128_core ===

   Number of wires:               3782
   Number of wire bits:          12748
   Number of public wires:         615
   Number of public wire bits:    6642
   Number of memories:               0
   Number of memory bits:            0
   Number of processes:              0
   Number of cells:               4788
     BUFG                            1
     CARRY4                          2
     FDCE                          521
     FDPE                            1
     INV                           526
     LUT1                           12
     LUT2                          356
     LUT3                          364
     LUT4                          204
     LUT5                          172
     LUT6                         1669
     MUXF7                         658
     MUXF8                         302
```
</details>

<details><summary><code>viterbi_dec_hard</code></summary>

```text
=== viterbi_dec_hard ===

   Number of wires:                527
   Number of wire bits:           1711
   Number of public wires:         100
   Number of public wire bits:     466
   Number of memories:               0
   Number of memory bits:            0
   Number of processes:              0
   Number of cells:                767
     BUFG                            1
     CARRY4                         46
     FDCE                           89
     FDPE                           21
     INV                           120
     LUT1                            4
     LUT2                           92
     LUT3                          104
     LUT4                           41
     LUT5                          134
     LUT6                           83
     MUXF7                          25
     MUXF8                           7

Warnings: 1 unique messages, 1 total
```
</details>

<details><summary><code>async_fifo_cdc</code></summary>

```text
=== async_fifo_cdc ===

   Number of wires:                 79
   Number of wire bits:            198
   Number of public wires:          26
   Number of public wire bits:      88
   Number of memories:               0
   Number of memory bits:            0
   Number of processes:              0
   Number of cells:                108
     BUFG                            2
     CARRY4                          4
     FDCE                           39
     FDPE                            1
     INV                            40
     LUT2                           12
     LUT5                            6
     LUT6                            2
     RAM32M                          2
```
</details>

<details><summary><code>tactical_link_top</code></summary>

```text
=== tactical_link_top ===

   Number of wires:               8235
   Number of wire bits:          29210
   Number of public wires:        1564
   Number of public wire bits:   16179
   Number of memories:               0
   Number of memory bits:            0
   Number of processes:              0
   Number of cells:              10728
     BUFG                            3
     CARRY4                         82
     FDCE                         2082
     FDPE                           59
     INV                          2181
     LUT1                            2
     LUT2                         1054
     LUT3                          561
     LUT4                          324
     LUT5                          480
     LUT6                         2806
     MUXF7                         905
     MUXF8                         187
     RAM32M                          2

Warnings: 2 unique messages, 4 total
```
</details>
