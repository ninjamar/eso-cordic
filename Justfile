# FPGA (Basys3) flow: just fpga <recipe> ...
mod fpga

# SystemVerilog sources; the GDS flow reads them natively (USE_SLANG)
src := "src/top.sv src/cpu.sv src/io.sv"

default:
    @just --list

# Lint like LibreLane's Verilator step (latches are errors)
lint:
    verilator --lint-only -Wall -Wno-fatal -Werror-LATCH -Werror-MULTIDRIVEN --top-module tt_um_spincore {{src}}

# Run the cocotb tests (Verilator)
test:
    cd test && uv run make

# Run the top-level tests on the Basys3 (needs `just fpga all flash` and `just fpga bridge`)
test-board *args:
    uv run pytest test/test_board.py {{args}}

# Remove build/sim output (keeps tt/, dependencies/, runs/ and .venv/)
clean:
    rm -rf obj_dir target .build .pytest_cache .ruff_cache test/sim_build test/results.xml test/requirements.txt test/gate_level_netlist.v
    rm -f src/user_config.json src/config_merged.json
    find . \( -path ./.git -o -path ./.venv -o -path ./tt -o -path ./dependencies -o -path ./runs \) -prune \
        -o \( -name __pycache__ -o -name '*.vcd' -o -name '*.fst' -o -name '*.fst.hier' -o -name '*.f' \) -print -exec rm -rf {} +
    just fpga clean

# clean, plus the tool checkouts, hardening runs and submission (tt/, dependencies/, runs/, tt_submission/)
clean-all: clean
    rm -rf tt dependencies runs tt_submission

# Generate test/requirements.txt from uv.lock (the GL test action pip-installs it)
setup:
    uv export --frozen --no-dev --no-emit-project --no-hashes --no-header -o test/requirements.txt
