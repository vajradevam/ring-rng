# RP2040 bridge: USB serial text lines <-> SPI <-> FPGA.
#
#   PING          OK c3
#   ID            OK 21
#   STATUS        OK <hex byte>   bit7 apt_fail, 6 rct_fail, 5 empty, 4 full, 3..0 ring alive
#   GET <n>       OK <n bytes hex>   1..4096, waits for the FPGA FIFO (err on timeout)
#   RAW <n>       OK <n bytes hex>   un-extracted samples, 1..2048
#   CLEAR         OK            clear health failures, flush FIFO
import sys
import time
import shrike
from machine import Pin, SPI

BITSTREAM = "ringrng.bin"
shrike.flash(BITSTREAM)
Pin(12, Pin.OUT, value=1)       # power the fabric
Pin(13, Pin.OUT, value=1)
time.sleep_ms(50)

cs = Pin(1, Pin.OUT, value=1)
spi = SPI(0, baudrate=5000000, polarity=0, phase=0,
          sck=Pin(2), mosi=Pin(3), miso=Pin(0))


def txn(tx):
    rx = bytearray(len(tx))
    cs(0)
    spi.write_readinto(tx, rx)
    cs(1)
    return rx


def one(cmd):
    return txn(bytes((cmd, 0)))[1]


def get(n):
    out = bytearray()
    deadline = time.ticks_add(time.ticks_ms(), 2000 + n)
    while len(out) < n:
        k = min(one(0xA4), n - len(out))
        if k == 0:
            if time.ticks_diff(deadline, time.ticks_ms()) < 0:
                raise OSError("fifo empty (health test failed?)")
            time.sleep_us(500)
            continue
        out += txn(b"\xA1" * k + b"\x00")[1:]
    return bytes(out)


def raw(n):
    out = bytearray(n)
    for i in range(n):
        out[i] = one(0xA2)
        time.sleep_us(60)           # 8 new samples take 128 clocks
    return bytes(out)


def hexs(b):
    return "".join("%02x" % x for x in b)


print("READY ringrng")
while True:
    try:
        parts = sys.stdin.readline().split()
        if not parts:
            continue
        c = parts[0].upper()
        if c == "PING":
            print("OK %02x" % one(0xA0))
        elif c == "ID":
            print("OK %02x" % one(0xA6))
        elif c == "STATUS":
            print("OK %02x" % one(0xA3))
        elif c == "CLEAR":
            txn(b"\xA5\x00\x00")
            print("OK")
        elif c == "GET":
            n = int(parts[1])
            if not 1 <= n <= 4096:
                raise ValueError("n 1..4096")
            print("OK " + hexs(get(n)))
        elif c == "WATCH":
            # debug: read RAW n times; report the first iteration where RCT/APT tripped
            n = int(parts[1]); hist = []; hit = -1
            for i in range(n):
                hist.append(one(0xA2)); hist = hist[-16:]
                if i % 50 == 0 and one(0xA3) & 0xC0:
                    hit = i; break
                time.sleep_us(60)
            print("OK %d %s %02x" % (hit, hexs(hist), one(0xA3)))
        elif c == "RAW":
            n = int(parts[1])
            if not 1 <= n <= 2048:
                raise ValueError("n 1..2048")
            print("OK " + hexs(raw(n)))
        else:
            print("ERR unknown command")
    except Exception as e:
        print("ERR", e)
