# FPGA Tactical Secure Comms Link (`fpga-dsss-secure-comms`)

Synthesizable Verilog-2001 baseband communications transceiver implementing **FIPS-197 AES-128 encryption/decryption**, **CRC-16-CCITT framing**, **Rate-1/2 K=3 convolutional FEC + hard-decision Viterbi decoding**, **configurable 15/31-chip BPSK DSSS anti-jam spreading/despreading**, and **multi-clock Gray-code asynchronous FIFO CDC** with Vivado XDC timing constraints.

Designed for clean portability across **Icarus Verilog**, **Verilator (`-Wall`)**, **Yosys**, and **Xilinx Vivado** (7-Series / UltraScale+ / RFSoC).

---

## Architecture & Clock Domains

```mermaid
flowchart LR
    subgraph D1["tx_clk (50.0 MHz)"]
        PT["tx_plaintext\n+ tx_key (128b)"] --> AES_E["aes128_core\nEncrypt (11 cyc)"]
        AES_E --> CRC_G["crc16_ccitt\n0x1021 / 0xFFFF"]
        CRC_G --> FEC["conv_fec_enc\nK=3, R=1/2\n(G0=7, G1=5 oct)"]
    end

    CDC1[("async_fifo_cdc\nGray-Code Ptrs\n2-FF ASYNC_REG")]

    subgraph D2["chip_clk (100.0 MHz)"]
        HDR["Preamble 0x55\n+ SFD 0xD3"] --> SP["dsss_spreader\n15/31-chip m-seq"]
        SP --> CH[["Exposed Signed\nChip Channel\n(Jamming / Noise)"]]
        CH --> DSP["dsss_despreader\nMatched Filter\n+ Peak Sync"]
        DSP --> SFD["SFD Hunter\n(12'h5D3)"]
    end

    CDC2[("async_fifo_cdc\nGray-Code Ptrs\n2-FF ASYNC_REG")]

    subgraph D3["rx_clk (73.0 MHz)"]
        VIT["viterbi_dec_hard\n4-state ACS\nTB_DEPTH=16"] --> CRC_C["crc16_ccitt\nVerify == 0x0000"]
        CRC_C --> AES_D["aes128_core\nDecrypt (21 cyc)"]
        AES_D --> OUT["rx_plaintext\n+ rx_crc_ok"]
    end

    FEC --> CDC1 --> HDR
    SFD --> CDC2 --> VIT
```

See [`docs/ARCHITECTURE_AND_CDC.md`](docs/ARCHITECTURE_AND_CDC.md) for frame format, reset synchronization (`rst_sync.v`), Gray-pointer CDC proofs, and field-hardening security notes (e.g., upgrading ECB+CRC-16 to AES-GCM/CCM for deployed radios).

---

## Key Features & Module Layout

| File | Description |
| :--- | :--- |
| `rtl/aes128_core.v` | Iterative FIPS-197 AES-128 encrypt (11 cyc) & standard inverse-cipher decrypt (21 cyc), on-the-fly forward/reverse key expansion sharing one 4-byte `SubWord(RotWord)` path |
| `rtl/crc16_ccitt.v` | Parameterized CRC-16-CCITT-FALSE (`0x1021`, init `0xFFFF`) supporting byte- (`DATA_WIDTH=8`) and bit-stream (`DATA_WIDTH=1`) generation and zero-remainder checking |
| `rtl/conv_fec_enc.v` | Rate-1/2, `K=3` convolutional encoder (`G0=3'b111`, `G1=3'b101`) with autonomous 2-bit zero tail flushing |
| `rtl/viterbi_dec_hard.v` | Hard-decision 4-state Viterbi decoder with Hamming BMU, min-metric-normalized saturating ACS, `TB_DEPTH=16` sliding-window traceback, and frame-end drain |
| `rtl/dsss_spreader.v` | Zero-bubble BPSK DSSS spreader using configurable Fibonacci LFSR m-sequences (`15-chip`: `x^4+x+1`, `31-chip`: `x^5+x^2+1`) |
| `rtl/dsss_despreader.v` | Sliding matched-filter correlator despreader with correlation-peak acquisition, tracking lock, signed RX chip input, and optional `HARD_CLIP=1` pulsed-jammer limiter |
| `rtl/async_fifo_cdc.v` | Parameterized Cummings SNUG-2002 dual-clock FIFO with Gray-code pointers, `(* ASYNC_REG = "TRUE" *)` 2-FF synchronizers, and FWFT output |
| `rtl/rst_sync.v` | Asynchronous-assert, synchronous-deassert per-domain reset synchronizer |
| `rtl/tactical_link_top.v` | Complete 3-clock end-to-end baseband link (`tx_clk` → `chip_clk` → `rx_clk`) with preamble+SFD RF framing and exposed channel interface |
| `constraints/timing.xdc` | Vivado XDC template for `50 / 100 / 73 MHz` async clocks, `set_clock_groups -asynchronous`, `set_max_delay -datapath_only` CDC bounds, and I/O delay templates |

---

## Verification Results

All RTL passed **`verilator --lint-only -Wall`** with **zero warnings** and passed all **4 Icarus Verilog (`-g2005`) self-checking testbenches** (`27/27` checks, `0` failures).

### 1. AES-128 FIPS-197 KATs & CRC-16 (`tb/tb_aes128.v` — 12 PASS, 0 FAIL)
| Test Case | Latency | Verified Output | Status |
| :--- | :---: | :--- | :---: |
| FIPS-197 App C.1 Encrypt | 11 cyc | `69c4e0d86a7b0430d8cdb78070b4c55a` | PASS |
| FIPS-197 App C.1 Decrypt | 21 cyc | `00112233445566778899aabbccddeeff` | PASS |
| FIPS-197 App B Encrypt | 11 cyc | `3925841d02dc09fbdc118597196a0b32` | PASS |
| FIPS-197 App B Decrypt | 21 cyc | `3243f6a8885a308d313198a2e0370734` | PASS |
| NIST All-Zero Key Enc / Dec | 11 / 21 cyc | `66e94bd4ef8a2c3b884cfa59ca342b2e` / `00..00` | PASS |
| Custom Payload Round-Trip | 11 / 21 cyc | Exact plaintext recovery (`55aa1234...5a5a`) | PASS |
| CRC-16 Byte & Bit (`"123456789"`) | — | `0x29B1`, check `crc_ok=1` (`0x0000`), tamper `crc_ok=0` | PASS |

### 2. Multi-Clock Async FIFO CDC Stress (`tb/tb_async_fifo_cdc.v` — PASS)
- Incommensurate clocks: **`50.0 MHz` vs. `73.3 MHz`** (`DEPTH=16`, `DATA_WIDTH=16`).
- Full/empty boundary & overflow-write rejection: **16 / 16 matched**, full asserted cleanly at 16, overflow writes dropped safely.
- Concurrent bidirectional stress: **1,200** Slow→Fast + **1,200** Fast→Slow (with `wr_full` backpressure hit) + **16** boundary = **2,416 CDC transfers, 0 lost/corrupted words**.

### 3. Convolutional FEC & DSSS Anti-Jam (`tb/tb_fec_dsss.v` — 10 PASS, 0 FAIL)
- **Conv FEC + Hard Viterbi**: Recovered 64-bit frames with **0 decoded errors** under `0, 1, 2, 3, and 5` spread coded-bit errors (`tail=00`).
- **15-Chip DSSS (`x^4+x+1`, 11.76 dB PG)**: Blind acquisition + **0 symbol errors** with `0/15`, **`5/15`** (`min|corr|=5`), and **`6/15`** (`min|corr|=3`) flipped chips per payload symbol, plus **5/15 high-amplitude `±7` pulsed jammer spikes** using `HARD_CLIP=1`.
- **31-Chip DSSS (`x^5+x^2+1`, 14.91 dB PG)**: Blind acquisition + **0 symbol errors** with **`12/31`** flipped chips per payload symbol (`min|corr|=7`).

### 4. Full End-to-End 3-Clock Tactical Link (`tb/tb_tactical_link_top.v` — 4 PASS, 0 FAIL)
Asynchronously clocked at **`tx_clk=50.0 MHz`**, **`chip_clk=100.0 MHz` (`+1.7 ns` phase)**, **`rx_clk=73.0 MHz` (`+0.5 ns` phase)**:
- `E2E_Clean_AppC1`: `crc_ok=1`, exact FIPS-197 App C.1 plaintext recovered.
- `E2E_Jammed_5of15Chips_Plus2SymErr`: **`1,480` flipped chips** (5/15 chips on every payload symbol + 2 full coded-bit inversions fixed by Viterbi!) → `crc_ok=1`, exact FIPS-197 App B plaintext recovered!
- `E2E_Tampered_40SymBurst_CRCFail`: 40-symbol burst inversion (`600` chips) → **`crc_ok=0`** (integrity failure detected!).
- `E2E_Recovery_Clean`: Clean packet immediately after tampered frame → `crc_ok=1`, exact plaintext recovered (confirms `reacq` + Viterbi reset hygiene).

---

## BER & Anti-Jam Monte Carlo Analysis

Generated by [`scripts/ber_analysis.py`](scripts/ber_analysis.py) (full tables in [`docs/ber_report.md`](docs/ber_report.md)):

| AWGN (`BER vs. Eb/N0`) | Narrowband CW Jamming (`BER vs. J/S`, `f_j/f_c ~ U[0.05, 0.45]`) |
| :---: | :---: |
| ![BER vs Eb/N0](docs/images/ber_vs_ebn0.png) | ![Anti-Jam Margin](docs/images/anti_jam_margin.png) |

- **AWGN Coding Gain (`BER = 1e-3`)**: Uncoded BPSK ≈ `6.85 dB` vs. K=3 Hard Viterbi ≈ `5.54 dB` (**`1.31 dB` coding gain**); 15-chip DSSS + FEC tracks bare FEC (`≈ 5.96 dB`).
- **Narrowband Tone Jamming Tolerance (`BER = 1e-2`, equal chip power)**:
  - Uncoded BPSK: `> 1%` BER even at `J/S = -4 dB` (`3.07e-2`).
  - 15-Chip DSSS only: **`6.59 dB`**
  - 15-Chip DSSS + K=3 Hard Viterbi: **`7.38 dB`** (`11.2×` lower BER than uncoded 15-chip at `J/S = 6 dB`).
  - 31-Chip DSSS + K=3 Hard Viterbi: **`9.04 dB`** (`0` errors at `6 dB`; `15.9×` lower BER than 15-chip+FEC at `8 dB`).

---

## Open-Source Yosys Synthesis Summary

Measured with `Yosys 0.33` using `synth_xilinx -flatten -noiopad` (full details in [`docs/synth_report.md`](docs/synth_report.md)):

| Module | Total Cells | LUTs (`LUT1–6`) | Flip-Flops (`FD*`) | `MUXF7/8` | `CARRY4` |
| :--- | :---: | :---: | :---: | :---: | :---: |
| `aes128_core` (standalone, enc+dec) | 4,788 | 2,777 | 522 | 960 | 2 |
| `viterbi_dec_hard` (`TB_DEPTH=16`) | 767 | 458 | 110 | 32 | 46 |
| `async_fifo_cdc` (`8b × 16`) | 108 | 20 | 40 | 0 | 4 |
| **`tactical_link_top` (full 3-clock link)** | **10,728** | **5,227** | **2,141** | **1,092** | **82** |

*Because `tactical_link_top` ties TX `enc_dec=0` and RX `enc_dec=1`, constant propagation prunes unused inverse/forward logic in each core — fitting the entire transceiver into `5,227 LUTs` and `2,141 FFs`.*

---

## Verification Matrix: Verified vs. Pending

| Item | Status | Tool / Evidence |
| :--- | :---: | :--- |
| Verilog-2001/2005 strict lint | **Verified** | `verilator --lint-only -Wall` (0 warnings) |
| AES-128 NIST FIPS-197 App B & C.1 Enc/Dec | **Verified** | `iverilog` + `vvp` (`tb/tb_aes128.v`, 12/12 PASS) |
| CRC-16-CCITT byte & bit-stream gen/check | **Verified** | `iverilog` + `vvp` (`tb/tb_aes128.v`) |
| Dual-clock async FIFO CDC (`50 ↔ 73.3 MHz`) | **Verified** | `iverilog` + `vvp` (`2,416` transfers, 0 errors) |
| K=3 FEC + hard Viterbi & 15/31-chip DSSS anti-jam | **Verified** | `iverilog` + `vvp` (`tb/tb_fec_dsss.v`, 10/10 PASS) |
| Full 3-clock end-to-end link + jamming + tamper | **Verified** | `iverilog` + `vvp` (`tb/tb_tactical_link_top.v`, 4/4 PASS) |
| AWGN & narrowband CW tone jamming BER curves | **Verified** | `scripts/ber_analysis.py` (`docs/ber_report.md`) |
| Generic 7-series LUT / FF / cell counts | **Verified** | `Yosys 0.33 synth_xilinx` (`docs/synth_report.md`) |
| Vivado post-implementation utilization & WNS/TNS/Fmax | **Pending** | Requires Vivado + target FPGA part (XDC ready) |
| Vivado `report_cdc` / `set_bus_skew` sign-off | **Pending** | Requires Vivado CDC analyzer on target netlist |
| Hardware-in-the-loop RF / SDR / over-the-air test | **Pending** | Requires RFSoC / Zynq + ADC/DAC front-end |

---

## Quickstart

```bash
make lint     # Verilator -Wall across all RTL modules
make sim      # Run all 4 Icarus Verilog self-checking testbenches
make ber      # Regenerate AWGN & anti-jam PNG plots + docs/ber_report.md
make synth    # Run Yosys synth_xilinx report -> docs/synth_report.md
make all      # Run lint + sim + ber + synth
```

## License
MIT License — see [`LICENSE`](LICENSE).
