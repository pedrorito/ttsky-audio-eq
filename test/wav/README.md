# WAV simulation

Run a WAV file through the Tiny Graphic EQ RTL, using the same I2S pin
protocol as the hardware (Digilent Pmod I2S2 on `uio`). A Python script
resamples the file to the chip’s sample rate (48.828125 kHz, mono,
16-bit) and writes an output WAV plus, optionally, a log of the 7-segment
volume over time.

The I2S bit-banging lives in a Verilog testbench and is simulated with
Icarus Verilog. That is much faster than driving every clock from
cocotb: a cocotb+Icarus loop would take on the order of ten minutes per
second of audio, because Python would tick all 25 million clocks. This
bench typically takes **about 40–45 seconds of CPU time per second of
audio** (no waveform dump). A 2-second clip finishes in about 1½ minutes;
keep test files short. Waveform dump (`--waves`) is much slower and
writes a large `waves.fst`.

The default `test/Makefile` / GitHub Actions `test` job does **not** run
this bench.

## macOS setup

```sh
brew install icarus-verilog
# iverilog and vvp should now be on your PATH (check with: iverilog -V)

cd /path/to/ttsky-audio-eq
python3 -m venv .venv
source .venv/bin/activate
pip install numpy
```

On Linux, install Icarus from your package manager instead of brew, for
example `sudo apt-get install iverilog`.

## Run

From the repository root (with the virtualenv active):

```sh
# All four bands on (passthrough of the 10-bit datapath)
python3 test/wav/run_wav.py --input song.wav --output out.wav --bands 1111

# Bass only (low band, below ~122 Hz)
BANDS=0001 python3 test/wav/run_wav.py -i song.wav -o bass.wav

# Treble only (high band, above ~5.39 kHz), and log 7-seg volume
python3 test/wav/run_wav.py -i song.wav -o treble.wav --bands 1000 --vol volume.tsv

# Generate a 2 s bass+treble test mix, save the input, run all bands
python3 test/wav/run_wav.py --gen mix --duration 2 \
    --write-input mix_in.wav --output mix_all.wav --bands 1111
```

`--bands` (or the `BANDS` environment variable) is `ui_in[3:0]`, written
MSB first as four bits:

| Value  | Meaning |
|--------|---------|
| `0001` | Band 0, low (below ~122 Hz) |
| `0010` | Band 1, low-mid (~122 Hz to ~1.04 kHz) |
| `0100` | Band 2, high-mid (~1.04 kHz to ~5.39 kHz) |
| `1000` | Band 3, high (above ~5.39 kHz) |
| `1111` | All bands (passthrough) |
| `0000` | Mute |

You can also pass a decimal or hex integer (`15`, `0xf`).

`--duration` truncates the (resampled) input. `--gen` can be `mix`
(80 Hz + 8 kHz), `sweep` (40 Hz–16 kHz), `bass`, or `treble`.

The output WAV is mono 16-bit. Its header rate is 48828 Hz (the WAV
format stores an integer). The true RTL rate is 48.828125 kHz; the
difference is about 0.00026 % and is inaudible on playback.

`--measure-hz 80,8000` prints a dBFS FFT level at those frequencies for
the input and the output (0 dBFS = a full-scale sine). That is useful
when checking that a band is passing or rejecting a test tone.
