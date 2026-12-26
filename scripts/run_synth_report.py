#!/usr/bin/env python3
"""
Runs open-source Yosys synthesis across key submodules and tactical_link_top,
writing exact measured LUT/FF/cell statistics to docs/synth_report.md.
"""
import re
import subprocess
from pathlib import Path

TARGETS = [
    ("aes128_core", ["rtl/aes128_core.v"]),
    ("viterbi_dec_hard", ["rtl/viterbi_dec_hard.v"]),
    ("async_fifo_cdc", ["rtl/async_fifo_cdc.v"]),
    (
        "tactical_link_top",
        [
            "rtl/rst_sync.v",
            "rtl/async_fifo_cdc.v",
            "rtl/crc16_ccitt.v",
            "rtl/aes128_core.v",
            "rtl/conv_fec_enc.v",
            "rtl/viterbi_dec_hard.v",
            "rtl/dsss_spreader.v",
            "rtl/dsss_despreader.v",
            "rtl/tactical_link_top.v",
        ],
    ),
]


def parse_stat(text: str):
    cells = 0
    luts = 0
    ffs = 0
    muxes = 0
    carries = 0
    wires = 0
    wire_bits = 0
    detail = []

    m_cells = re.search(r"Number of cells:\s+(\d+)", text)
    if m_cells:
        cells = int(m_cells.group(1))
    m_wires = re.search(r"Number of wires:\s+(\d+)", text)
    if m_wires:
        wires = int(m_wires.group(1))
    m_wbits = re.search(r"Number of wire bits:\s+(\d+)", text)
    if m_wbits:
        wire_bits = int(m_wbits.group(1))

    # Count Xilinx primitives reported by synth_xilinx
    for line in text.splitlines():
        m = re.match(r"\s+(LUT\d|FD[A-Z]+|MUXF\d|CARRY\d|RAM\d+[A-Z0-9]*|SRL\w+|\$_[A-Z0-9_]+)\s+(\d+)", line)
        if m:
            ctype, cnt = m.group(1), int(m.group(2))
            detail.append((ctype, cnt))
            if ctype.startswith("LUT"):
                luts += cnt
            elif ctype.startswith("FD"):
                ffs += cnt
            elif ctype.startswith("MUXF"):
                muxes += cnt
            elif ctype.startswith("CARRY"):
                carries += cnt
    return {
        "cells": cells,
        "luts": luts,
        "ffs": ffs,
        "muxes": muxes,
        "carries": carries,
        "wires": wires,
        "wire_bits": wire_bits,
        "detail": detail,
    }


def run_yosys_xilinx(top: str, files: list):
    cmd = (
        f"read_verilog {' '.join(files)}; "
        f"synth_xilinx -flatten -noiopad -top {top}; "
        f"stat -top {top}"
    )
    proc = subprocess.run(
        ["yosys", "-p", cmd],
        capture_output=True,
        text=True,
        check=True,
    )
    return proc.stdout + proc.stderr


def main():
    Path("docs").mkdir(exist_ok=True)
    results = []
    raw_sections = []

    for top, files in TARGETS:
        print(f"Synthesizing {top} with Yosys (synth_xilinx -flatten -noiopad)...")
        out = run_yosys_xilinx(top, files)
        idx = out.rfind(f"=== {top} ===")
        end_idx = out.find("End of script.", idx) if idx != -1 else -1
        snippet = out[idx:end_idx].strip() if (idx != -1 and end_idx != -1) else (out[idx:].strip() if idx != -1 else out)
        stats = parse_stat(snippet)
        results.append((top, stats))
        raw_sections.append((top, snippet))
        print(
            f"  {top}: cells={stats['cells']} LUTs={stats['luts']} "
            f"FFs={stats['ffs']} MUXF={stats['muxes']} CARRY={stats['carries']}"
        )

    ver = subprocess.check_output(["yosys", "-V"], text=True).strip()

    md = [
        "# Open-Source Yosys Synthesis Report",
        "",
        f"Synthesized using `{ver}` with `synth_xilinx -flatten -noiopad` (7-series Xilinx cell mapping, no I/O buffers).",
        "",
        "> **Scope & Disclaimer**: These figures are **open-source Yosys logic synthesis estimates** (cell, LUT, and FF counts before placement, routing, and physical packing). They are **NOT** Vivado post-implementation utilization, **NOT** RFSoC/Zynq hardware timing sign-off, and do **NOT** report WNS/TNS/Fmax.",
        "",
        "## Summary Table (Xilinx 7-Series Primitive Mapping)",
        "",
        "| Module | Total Cells | LUTs (`LUT1–6`) | Flip-Flops (`FD*`) | `MUXF7/8` | `CARRY4` | Wire Bits |",
        "| :--- | :---: | :---: | :---: | :---: | :---: | :---: |",
    ]
    for top, s in results:
        md.append(
            f"| `{top}` | {s['cells']:,} | {s['luts']:,} | {s['ffs']:,} | "
            f"{s['muxes']:,} | {s['carries']:,} | {s['wire_bits']:,} |"
        )

    md.extend([
        "",
        "## Notes on Architecture Sizing",
        "- **`aes128_core`**: Shares a single 4-byte `SubWord(RotWord)` path across both forward and inverse key expansion (zero 11x128-bit key schedule RAM — saves 1,280 FFs). Full FIPS-197 forward S-box + inverse S-box LUTs account for most combinational LUTs; `tactical_link_top` instantiates two cores (TX encrypt + RX decrypt).",
        "- **`viterbi_dec_hard`**: Uses a compact `TB_DEPTH=16` sliding-window survivor shift register (64 FFs) and normalized 8-bit path metrics (32 FFs).",
        "- **`async_fifo_cdc`**: Parameterized default `DATA_WIDTH=8, ADDR_WIDTH=4` (depth 16); synthesized standalone here as distributed RAM (`RAM32M`/`FD*`) + Gray-code pointers and 2-FF `ASYNC_REG` synchronizers.",
        "",
        "## Raw Yosys `stat` Output",
        "",
    ])

    for top, raw in raw_sections:
        md.append(f"<details><summary><code>{top}</code></summary>\n")
        md.append("```text")
        idx = raw.rfind(f"=== {top} ===")
        if idx == -1:
            idx = raw.rfind("Number of wires:")
        end_idx = raw.find("End of script.", idx) if idx != -1 else -1
        snippet = raw[idx:end_idx].strip() if (idx != -1 and end_idx != -1) else (raw[idx:].strip() if idx != -1 else raw)
        md.append(snippet)
        md.append("```\n</details>\n")

    Path("docs/synth_report.md").write_text("\n".join(md))
    print("Wrote docs/synth_report.md")


if __name__ == "__main__":
    main()
