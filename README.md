# ringrng

A hardware random-number source for the **Shrike Lite** board (Renesas SLG47910V FPGA + RP2040),
and a PC tool that turns it into passwords on demand.

The FPGA harvests jitter from four free-running ring oscillators, whitens it in hardware, checks
its own health, and buffers random bytes in a FIFO. The RP2040 relays them over SPI, and the host
tool hashes them together with your input into passwords. Everything here is written from scratch
(RTL, SPI core, firmware, host, tests). Only the board's pinout is fixed by the hardware.

![System overview](docs/fig_system.png)

## Layout

| Path | What |
|---|---|
| `rtl/ring_osc.v` | NAND-gated ring oscillator, N stages (3, 5, 7, 11 are used). `-DSIM` swaps it for an xorshift model, since a zero-delay loop can't be simulated |
| `rtl/entropy_core.v` | Sampler, XOR extractor, von Neumann debiaser, byte assembler, health tests |
| `rtl/fifo32.v` | 32 x 8 first-word-fall-through FIFO with flush |
| `rtl/spi_target.v` | SPI mode-0 target, oversampled by the 50 MHz clock |
| `rtl/ringrng.v` | Top level: power-on reset, command decode, pin wiring |
| `sim/tb.v` | iverilog testbench (ping, id, FIFO fill, status, burst read, level, clear) |
| `firmware/main.py` | RP2040 MicroPython: flashes the bitstream, powers the fabric, text-line bridge |
| `host/ringrng.py` | PC CLI: `ping id status clear raw bytes health gen shell` |
| `tests/stat_tests.py` | NIST SP 800-22-style subset for captured data |
| `io_map.pcf` | Pin map (SCK=PIN_16_IN, SS=PIN_17_IN, MOSI=PIN_18_IN, MISO=PIN_19 + PIN_19_OE) |
| `docs/` | TikZ sources (`fig_*.tex`) for the figures in this README, built to PDF, SVG and PNG with `docs/build.sh` (needs `pdflatex`, `pdftocairo`) |
| `build.sh`, `deploy.sh`, `tools/` | Build flow (Go Configure SW Hub) and board deployment |

## How the entropy is made

![Entropy pipeline](docs/fig_entropy.png)

- **Sampling:** the rings are asynchronous to the 50 MHz clock. Each is synchronised through two
  flops, and `x` is the XOR of all four every clock. A ring counts as `alive` once it has toggled.
- **Extractor:** 16 consecutive `x` samples are XORed into one bit. This removes the short-range
  correlation of the raw samples (lag-1 about 0.09 raw, about 0.001 after).
- **Von Neumann:** the folded bits were still slightly biased (ones 50.24% and drifting upward in
  a 1 MB capture). Pairing them and keeping only unequal pairs removes constant or slowly
  drifting bias. About a quarter of the bits survive, so the FPGA generates about 100 KB/s (50 MHz / 16 / 4 / 8). Through the RP2040 and USB serial the measured throughput is about 9 KB/s (2 MB in 3 min 38 s), which is far more than passwords need.
- **Health tests (NIST SP 800-90B):** run on the first raw sample of each 16-clock window, before
  extraction, assuming only H >= 0.5 bit/sample at alpha = 2^-20.
  - Repetition count: fail at 41 identical samples in a row.
  - Adaptive proportion: window of 1024, fail at 793 samples equal to the window's first sample (counting that sample).
  - A failure stops FIFO writes until `CLEAR`. The host then refuses to generate passwords.

## SPI protocol

Mode 0, MSB first, 8-bit frames. **The byte sent in frame k selects the reply in frame k+1**, so
reads pipeline as `A1 A1 ... A1 00` (n bytes in frames 2..n+1). The first frame of a transaction
always reads `00`.

![SPI pipelined read](docs/fig_spi.png)

| Cmd | Reply in the next frame |
|---|---|
| `00` | `00` (NOP) |
| `A0` | `C3` (ping) |
| `A1` | next FIFO byte, popped (`00` if empty) |
| `A2` | last 8 raw samples (analysis only) |
| `A3` | status `{apt_fail, rct_fail, empty, full, alive[3:0]}` |
| `A4` | FIFO level 0..32 |
| `A5` | `00`; clears health failures and flushes the FIFO |
| `A6` | `21` (ID) |

## Firmware commands (USB serial text lines)

`PING` `ID` `STATUS` `CLEAR` `GET n` (1..4096, waits for the FIFO, errors if it stays empty)
`RAW n` (1..2048) and `WATCH n` (debug: reads raw samples and reports when a health test trips).
Replies are `OK ...` or `ERR ...`. The board prints `READY ringrng` after boot.

## Use

Requirements: Go Configure SW Hub in `/opt/go-configure-sw-hub`, `iverilog`, `mpremote`,
`pyserial`. The tests also need `numpy` and `scipy`.

```
./build.sh                  # simulate, synthesise, place & route (about 2 min) -> build/bitstream/
./deploy.sh [port]          # copy bitstream + firmware to the RP2040 and reboot (default /dev/ttyACM0)

python3 host/ringrng.py ping | id | status | clear | health
python3 host/ringrng.py gen -n 3 --phrase "anything"            # standard: 20 chars = 131 bits
python3 host/ringrng.py gen -p high                              # high: 40 chars = 262 bits (SHA-512)
python3 host/ringrng.py gen -b 400 -c hex                        # any target 1..512 bits, length rounded up
python3 host/ringrng.py gen -l 16                                 # or an explicit length
python3 host/ringrng.py gen -c alnum|hex|digits|all|<own chars> [--mix-os] [--force]
python3 host/ringrng.py shell [-p high]                           # type a phrase, get a password
python3 host/ringrng.py bytes 2000000 -o out.bin                  # FIFO output
python3 host/ringrng.py raw 100000 -o raw.bin                     # raw samples
python3 tests/stat_tests.py "ringrng" out.bin
```

Serial permission errors: `sudo setfacl -m u:$USER:rw /dev/ttyACM0` (lost on each replug), or join
the `uucp` group and log in again. If the board stops answering, unplug and replug USB.

### How passwords are made

![Password derivation](docs/fig_password.png)

FPGA bytes are never used directly. `gen` first checks that all four rings are alive, no health
test has failed, and the min-entropy estimate of 4096 raw bits (the lower of a most-common-value and a
Markov estimate, at 99% confidence) is enough. `--force` skips that check. It then hashes with
SHA-256 (strength up to 256 bits) or SHA-512 (257 to 512 bits): a version tag (`ringrng-v1` or `-v2`), your phrase, nanosecond timestamps, max(64, bits/2) FIFO bytes, 64 raw
samples, and 32 bytes of `os.urandom` if `--mix-os` is given. The digest is expanded in counter
mode, and characters are picked by rejection sampling, so there is no modulo bias.


**Security profiles.** `standard` is 131 bits (20 characters of the 94-character set). `high` is
double that, 262 bits (40 characters). A SHA-256 seed can carry at most 256 bits, so strength
above that switches the seed hash to SHA-512; otherwise the extra characters would be
deterministic padding. The ceiling is 512 bits, and `-b`/`-l` can pick any strength in between
(`-l` wins over `-b`, which wins over `-p`). Strength is `length x log2(charset size)`. The
password can only be as unpredictable as the entropy that really goes in, so the health gate
now requires credited raw entropy of at least the seed width (256 or 512 bits) before generating.

## Resource utilization

About a fifth of the fabric. The Shrike board's FPGA has 1120 five-input LUTs and 1120
flip-flops ([Shrike README](https://github.com/vicharak-in/shrike)).

| Resource | Used | Available | Utilization |
|---|---|---|---|
| LUTs | about 227 | 1120 | about 20% |
| Flip-flops | 123 | 1120 | 11% |
| Logic blocks (RBBs) | 58 | 140 | 41.4% |
| RAM / shift-register blocks | 4 | 40 | 10% |
| I/O blocks | 5 | 184 | 2.7% |
| DSP | 0 | | |
| Clock | 1 (50 MHz) | | |

How to read this: the place-and-route tool counts 6-input LUT slots, and each slot can split
into two 5-input LUTs (560 slots = 1120 LUTs). It reports 175 slots used (31.2%). The "about 227" LUTs
and the 11% flip-flop figure are my conversion of its numbers into datasheet units, not tool output.
The block rows are straight from `build/PNR_RESOURCE.log`.

Other numbers: 306 Yosys cells before packing. The 32 x 8 FIFO is 8 RAM32X1D cells, so no block RAM.
Timing is met at 50 MHz: the achievable clock is **85.6 MHz** (11.68 ns period). The tool also shows
negative slack against its automatic 500 MHz target, which is its default and not a constraint of this
design. The bitstream is about 46 KB. Rebuilding gives a bit-identical bitstream.

## Results on the board

- Build: fits with room to spare (see Resource utilization). Simulation passes (iverilog testbench).
- Raw min-entropy estimate (`health`): 0.88 to 0.96 bit per raw bit across runs.
- FIFO output, 2 MB (16 sequences of 1 Mbit), re-measured on the final bitstream: monobit,
  runs, cusum, DFT, serial, approximate entropy, matrix rank and autocorrelation pass 16/16 and
  block frequency 15/16. Ones fraction 0.50027, lag-1 -0.0002, byte chi-square p=0.059, byte-pair
  chi-square p=0.13, zlib ratio 1.000. Hardware health tests stayed clean.
- Before von Neumann debiasing (earlier design iteration, not re-measurable now), the output
  failed 7 of 12 checks because of bias.
- `gen` output: 200 standard passwords all unique, 4000 characters, uniform over the 94-character
  set (chi-square p=0.99).

## Limitations

- Only a subset of NIST SP 800-22 on a few MB. Full STS, dieharder, an SP 800-90B entropy
  assessment, temperature and voltage variation, and long-term drift are untested.
- Once, in an early 100,000-sample raw read, the repetition-count test tripped. Afterwards the FPGA
  stopped responding (even to the old bitstream) until a USB replug. It hasn't recurred in several
  hundred thousand raw reads and several MB of FIFO reads. The cause is unknown.
- H >= 0.5 per sample is an assumption backed by measurement, not a proof. Synthesis may shorten
  the rings. `status` shows one alive bit per ring and all should be 1.
- Not a certified RNG. For sensitive passwords add `--mix-os`.

## License

GPL-2.0-only, see `LICENSE`. The helper scripts in `tools/` come from
[shrike-gen](https://github.com/trholding/shrike-gen) and stay under its MIT license (`tools/LICENSE-MIT`).
