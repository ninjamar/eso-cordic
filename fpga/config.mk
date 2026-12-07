TOP         := fpga_top
XDC         := eso_cordic.xdc

# Basys3
PART        := xc7a35tcpg236-1
CFGMEM      := mx25l3273f-spi-x1_x2_x4
CFGMEM_SIZE := 4

# The Tiny Tapeout design (../src) plus the board wrapper. io.sv first: it
# defines io_if, which the others use.
SRCS        := ../src/io.sv ../src/cpu.sv ../src/top.sv uart.sv spi_ram.sv host.sv top.sv
