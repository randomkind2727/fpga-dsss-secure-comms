# =============================================================================
# Constraints: timing.xdc
# Project:     fpga-dsss-secure-comms
# Target:      Generic Xilinx 7-Series / UltraScale+ Vivado XDC template
#              (adapt IOSTANDARD and PACKAGE_PIN entries for target board,
#               e.g., Zynq-7020 / Kintex-7 / ZCU111 / RFSoC carrier)
# =============================================================================

# -----------------------------------------------------------------------------
# 1. Primary Asynchronous Clock Definitions
#    - tx_clk   :  50.0 MHz (period = 20.000 ns) - TX baseband (AES, CRC, FEC)
#    - chip_clk : 100.0 MHz (period = 10.000 ns) - DSSS spreader / despreader
#    - rx_clk   :  73.0 MHz (period = 13.699 ns) - RX baseband (Viterbi, CRC, AES)
# -----------------------------------------------------------------------------
create_clock -name tx_clk   -period 20.000 [get_ports tx_clk]
create_clock -name chip_clk -period 10.000 [get_ports chip_clk]
create_clock -name rx_clk   -period 13.699 [get_ports rx_clk]

# -----------------------------------------------------------------------------
# 2. Asynchronous Clock Domain Relationships
#    All crossings between tx_clk, chip_clk, and rx_clk are handled via
#    Gray-code async_fifo_cdc instances and 2-FF ASYNC_REG synchronizers.
# -----------------------------------------------------------------------------
set_clock_groups -asynchronous \
    -group [get_clocks tx_clk] \
    -group [get_clocks chip_clk] \
    -group [get_clocks rx_clk]

# -----------------------------------------------------------------------------
# 3. Gray-Code CDC Pointer & Async Reset False/Max-Delay Constraints
#    NOTE: set_max_delay -datapath_only bounds skew on Gray-coded multi-bit
#          pointers to strictly less than one source/destination clock period,
#          preventing >1-bit skew corruption across the CDC boundary even when
#          clock groups are declared asynchronous.
# -----------------------------------------------------------------------------
# FIFO 1: tx_clk (20 ns) -> chip_clk (10 ns)
set_max_delay -datapath_only 10.000 \
    -from [get_cells -hierarchical -filter {NAME =~ *u_tx_to_chip_fifo/wr_gray_reg*}] \
    -to   [get_cells -hierarchical -filter {NAME =~ *u_tx_to_chip_fifo/wr_gray_sync1_reg*}]

set_max_delay -datapath_only 10.000 \
    -from [get_cells -hierarchical -filter {NAME =~ *u_tx_to_chip_fifo/rd_gray_reg*}] \
    -to   [get_cells -hierarchical -filter {NAME =~ *u_tx_to_chip_fifo/rd_gray_sync1_reg*}]

# FIFO 2: chip_clk (10 ns) -> rx_clk (13.699 ns)
set_max_delay -datapath_only 10.000 \
    -from [get_cells -hierarchical -filter {NAME =~ *u_chip_to_rx_fifo/wr_gray_reg*}] \
    -to   [get_cells -hierarchical -filter {NAME =~ *u_chip_to_rx_fifo/wr_gray_sync1_reg*}]

set_max_delay -datapath_only 10.000 \
    -from [get_cells -hierarchical -filter {NAME =~ *u_chip_to_rx_fifo/rd_gray_reg*}] \
    -to   [get_cells -hierarchical -filter {NAME =~ *u_chip_to_rx_fifo/rd_gray_sync1_reg*}]

# Optional bus-skew check (Vivado 2017.1+) on Gray pointers
# set_bus_skew 5.000 -from [get_cells -hier -filter {NAME =~ *u_tx_to_chip_fifo/wr_gray_reg*}] \
#                    -to   [get_cells -hier -filter {NAME =~ *u_tx_to_chip_fifo/wr_gray_sync1_reg*}]

# Async global reset assertion enters rst_sync flip-flops (synchronous deassert)
set_false_path -from [get_ports arst_n] \
    -to [get_cells -hierarchical -filter {NAME =~ *rst_sync/sync_ff_reg*}]

# Keep synchronizer stages co-located inside a single slice for MTBF
set_property ASYNC_REG TRUE [get_cells -hierarchical -filter {NAME =~ *_sync1_reg*}]
set_property ASYNC_REG TRUE [get_cells -hierarchical -filter {NAME =~ *_sync2_reg*}]
set_property ASYNC_REG TRUE [get_cells -hierarchical -filter {NAME =~ *rst_sync/sync_ff_reg*}]

# -----------------------------------------------------------------------------
# 4. I/O Delay Templates (replace min/max with board trace & ADC/DAC t_co/t_su)
# -----------------------------------------------------------------------------
# TX baseband control inputs (relative to tx_clk)
set_input_delay  -clock tx_clk -max 3.000 [get_ports {tx_start tx_key[*] tx_plaintext[*]}]
set_input_delay  -clock tx_clk -min 1.000 [get_ports {tx_start tx_key[*] tx_plaintext[*]}]
set_output_delay -clock tx_clk -max 3.000 [get_ports {tx_ready tx_busy tx_done}]
set_output_delay -clock tx_clk -min 0.500 [get_ports {tx_ready tx_busy tx_done}]

# Chip-rate RF baseband interface (relative to chip_clk, e.g., LVDS DAC/ADC)
set_output_delay -clock chip_clk -max 2.000 [get_ports {tx_chip_valid tx_chip_signed[*] desp_locked rx_sfd_pulse}]
set_output_delay -clock chip_clk -min 0.300 [get_ports {tx_chip_valid tx_chip_signed[*] desp_locked rx_sfd_pulse}]
set_input_delay  -clock chip_clk -max 2.000 [get_ports {rx_chip_valid rx_chip_signed[*]}]
set_input_delay  -clock chip_clk -min 0.500 [get_ports {rx_chip_valid rx_chip_signed[*]}]

# RX baseband outputs (relative to rx_clk)
set_input_delay  -clock rx_clk -max 3.000 [get_ports {rx_key[*]}]
set_input_delay  -clock rx_clk -min 1.000 [get_ports {rx_key[*]}]
set_output_delay -clock rx_clk -max 3.000 [get_ports {rx_valid rx_plaintext[*] rx_crc_ok}]
set_output_delay -clock rx_clk -min 0.500 [get_ports {rx_valid rx_plaintext[*] rx_crc_ok}]

# -----------------------------------------------------------------------------
# 5. Board Pinout Template (COMMENTED — assign for specific FPGA package)
# -----------------------------------------------------------------------------
# set_property -dict {PACKAGE_PIN <PIN> IOSTANDARD LVCMOS33} [get_ports arst_n]
# set_property -dict {PACKAGE_PIN <PIN> IOSTANDARD LVCMOS33} [get_ports tx_clk]
# set_property -dict {PACKAGE_PIN <PIN> IOSTANDARD LVCMOS18} [get_ports chip_clk]
# set_property -dict {PACKAGE_PIN <PIN> IOSTANDARD LVCMOS33} [get_ports rx_clk]
