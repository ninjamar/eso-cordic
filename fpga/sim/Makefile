# cocotb simulation of fpga_top (Verilator): the UART host port, internal SPI
# RAM and the core, without the MMCM. Run from fpga/: make -C sim
TOPLEVEL_LANG = verilog
SIM ?= verilator
SIM_BUILD = sim_build
VERILOG_SOURCES = $(addprefix $(CURDIR)/../,../src/io.sv ../src/cpu.sv ../src/top.sv uart.sv spi_ram.sv host.sv top.sv)
EXTRA_ARGS += --timing -Wno-fatal
TOPLEVEL = fpga_top
COCOTB_TEST_MODULES = test_fpga_top
export PYTHONPATH := $(CURDIR)/../../test:$(PYTHONPATH)
include $(shell cocotb-config --makefiles)/Makefile.sim
