# cocotb testbench (https://docs.cocotb.org/en/stable/quickstart.html)
#
#   make                                   all tests (RTL)
#   make COCOTB_TEST_MODULES=test_cpu      one module
#   make COCOTB_TEST_FILTER=test_branches  one test
#   make GATES=yes                         top-level tests on the gate-level netlist

TOPLEVEL_LANG   ?= verilog
SRC_DIR         := $(PWD)/../src
PROJECT_SOURCES := top.sv cpu.sv io.sv

ifneq ($(GATES),yes)

# RTL simulation: Verilator reads the SystemVerilog sources directly.
# Fall back to Icarus where Verilator isn't installed (the GL test action runs
# `make clean` without GATES=yes, and only ships Icarus).
SIM             ?= $(if $(shell which verilator 2>/dev/null),verilator,icarus)
SIM_BUILD       := sim_build/rtl
VERILOG_SOURCES += $(addprefix $(SRC_DIR)/,$(PROJECT_SOURCES))

# cpu and io on their own (flat-port wrappers), for the unit tests
VERILOG_SOURCES += $(PWD)/unit_wrap.sv

# --timing for the #1 in tb.v; --trace-fst so $dumpfile("tb.fst") is written.
# Lint warnings are checked separately (`just lint`), so don't fail the build on them.
EXTRA_ARGS      += --timing --trace-fst --trace-structs -Wno-fatal

else

# Gate-level simulation (Icarus: the PDK cell models use UDP primitives)
SIM             ?= icarus
FST             ?= -fst
SIM_BUILD       := sim_build/gl
COMPILE_ARGS    += -DGL_TEST -DFUNCTIONAL -DUSE_POWER_PINS -DSIM -DUNIT_DELAY=\#1
VERILOG_SOURCES += $(PDK_ROOT)/gf180mcuD/libs.ref/gf180mcu_fd_sc_mcu7t5v0/verilog/primitives.v
VERILOG_SOURCES += $(PDK_ROOT)/gf180mcuD/libs.ref/gf180mcu_fd_sc_mcu7t5v0/verilog/gf180mcu_fd_sc_mcu7t5v0.v

# Copied in by the GDS workflow
VERILOG_SOURCES += $(PWD)/gate_level_netlist.v

# cpu_dut / io_dut only exist in RTL simulation
export GATES

endif

# Lets the testbench `include design files
COMPILE_ARGS    += -I$(SRC_DIR)

VERILOG_SOURCES += $(PWD)/tb.v
TOPLEVEL        := tb

# Comma-separated, without .py
COCOTB_TEST_MODULES ?= test_cpu,test_io,test_top

include $(shell cocotb-config --makefiles)/Makefile.sim
