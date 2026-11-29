# dv/cocotb/Makefile — cocotb + Verilator verification for MIST-ES
TOPLEVEL_LANG = verilog
SIM ?= verilator
TOPLEVEL = mist_es_soc
MODULE = test_mist_es_cocotb
override VLT_VERSION := 5.049

ROOT := $(abspath ../..)
R := $(ROOT)/rtl
C := $(ROOT)/rtl/common

VERILOG_SOURCES = \
	$(C)/mist_es_pkg.sv \
	$(C)/mist_es_alu.sv \
	$(C)/mist_es_regfile.sv \
	$(C)/mist_es_muldiv.sv \
	$(C)/mist_es_csr.sv \
	$(C)/mist_es_rvc.sv \
	$(C)/mist_es_immgen.sv \
	$(C)/mist_es_branch.sv \
	$(C)/mist_es_decode.sv \
	$(C)/mist_es_pmp.sv \
	$(R)/mist_es_core.sv \
	$(R)/mist_es_debug.sv \
	$(R)/mist_es_soc.sv

EXTRA_ARGS += -I$(C) -I$(R) -DMIST_ES_SECURE \
	--timing --coverage-line \
	-Wno-fatal -Wno-WIDTHEXPAND -Wno-WIDTHTRUNC -Wno-UNUSEDSIGNAL -Wno-PINMISSING -Wno-CASEINCOMPLETE

PLUSARGS += +verilator+coverage+file+$(ROOT)/sim/cov_cocotb.dat

include $(shell cocotb-config --makefiles)/Makefile.sim
