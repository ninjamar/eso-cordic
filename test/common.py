"""Testbench setup shared by the test modules."""

import os

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import ClockCycles

GL = os.environ.get("GATES") == "yes"
CLK_NS = 100  # 10 MHz, as in info.yaml


async def setup(dut):
    """Start the clock and hold every DUT in reset with quiet inputs."""
    cocotb.start_soon(Clock(dut.clk, CLK_NS, unit="ns").start())
    dut.ena.value = 1
    dut.ui_in.value = 0
    dut.uio_in.value = 0
    dut.rst_n.value = 0
    if not GL:
        dut.cpu_rst.value = 1
        dut.cpu_done.value = 0
        dut.cpu_rdata.value = 0
        dut.io_rst.value = 1
        dut.io_req.value = 0
        dut.io_we.value = 0
        dut.io_addr.value = 0
        dut.io_wdata.value = 0
        dut.io_addr24.value = 0
        dut.io_hs_en.value = 0
        dut.io_hs_ack.value = 0
        dut.io_miso.value = 0
    await ClockCycles(dut.clk, 2)
