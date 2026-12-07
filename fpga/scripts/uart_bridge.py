#!/usr/bin/env python3
"""TCP <-> serial bridge for the Basys3 host port (fpga/host.sv).

Run it where the board's USB is attached (e.g. the OrbStack `vivado` machine);
test/board.py connects to it. One client at a time. Standard library only.

    uart_bridge.py [--port 4000] [--dev /dev/serial/by-id/...-if01-port0] [--baud 1000000]
"""

import argparse
import glob
import os
import select
import socket
import termios

BAUDS = {115200: termios.B115200, 1_000_000: termios.B1000000}


def open_serial(dev, baud):
    fd = os.open(dev, os.O_RDWR | os.O_NOCTTY | os.O_NONBLOCK)
    attr = termios.tcgetattr(fd)
    iflag, oflag, cflag, lflag, _, _, cc = attr
    iflag = 0
    oflag = 0
    lflag = 0
    cflag = termios.CS8 | termios.CREAD | termios.CLOCAL
    cc[termios.VMIN] = 0
    cc[termios.VTIME] = 0
    b = BAUDS[baud]
    termios.tcsetattr(fd, termios.TCSANOW, [iflag, oflag, cflag, lflag, b, b, cc])
    termios.tcflush(fd, termios.TCIOFLUSH)
    return fd


def default_dev():
    # Digilent FT2232: interface 0 is JTAG, interface 1 the UART
    devs = sorted(glob.glob("/dev/serial/by-id/usb-Digilent*-if01-port0"))
    if devs:
        return devs[0]
    # No udev symlinks (e.g. OrbStack USB passthrough): find it via sysfs instead.
    for tty in sorted(glob.glob("/sys/class/tty/ttyUSB*")):
        intf = os.path.realpath(os.path.join(tty, "device", ".."))
        try:
            with open(os.path.join(intf, "bInterfaceNumber")) as f:
                ifnum = f.read().strip()
            with open(os.path.join(intf, "..", "manufacturer")) as f:
                mfr = f.read().strip()
        except OSError:
            continue
        if ifnum == "01" and mfr.startswith("Digilent"):
            return "/dev/" + os.path.basename(tty)
    raise SystemExit("no Digilent UART found (is the board attached?)")


def write_all(fd, data, is_sock):
    while data:
        if is_sock:
            n = fd.send(data)
        else:
            select.select([], [fd], [])
            try:
                n = os.write(fd, data)
            except BlockingIOError:
                continue
        data = data[n:]


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--port", type=int, default=4000)
    ap.add_argument("--bind", default="0.0.0.0")
    ap.add_argument("--dev", default=None)
    ap.add_argument("--baud", type=int, default=1_000_000, choices=sorted(BAUDS))
    args = ap.parse_args()
    dev = args.dev or default_dev()

    srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
    srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind((args.bind, args.port))
    srv.listen(1)
    print(f"bridge: {dev} @ {args.baud} <-> tcp {args.bind}:{args.port}", flush=True)

    while True:
        conn, peer = srv.accept()
        conn.setsockopt(socket.IPPROTO_TCP, socket.TCP_NODELAY, 1)
        fd = open_serial(dev, args.baud)
        print(f"bridge: client {peer[0]}:{peer[1]}", flush=True)
        try:
            while True:
                r, _, _ = select.select([conn, fd], [], [])
                if conn in r:
                    data = conn.recv(65536)
                    if not data:
                        break
                    write_all(fd, data, False)
                if fd in r:
                    try:
                        data = os.read(fd, 65536)
                    except BlockingIOError:
                        data = b""
                    if data:
                        write_all(conn, data, True)
        except (ConnectionResetError, BrokenPipeError):
            pass
        finally:
            conn.close()
            os.close(fd)
            print("bridge: client gone", flush=True)


if __name__ == "__main__":
    main()
