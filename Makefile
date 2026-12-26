# =============================================================================
# Makefile: fpga-dsss-secure-comms
# Targets:  lint | sim-aes | sim-cdc | sim-fec | sim-top | ber | synth | all | clean
# =============================================================================
IVERILOG  ?= iverilog
VVP       ?= vvp
VERILATOR ?= verilator
YOSYS     ?= yosys
PYTHON    ?= python3

RTL_ALL := rtl/rst_sync.v \
           rtl/async_fifo_cdc.v \
           rtl/crc16_ccitt.v \
           rtl/aes128_core.v \
           rtl/conv_fec_enc.v \
           rtl/viterbi_dec_hard.v \
           rtl/dsss_spreader.v \
           rtl/dsss_despreader.v \
           rtl/tactical_link_top.v

.PHONY: all lint sim-aes sim-cdc sim-fec sim-top sim ber synth clean

all: lint sim ber synth

sim: sim-aes sim-cdc sim-fec sim-top

lint:
	$(VERILATOR) --lint-only -Wall -Irtl $(RTL_ALL) --top-module tactical_link_top
	$(VERILATOR) --lint-only -Wall -GDATA_WIDTH=1 rtl/crc16_ccitt.v

sim-aes:
	@mkdir -p sim
	$(IVERILOG) -g2005 -Wall -o sim/tb_aes128.vvp rtl/aes128_core.v rtl/crc16_ccitt.v tb/tb_aes128.v
	$(VVP) sim/tb_aes128.vvp

sim-cdc:
	@mkdir -p sim
	$(IVERILOG) -g2005 -Wall -o sim/tb_async_fifo_cdc.vvp rtl/rst_sync.v rtl/async_fifo_cdc.v tb/tb_async_fifo_cdc.v
	$(VVP) sim/tb_async_fifo_cdc.vvp

sim-fec:
	@mkdir -p sim
	$(IVERILOG) -g2005 -Wall -o sim/tb_fec_dsss.vvp rtl/conv_fec_enc.v rtl/viterbi_dec_hard.v rtl/dsss_spreader.v rtl/dsss_despreader.v tb/tb_fec_dsss.v
	$(VVP) sim/tb_fec_dsss.vvp

sim-top:
	@mkdir -p sim
	$(IVERILOG) -g2005 -Wall -o sim/tb_tactical_link_top.vvp $(RTL_ALL) tb/tb_tactical_link_top.v
	$(VVP) sim/tb_tactical_link_top.vvp

ber:
	$(PYTHON) scripts/ber_analysis.py

synth:
	@mkdir -p docs
	$(PYTHON) scripts/run_synth_report.py

clean:
	rm -rf sim/*.vvp sim/*.vcd sim/obj_dir __pycache__ scripts/__pycache__
