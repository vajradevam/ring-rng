#!/usr/bin/env python3
"""Host tool for the ringrng Shrike Lite entropy source.

  ringrng.py ping | id | status | clear
  ringrng.py raw N [-o FILE]         un-extracted samples (for analysis)
  ringrng.py bytes N [-o FILE]       N bytes straight from the FPGA FIFO
  ringrng.py health                  entropy estimate on raw samples
  ringrng.py gen [-p standard|high | -b BITS | -l LEN] [-c SET] [-n COUNT] [--phrase TEXT] [--mix-os]
  ringrng.py shell [-p high]         type a phrase, get a password

Passwords never use FPGA bytes directly: they are hashed (SHA-256, or SHA-512 above 256 bits) together
with a phrase, a nanosecond timestamp and, optionally, os.urandom, then
expanded in counter mode and mapped to characters by rejection sampling.
"""
import argparse, hashlib, math, os, struct, sys, time
import serial

SETS = {
    "all":    "".join(chr(c) for c in range(33, 127)),
    "alnum":  "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789",
    "hex":    "0123456789abcdef",
    "digits": "0123456789",
}
MIN_ENTROPY_BITS = 256


class Board:
    def __init__(self, port="/dev/ttyACM0"):
        try:
            self.s = serial.Serial(port, 115200, timeout=10)
        except (PermissionError, serial.SerialException) as e:
            sys.exit(f"cannot open {port}: {e}\n"
                     f"fix: sudo setfacl -m u:$USER:rw {port}   (or join the uucp group)")
        self.s.write(b"\n"); time.sleep(0.2); self.s.reset_input_buffer()

    def cmd(self, line):
        self.s.write(line.encode() + b"\n")
        r = self.s.readline().decode().strip()
        if not r.startswith("OK"):
            raise RuntimeError(r or "no reply (is the firmware running?)")
        return r[2:].strip()

    def bytes_(self, cmd, n, chunk):
        out = bytearray()
        while len(out) < n:
            out += bytes.fromhex(self.cmd(f"{cmd} {min(chunk, n - len(out))}"))
        return bytes(out)

    def get(self, n):  return self.bytes_("GET", n, 1024)
    def raw(self, n):  return self.bytes_("RAW", n, 512)
    def status(self):
        v = int(self.cmd("STATUS"), 16)
        return dict(alive=v & 15, full=bool(v & 16), empty=bool(v & 32),
                    rct_fail=bool(v & 64), apt_fail=bool(v & 128), byte=v)


def min_entropy_per_bit(data):
    """Conservative min-entropy/bit: min of the most-common-value estimate and a
    first-order Markov estimate (the raw stream has lag-1 correlation), each
    using a 99% upper confidence bound on the largest probability."""
    bits = [(b >> i) & 1 for b in data for i in range(7, -1, -1)]
    n = len(bits)
    z = 2.576
    p1 = sum(bits) / n
    pm = max(p1, 1 - p1)
    pm = min(1.0, pm + z * math.sqrt(pm * (1 - pm) / (n - 1)))
    h_mcv = -math.log2(pm)
    cnt = [[0, 0], [0, 0]]
    for a, b in zip(bits, bits[1:]):
        cnt[a][b] += 1
    # probability of the most likely path through 128 transitions (per bit)
    best = 0.0
    for a in (0, 1):
        t = cnt[a][0] + cnt[a][1]
        for b in (0, 1):
            p = cnt[a][b] / t if t else 0.5
            best = max(best, p)
    h_mk = -math.log2(min(1.0, best + z * math.sqrt(best * (1 - best) / (n // 2))))
    return min(h_mcv, h_mk)


def health(b, n=4096):
    st = b.status()
    if st["alive"] != 15 or st["rct_fail"] or st["apt_fail"]:
        return False, 0.0, st
    h = min_entropy_per_bit(b.raw(n))
    return h > 0, h, st


# Security profiles. "standard": 20 chars of the 94-char set = 131 bits, SHA-256 seed.
# "high": twice that, 262 bits, which needs a seed wider than 256 bits, so SHA-512 is used.
PROFILES = {"standard": 131, "high": 262}
HASH_BITS_MAX = 512


def hash_for(bits):
    """SHA-256 up to 256 bits of password strength, SHA-512 above (a 256-bit seed caps strength at 256)."""
    if bits > HASH_BITS_MAX:
        sys.exit(f"{bits:.0f} bits is more than the {HASH_BITS_MAX}-bit seed can carry")
    return (hashlib.sha256, b"ringrng-v1", 256) if bits <= 256 else (hashlib.sha512, b"ringrng-v2", 512)


def derive(b, nbits_needed, phrase, mix_os):
    alg, tag, _ = hash_for(nbits_needed)
    h = alg()
    h.update(tag)
    h.update(phrase.encode())
    h.update(struct.pack("<Q", time.time_ns()))
    h.update(b.get(max(64, math.ceil(nbits_needed / 2))))      # extracted FIFO bytes
    h.update(b.raw(64))
    h.update(struct.pack("<Q", time.time_ns()))
    if mix_os:
        h.update(os.urandom(32))
    return h.digest()


def stream(seed):
    c = 0
    while True:
        yield from hashlib.sha256(seed + struct.pack("<Q", c)).digest()
        c += 1


def make_password(seed, length, charset):
    n = len(charset)
    limit = 256 - (256 % n)                     # rejection sampling: no modulo bias
    out = []
    for byte in stream(seed):
        if byte < limit:
            out.append(charset[byte % n])
            if len(out) == length:
                return "".join(out)


def cmd_gen(b, a):
    charset = SETS.get(a.charset, a.charset)
    per_char = math.log2(len(charset))
    if a.length is None:                         # target a strength, round the length up
        a.length = math.ceil((a.bits or PROFILES[a.profile]) / per_char)
    need = a.length * per_char
    _, _, seed_bits = hash_for(need)
    ok, h, st = health(b)
    # each password hashes >= 64 FIFO bytes (16 raw samples per bit): demand raw entropy >= seed width
    credited = h * 8 * max(64, math.ceil(need / 2)) * 16
    if not a.force and (not ok or credited < seed_bits):
        sys.exit(f"entropy source unhealthy (status={st}, h={h:.3f}); use --force to override")
    print(f"# source: {h:.3f} bit/raw-bit, password {a.length} chars, strength ~{need:.0f} bits (seed {seed_bits})", file=sys.stderr)
    for _ in range(a.count):
        print(make_password(derive(b, need, a.phrase, a.mix_os), a.length, charset))


def main():
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawTextHelpFormatter)
    ap.add_argument("--port", default="/dev/ttyACM0")
    sp = ap.add_subparsers(dest="c", required=True)
    for n in ("ping", "id", "status", "clear", "health"):
        sp.add_parser(n)
    sh = sp.add_parser("shell")
    sh.add_argument("-p", "--profile", choices=sorted(PROFILES), default="standard")
    for n in ("raw", "bytes"):
        p = sp.add_parser(n); p.add_argument("n", type=int); p.add_argument("-o")
    g = sp.add_parser("gen")
    g.add_argument("-l", "--length", type=int, default=None, help="characters (overrides --bits/--profile)")
    g.add_argument("-b", "--bits", type=int, default=None, help="target strength in bits, 1..512 (overrides --profile)")
    g.add_argument("-p", "--profile", choices=sorted(PROFILES), default="standard",
                   help="standard = 131 bits (20 chars of 'all'), high = 262 bits (40 chars, SHA-512)")
    g.add_argument("-c", "--charset", default="all")
    g.add_argument("-n", "--count", type=int, default=1)
    g.add_argument("--phrase", default="")
    g.add_argument("--mix-os", action="store_true")
    g.add_argument("--force", action="store_true")
    a = ap.parse_args()
    b = Board(a.port)

    if a.c == "ping":   print("pong" if b.cmd("PING") == "c3" else "BAD")
    elif a.c == "id":   print(b.cmd("ID"))
    elif a.c == "status": print(b.status())
    elif a.c == "clear": b.cmd("CLEAR"); print("cleared")
    elif a.c in ("raw", "bytes"):
        d = b.raw(a.n) if a.c == "raw" else b.get(a.n)
        (open(a.o, "wb").write(d) if a.o else print(d.hex()))
    elif a.c == "health":
        ok, h, st = health(b); print(f"ok={ok} min-entropy={h:.3f} bit/raw-bit status={st}")
    elif a.c == "gen":  cmd_gen(b, a)
    elif a.c == "shell":
        a.length, a.bits, a.charset, a.count, a.mix_os, a.force = None, None, "all", 1, False, False
        while True:
            try: a.phrase = input("phrase> ")
            except EOFError: break
            cmd_gen(b, a)


if __name__ == "__main__":
    try:
        main()
    except KeyboardInterrupt:
        print(file=sys.stderr)
        sys.exit(130)
