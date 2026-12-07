include config.mk

VERIBLE_FORMAT_FLAGS := \
	--indentation_spaces=4 \
	--wrap_spaces=4 \
	--try_wrap_long_lines=true \
	--named_port_alignment=flush-left \
	--named_parameter_alignment=flush-left \
	--port_declarations_alignment=flush-left \
	--formal_parameters_alignment=flush-left \
	--module_net_variable_alignment=flush-left \
	--case_items_alignment=flush-left \
	--struct_union_members_alignment=flush-left \
	--formal_parameters_indentation=indent \
	--port_declarations_indentation=indent \
	--named_parameter_indentation=indent \
	--named_port_indentation=indent

VIVADO := vivado -mode batch -nolog -nojournal -source

MODE        ?= jtag
FAST        ?= 0
THREADS     ?=
INCREMENTAL ?= 0
LINTER      ?= vivado

BUILD := build

.PHONY: lint synth impl bitstream program ensure-hw-server format all clean check-srcs

HW_SERVER_PORT ?= 3121

check-srcs:
	@for f in $(SRCS) $(XDC); do test -f "$$f" || { echo "error: missing source: $$f" >&2; exit 1; }; done

lint: check-srcs
ifeq ($(LINTER),verilator)
	verilator --lint-only --sv -Wall -Wno-fatal --top-module $(TOP) $(SRCS)
else
	$(VIVADO) scripts/lint.tcl -tclargs $(TOP) $(PART) "$(SRCS)" $(XDC)
endif

# Only the board wrapper: ../src keeps its own style.
format:
	verible-verilog-format $(VERIBLE_FORMAT_FLAGS) --inplace top.sv

$(BUILD)/post_synth.dcp: $(SRCS) $(XDC) config.mk | check-srcs
	mkdir -p $(BUILD)
	$(VIVADO) scripts/synth.tcl -tclargs $(TOP) $(PART) "$(SRCS)" $(XDC) $(BUILD) $(FAST) $(THREADS)

synth: $(BUILD)/post_synth.dcp

$(BUILD)/post_route.dcp: $(BUILD)/post_synth.dcp
	$(VIVADO) scripts/impl.tcl -tclargs $(BUILD) $(FAST) $(INCREMENTAL) $(THREADS)

impl: $(BUILD)/post_route.dcp

$(BUILD)/$(TOP).bit: $(BUILD)/post_route.dcp
	$(VIVADO) scripts/bitstream.tcl -tclargs $(BUILD) $(TOP)

bitstream: $(BUILD)/$(TOP).bit

ensure-hw-server:
	@nc -z localhost $(HW_SERVER_PORT) 2>/dev/null && exit 0; \
	echo "Starting hw_server..."; \
	nohup hw_server >/tmp/hw_server.log 2>&1 & \
	for i in $$(seq 1 20); do \
		nc -z localhost $(HW_SERVER_PORT) 2>/dev/null && exit 0; \
		sleep 0.5; \
	done; \
	echo "error: hw_server did not come up on port $(HW_SERVER_PORT), see /tmp/hw_server.log" >&2; \
	exit 1

program: $(BUILD)/$(TOP).bit ensure-hw-server
	$(VIVADO) scripts/program.tcl -tclargs $(BUILD)/$(TOP).bit $(MODE) $(CFGMEM) $(CFGMEM_SIZE)

all: bitstream

clean:
	rm -rf $(BUILD)
