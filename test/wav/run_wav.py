#!/usr/bin/env python3
# SPDX-FileCopyrightText: © 2026 Pedro Rito
# SPDX-License-Identifier: Apache-2.0
"""Drive the Tiny Graphic EQ RTL with a WAV file over its real I2S pins."""

from __future__ import annotations

import argparse
import os
import shutil
import subprocess
import sys
import time
import wave
from pathlib import Path

import numpy as np

HERE = Path(__file__).resolve().parent
SRC_DIR = HERE.parent.parent / "src"
RTL_FS = 25_000_000 / 512  # 48_828.125 Hz
WAV_FS = 48828  # integer rate stored in the WAV header (0.00026% slow)
def parse_bands(s: str) -> int:
    t = s.strip().lower()
    if t.startswith("0x"):
        val = int(t, 16)
    elif len(t) == 4 and all(c in "01" for c in t):
        val = int(t, 2)
    else:
        val = int(t, 10)
    if not 0 <= val <= 15:
        raise argparse.ArgumentTypeError(f"bands must be 0..15, got {s!r}")
    return val


def bands_str(val: int) -> str:
    return f"{val:04b}"


def read_wav(path: Path) -> tuple[np.ndarray, float]:
    with wave.open(str(path), "rb") as w:
        ch = w.getnchannels()
        width = w.getsampwidth()
        sr = float(w.getframerate())
        n = w.getnframes()
        raw = w.readframes(n)
    if width == 1:
        x = (np.frombuffer(raw, dtype=np.uint8).astype(np.float64) - 128.0) * 256.0
    elif width == 2:
        x = np.frombuffer(raw, dtype="<i2").astype(np.float64)
    elif width == 3:
        b = np.frombuffer(raw, dtype=np.uint8).reshape(-1, 3)
        # little-endian 24-bit, sign extend
        u = b[:, 0].astype(np.int32) | (b[:, 1].astype(np.int32) << 8) | (b[:, 2].astype(np.int32) << 16)
        u = np.where(u & 0x800000, u - 0x1000000, u)
        x = u.astype(np.float64) / 256.0
    elif width == 4:
        # Prefer IEEE float if values look like floats; otherwise int32.
        as_f = np.frombuffer(raw, dtype="<f4")
        if np.isfinite(as_f).all() and np.max(np.abs(as_f), initial=0) <= 8:
            x = as_f.astype(np.float64) * 32768.0
        else:
            x = np.frombuffer(raw, dtype="<i4").astype(np.float64) / 65536.0
    else:
        raise SystemExit(f"unsupported sample width {width} in {path}")
    if ch > 1:
        x = x.reshape(-1, ch).mean(axis=1)
    return x, sr


def write_wav(path: Path, x: np.ndarray, fs: int = WAV_FS) -> None:
    y = np.clip(np.rint(x), -32768, 32767).astype(np.int16)
    path.parent.mkdir(parents=True, exist_ok=True)
    with wave.open(str(path), "wb") as w:
        w.setnchannels(1)
        w.setsampwidth(2)
        w.setframerate(int(fs))
        w.writeframes(y.tobytes())


def resample_to_rtl(x: np.ndarray, fs_in: float) -> np.ndarray:
    if abs(fs_in - RTL_FS) < 1e-6:
        return x
    n_out = int(round(len(x) * RTL_FS / fs_in))
    if n_out < 1:
        raise SystemExit("input is empty after resampling")
    t_in = np.arange(len(x), dtype=np.float64) / fs_in
    t_out = np.arange(n_out, dtype=np.float64) / RTL_FS
    return np.interp(t_out, t_in, x)


def write_hex(path: Path, samples: np.ndarray) -> None:
    # 16-bit two's complement, 4 hex digits, no 0x prefix
    with path.open("w", encoding="ascii") as f:
        for s in np.asarray(samples).astype(np.int16, copy=False):
            f.write(f"{int(s) & 0xFFFF:04x}\n")


def read_hex(path: Path) -> np.ndarray:
    vals = []
    with path.open("r", encoding="ascii") as f:
        for line in f:
            t = line.strip()
            if not t:
                continue
            u = int(t, 16) & 0xFFFF
            if u >= 0x8000:
                u -= 0x10000
            vals.append(u)
    return np.array(vals, dtype=np.int16)


def generate(kind: str, duration: float) -> np.ndarray:
    n = int(round(RTL_FS * duration))
    t = np.arange(n, dtype=np.float64) / RTL_FS
    amp = 0.45 * 32767.0
    if kind == "mix":
        # 80 Hz (band 0, low) + 8 kHz (band 3, high)
        return amp * (np.sin(2 * np.pi * 80.0 * t) + np.sin(2 * np.pi * 8000.0 * t)) / 2.0
    if kind == "sweep":
        # logarithmic sweep 40 Hz -> 16 kHz
        f0, f1 = 40.0, 16000.0
        if duration <= 0:
            raise SystemExit("duration must be positive")
        k = np.log(f1 / f0)
        phase = 2 * np.pi * f0 * duration / k * (np.exp(t / duration * k) - 1.0)
        return amp * np.sin(phase)
    if kind == "bass":
        return amp * np.sin(2 * np.pi * 80.0 * t)
    if kind == "treble":
        return amp * np.sin(2 * np.pi * 8000.0 * t)
    raise SystemExit(f"unknown --gen {kind!r} (use mix, sweep, bass, treble)")


def tone_level_db(x: np.ndarray, fs: float, freq: float) -> float:
    """dBFS of a single FFT bin (0 dBFS = full-scale sine)."""
    if len(x) == 0:
        return -np.inf
    w = np.hanning(len(x))
    spec = np.fft.rfft(x.astype(np.float64) * w)
    freqs = np.fft.rfftfreq(len(x), 1.0 / fs)
    k = int(np.argmin(np.abs(freqs - freq)))
    # window coherent gain for a Hanning window is 0.5
    mag = np.abs(spec[k]) / (0.5 * len(x))
    full = 32767.0
    if mag <= 0:
        return -np.inf
    return 20.0 * np.log10(mag / full)


def rms_dbfs(x: np.ndarray) -> float:
    if len(x) == 0:
        return -np.inf
    rms = np.sqrt(np.mean(np.square(x.astype(np.float64))))
    if rms <= 0:
        return -np.inf
    return 20.0 * np.log10(rms / 32767.0)


def compile_tb(sim_dir: Path) -> Path:
    sim_dir.mkdir(parents=True, exist_ok=True)
    exe = sim_dir / "tb_wav"
    srcs = [
        SRC_DIR / "project.v",
        SRC_DIR / "i2s_phy.v",
        SRC_DIR / "eq_core.v",
        HERE / "tb_wav.v",
    ]
    for p in srcs:
        if not p.is_file():
            raise SystemExit(f"missing source {p}")
    cmd = [
        "iverilog",
        "-g2012",
        f"-I{SRC_DIR}",
        "-o",
        str(exe),
        *[str(p) for p in srcs],
    ]
    subprocess.run(cmd, check=True)
    return exe


def run_sim(exe: Path, in_hex: Path, out_hex: Path, vol_path: Path | None, ui: int, waves: bool) -> float:
    plus = [
        f"+IN={in_hex}",
        f"+OUT={out_hex}",
        f"+UI={ui}",
    ]
    if vol_path is not None:
        plus.append(f"+VOL={vol_path}")
    if waves:
        plus.append("+WAVES")
    t0 = time.perf_counter()
    r = subprocess.run(
        ["vvp", str(exe), *plus],
        check=True,
        cwd=str(exe.parent),
        capture_output=True,
        text=True,
    )
    dt = time.perf_counter() - t0
    if r.stdout:
        sys.stdout.write(r.stdout)
        if not r.stdout.endswith("\n"):
            sys.stdout.write("\n")
    if r.stderr:
        sys.stderr.write(r.stderr)
    return dt


def main() -> int:
    env_bands = os.environ.get("BANDS")
    p = argparse.ArgumentParser(
        description="Run a WAV file through the Tiny Graphic EQ RTL over I2S (Icarus)."
    )
    p.add_argument("--input", "-i", type=Path, help="input WAV (any common rate/channels)")
    p.add_argument("--output", "-o", type=Path, required=True, help="output WAV (mono, 48828 Hz)")
    p.add_argument(
        "--bands",
        default=env_bands or "1111",
        type=str,
        help="band enables ui_in[3:0], MSB first (default 1111 or $BANDS). "
        "0001=low, 0010=low-mid, 0100=high-mid, 1000=high",
    )
    p.add_argument("--vol", type=Path, default=None, help="optional 7-seg volume log (TSV)")
    p.add_argument("--duration", type=float, default=None, help="limit input length, in seconds")
    p.add_argument(
        "--gen",
        choices=("mix", "sweep", "bass", "treble"),
        help="generate a test tone at the RTL sample rate instead of reading --input",
    )
    p.add_argument(
        "--write-input",
        type=Path,
        default=None,
        help="also write the (resampled or generated) input as a WAV",
    )
    p.add_argument("--waves", action="store_true", help="dump waves.fst (slow)")
    p.add_argument(
        "--measure-hz",
        default="80,8000",
        help="comma-separated frequencies for a dBFS FFT report (empty to skip)",
    )
    p.add_argument("--sim-dir", type=Path, default=HERE / "sim_build")
    args = p.parse_args()

    ui = parse_bands(args.bands)

    if args.gen:
        duration = args.duration if args.duration is not None else 2.0
        x = generate(args.gen, duration)
        fs_in = RTL_FS
    else:
        if args.input is None:
            p.error("either --input or --gen is required")
        x, fs_in = read_wav(args.input)
        x = resample_to_rtl(x, fs_in)
        if args.duration is not None:
            x = x[: int(round(RTL_FS * args.duration))]
        fs_in = RTL_FS

    if len(x) == 0:
        raise SystemExit("no samples to simulate")

    samples = np.clip(np.rint(x), -32768, 32767).astype(np.int16)
    audio_s = len(samples) / RTL_FS

    if args.write_input is not None:
        write_wav(args.write_input, samples)

    if shutil.which("iverilog") is None or shutil.which("vvp") is None:
        raise SystemExit(
            "iverilog/vvp not found on PATH. On macOS: brew install icarus-verilog"
        )

    sim_dir = args.sim_dir
    sim_dir.mkdir(parents=True, exist_ok=True)
    in_hex = sim_dir / "in.hex"
    out_hex = sim_dir / "out.hex"
    vol_path = args.vol
    write_hex(in_hex, samples)

    print(
        f"Simulating {len(samples)} samples ({audio_s:.3f} s at {RTL_FS:.6f} Hz), "
        f"bands={bands_str(ui)} (ui_in[3:0]={ui})",
        flush=True,
    )
    exe = compile_tb(sim_dir)
    t_sim = run_sim(exe, in_hex, out_hex, vol_path, ui, args.waves)
    y = read_hex(out_hex)
    if len(y) != len(samples):
        print(
            f"warning: expected {len(samples)} output samples, got {len(y)}",
            file=sys.stderr,
        )
    write_wav(args.output, y.astype(np.float64))

    per = t_sim / audio_s if audio_s else float("inf")
    print(
        f"Wrote {args.output} ({len(y)} samples, WAV header {WAV_FS} Hz). "
        f"Icarus runtime {t_sim:.2f} s ({per:.2f} s of CPU per second of audio).",
        flush=True,
    )
    print(f"  RMS in={rms_dbfs(samples):+.2f} dBFS  out={rms_dbfs(y):+.2f} dBFS")
    if args.measure_hz.strip():
        for part in args.measure_hz.split(","):
            f = float(part.strip())
            print(
                f"  {f:g} Hz: in={tone_level_db(samples, RTL_FS, f):+.2f} dBFS  "
                f"out={tone_level_db(y, RTL_FS, f):+.2f} dBFS"
            )
    return 0


if __name__ == "__main__":
    try:
        raise SystemExit(main())
    except subprocess.CalledProcessError as e:
        raise SystemExit(f"command failed: {e}")
