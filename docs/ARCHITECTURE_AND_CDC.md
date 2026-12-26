# Architecture & Clock-Domain Crossing (CDC) Design

## 1. End-to-End Datapath & Framing

`tactical_link_top` implements a complete three-clock tactical baseband link targeting aerospace/defence SDR and relay platforms (e.g., UAV BLOS swarm telemetry, HAPS links, anti-jam command uplinks).

```mermaid
flowchart LR
    subgraph TX["tx_clk Domain (50 MHz)"]
        PT[128-bit Plaintext + Key] --> AES_E["aes128_core\n(Encrypt, 11 cyc)"]
        AES_E --> CRC_G["crc16_ccitt\n(0x1021, Init 0xFFFF)"]
        CRC_G --> FEC["conv_fec_enc\n(R=1/2, K=3, 2 tail bits)"]
    end

    FIFO1[("async_fifo_cdc\nGray-Code Pointers\n2-FF ASYNC_REG")]

    subgraph RF["chip_clk Domain (100 MHz)"]
        HDR["Preamble 0x55\n+ SFD 0xD3"] --> SP["dsss_spreader\n(15/31-chip m-seq)"]
        SP --> CH[["Exposed Signed\nBaseband Channel\n(Jamming / Noise)"]]
        CH --> DSP["dsss_despreader\n(Matched Filter\n+ Peak Sync)"]
        DSP --> SFD["SFD Hunter\n(12'h5D3)"]
    end

    FIFO2[("async_fifo_cdc\nGray-Code Pointers\n2-FF ASYNC_REG")]

    subgraph RX["rx_clk Domain (73 MHz)"]
        VIT["viterbi_dec_hard\n(4-state ACS,\nTB_DEPTH=16)"] --> CRC_C["crc16_ccitt\n(Verify == 0x0000)"]
        CRC_C --> AES_D["aes128_core\n(Decrypt, 21 cyc)"]
        AES_D --> OUT["128-bit Plaintext\n+ rx_crc_ok"]
    end

    FEC --> FIFO1 --> HDR
    SFD --> FIFO2 --> VIT
```

### Over-the-Air Frame Format
| Field | Length (uncoded / coded) | Purpose |
| :--- | :---: | :--- |
| Preamble | 8 bits (`0x55`, alternating `01010101`) | Blind chip-level matched-filter acquisition (`locked=1`) |
| Start Frame Delimiter (SFD) | 8 bits (`0xD3`) | Frame & dibit (`{g0, g1}`) alignment (`12'h5D3` match tolerates losing up to 4 initial preamble bits during acquisition) |
| Encrypted Payload | 128 bits (`aes128_core` ciphertext) | FIPS-197 block confidentiality |
| Frame Check Sequence | 16 bits (`crc16_ccitt`) | Integrity check over ciphertext (`0x1021`, init `0xFFFF`) |
| Convolutional Tail | 2 zero bits | Terminates K=3 trellis back to state `2'b00` |
| **FEC-Encoded Body** | **292 coded bits (146 dibits)** | Transmitted MSB-first, 15 chips/bit = **4,380 payload chips** (+ 240 header chips = **4,620 chips/frame**) |

## 2. Clock-Domain Crossing (CDC) Strategy

The design operates across **three genuinely asynchronous, incommensurate clock domains**:

| Domain | Nominal Freq | Period | Primary Functions |
| :--- | :---: | :---: | :--- |
| `tx_clk` | `50.0 MHz` | `20.000 ns` | `aes128_core` (enc), `crc16_ccitt` (gen), `conv_fec_enc`, TX FSM |
| `chip_clk` | `100.0 MHz` | `10.000 ns` | Preamble/SFD framer, `dsss_spreader`, `dsss_despreader`, SFD hunter |
| `rx_clk` | `73.0 MHz` | `13.699 ns` | `viterbi_dec_hard`, `crc16_ccitt` (check), `aes128_core` (dec), RX FSM |

### Safe Crossing Mechanisms
1. **Gray-Code Asynchronous FIFOs (`rtl/async_fifo_cdc.v`)**:
   - Based on the Cummings SNUG-2002 dual-clock architecture.
   - Binary pointers increment solely within their owning clock domain; Gray-coded copies `(bin >> 1) ^ bin` guarantee **at most 1 bit transitions per clock edge**, preventing coherent multi-bit metastability skew.
   - Pointer crossings pass through 2-stage flip-flop synchronizers (`wr_gray_sync1/2`, `rd_gray_sync1/2`) annotated with `(* ASYNC_REG = "TRUE" *)` so Vivado co-locates synchronizer stages inside a single slice to maximize MTBF.
   - Exact full detection compares `wr_gray_next` against `{~rd_gray_sync2[PTR_W-1:PTR_W-2], rd_gray_sync2[PTR_W-3:0]}`; exact empty detection compares `rd_gray_next == wr_gray_sync2`.
   - Distributed RAM payload reads (`rd_data = mem[rd_bin[ADDR_WIDTH-1:0]]`) are strictly read after `wr_gray` has synchronized across two `rd_clk` edges, so `mem[addr]` is guaranteed stable before sampling.
   - **No combinational paths cross domains**, and no cross-domain control flags (`sof`/`eof`) bypass the RF framing layer.
2. **Independent Reset Synchronizers (`rtl/rst_sync.v`)**:
   - Global `arst_n` enters three separate 2-stage `rst_sync` blocks (`u_tx_rst_sync`, `u_chip_rst_sync`, `u_rx_rst_sync`): **asynchronous assert, synchronous deassert** within each respective clock domain.
3. **Static Timing Analysis (STA) Constraints (`constraints/timing.xdc`)**:
   - Declares all three clocks via `create_clock` and isolates them with `set_clock_groups -asynchronous`.
   - Adds explicit `set_max_delay -datapath_only 10.000` constraints on both Gray-coded CDC pointer buses (bounded below the minimum period of either domain) to prevent excessive routing skew between bits of a Gray pointer.
   - Marks `arst_n` entry into `rst_sync` with `set_false_path` and reinforces `ASYNC_REG` properties.

## 3. DSP & FEC Architecture Details

### Convolutional Code & Hard Viterbi (`conv_fec_enc.v`, `viterbi_dec_hard.v`)
- Rate `1/2`, constraint length `K=3`, free distance `d_free = 5`.
- Generator polynomials: `G0 = 3'b111` (7 octal: `u[n] ^ u[n-1] ^ u[n-2]`), `G1 = 3'b101` (5 octal: `u[n] ^ u[n-2]`).
- State convention: `s = {u[n-1], u[n-2]}` (4 states: `00, 01, 10, 11`).
- **Path-metric normalization**: Subtracts `min(pm[0..3])` on every incoming symbol step with saturating addition (`PM_WIDTH=8`), eliminating metric overflow on arbitrarily long streams.
- **Traceback**: Parameterized `TB_DEPTH=16` (`> 5×K`), sliding-window shift register (`surv_mem[0]` newest). Supports continuous streaming AND autonomous frame-end `flush_start` draining from `state 00` (`tail_term=1`) or `argmin(pm)` (`tail_term=0`).

### DSSS Spreader & Despreader (`dsss_spreader.v`, `dsss_despreader.v`)
- Fibonacci LFSR m-sequences:
  - **Default 15-chip**: `x^4 + x + 1` (`PN_TAPS=4'b1001`, `PN_SEED=4'b0001`), `PG = 10·log10(15) = 11.76 dB`, max alternating cross-symbol sidelobe = `5`, `SYNC_THRESH = 10`.
  - **31-chip option**: `x^5 + x^2 + 1` (`PN_TAPS=5'b10010`, `PN_SEED=5'b00001`), `PG = 10·log10(31) = 14.91 dB`, max alternating cross-symbol sidelobe = `9`, `SYNC_THRESH = 20`.
- **Signed baseband RX & hard-clipper option**: Accepts `CHIP_WIDTH`-bit signed chips (default 4-bit `-8..+7`). Setting `HARD_CLIP=1` sign-limits incoming chips to `±1`, bounding high-power pulsed/burst jamming chips so a single `+7/-7` spike cannot dominate the linear correlator sum.

## 4. Security & Production Hardening Notes

- **Cryptographic core (`aes128_core.v`)**: Implements standard FIPS-197 encryption (11 cycles) and standard inverse-cipher decryption (21 cycles) with on-the-fly forward and reverse key expansion (`SubWord(RotWord(.))` shared across both directions, eliminating a 1,408-bit expanded key RAM).
- **Important tactical security caveat**: This educational/portfolio link uses **AES-128 ECB (single-block) + unkeyed CRC-16-CCITT** for deterministic NIST KAT verification and bit-error framing diagnostics. A field-deployed tactical radio **must** replace ECB+CRC-16 with an **AEAD mode** (e.g., AES-128-GCM or AES-CCM with nonce/IV, replay protection, and key zeroization), **gate/zeroize `rx_plaintext` whenever authentication fails** (here `rx_plaintext` is intentionally exposed alongside `rx_crc_ok=0` so testbenches can inspect tampered frames), and apply DPA/power-analysis countermeasures (masking/hiding) plus key-port synchronization if keys rotate dynamically.
