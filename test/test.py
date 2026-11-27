# SPDX-FileCopyrightText: © 2026 Pedro Rito
# SPDX-License-Identifier: Apache-2.0

import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge, ClockCycles

# 25 MHz (40 ns). I2S frame is 512 clocks (~20.5 us).
CLK_NS = 40
EW = 10
MASK16 = 0xFFFF
# 10-bit datapath left-justified: low (16-EW) bits of the DAC word are 0
ALIGN_MASK = (MASK16 << (16 - EW)) & MASK16


def _bit(val, n):
    return (int(val) >> n) & 1


def mclk(dut):
    return _bit(dut.uio_out.value, 0)


def lrck(dut):
    return _bit(dut.uio_out.value, 1)


def sclk(dut):
    return _bit(dut.uio_out.value, 2)


def sdin(dut):
    return _bit(dut.uio_out.value, 3)


async def wait_rise(dut, getter):
    prev = getter(dut)
    while True:
        await RisingEdge(dut.clk)
        cur = getter(dut)
        if prev == 0 and cur == 1:
            return
        prev = cur


async def wait_fall(dut, getter):
    prev = getter(dut)
    while True:
        await RisingEdge(dut.clk)
        cur = getter(dut)
        if prev == 1 and cur == 0:
            return
        prev = cur


async def xfer_frame(dut, left, right):
    """Sync to LRCK falling (start of a frame), send L/R, capture DAC L/R."""
    await wait_fall(dut, lrck)
    cap_l = 0
    cap_r = 0
    for slot in range(64):
        bit = 0
        if 1 <= slot <= 16:
            bit = (left >> (16 - slot)) & 1
        elif 33 <= slot <= 48:
            bit = (right >> (16 - (slot - 32))) & 1
        dut.uio_in.value = bit << 7
        await wait_rise(dut, sclk)
        rec = sdin(dut)
        if 1 <= slot <= 16:
            cap_l = ((cap_l << 1) | rec) & MASK16
        elif 33 <= slot <= 48:
            cap_r = ((cap_r << 1) | rec) & MASK16
    return cap_l, cap_r


async def reset_dut(dut):
    dut.ena.value = 1
    dut.ui_in.value = 0
    dut.uio_in.value = 0
    dut.rst_n.value = 0
    await ClockCycles(dut.clk, 8)
    dut.rst_n.value = 1
    await ClockCycles(dut.clk, 2)


@cocotb.test()
async def test_reset_and_oe(dut):
    cocotb.start_soon(Clock(dut.clk, CLK_NS, unit="ns").start())
    await reset_dut(dut)

    assert int(dut.uio_oe.value) == 0x7F, f"uio_oe={int(dut.uio_oe.value):#x}, expected 0x7f"
    # During / just after reset the display is blank (volume 0) and DP is off.
    assert int(dut.uo_out.value) == 0, f"uo_out after reset={int(dut.uo_out.value):#x}"


@cocotb.test()
async def test_i2s_clocks(dut):
    cocotb.start_soon(Clock(dut.clk, CLK_NS, unit="ns").start())
    await reset_dut(dut)

    n = 1024
    prev_m, prev_s, prev_l = mclk(dut), sclk(dut), lrck(dut)
    rises = {"mclk": 0, "sclk": 0, "lrck": 0}
    for _ in range(n):
        await RisingEdge(dut.clk)
        m, s, l = mclk(dut), sclk(dut), lrck(dut)
        if prev_m == 0 and m == 1:
            rises["mclk"] += 1
        if prev_s == 0 and s == 1:
            rises["sclk"] += 1
        if prev_l == 0 and l == 1:
            rises["lrck"] += 1
        prev_m, prev_s, prev_l = m, s, l

    # Over 1024 clk cycles: mclk=/2 -> 512 rises, sclk=/8 -> 128, lrck=/512 -> 2.
    # Allow a ±1 tolerance for the starting phase.
    assert abs(rises["mclk"] - 512) <= 1, f"mclk rises={rises['mclk']}"
    assert abs(rises["sclk"] - 128) <= 1, f"sclk rises={rises['sclk']}"
    assert abs(rises["lrck"] - 2) <= 1, f"lrck rises={rises['lrck']}"

    # DAC and ADC clocks are tied together.
    v = int(dut.uio_out.value)
    assert _bit(v, 0) == _bit(v, 4), "DAC/ADC MCLK should be tied"
    assert _bit(v, 1) == _bit(v, 5), "DAC/ADC LRCK should be tied"
    assert _bit(v, 2) == _bit(v, 6), "DAC/ADC SCLK should be tied"


@cocotb.test()
async def test_passthrough_and_mute(dut):
    cocotb.start_soon(Clock(dut.clk, CLK_NS, unit="ns").start())
    await reset_dut(dut)

    # All four bands on: complementary sum is a passthrough of the 10 MSBs.
    dut.ui_in.value = 0x0F
    sample = 0x1240  # already aligned to 10 bits, below ±16384
    await xfer_frame(dut, sample, sample)
    left, right = await xfer_frame(dut, 0, 0)
    dut._log.info(f"passthrough captured L={left:#06x} R={right:#06x}")
    assert left == (sample & ALIGN_MASK), f"passthrough L={left:#06x}, expected {sample & ALIGN_MASK:#06x}"
    assert right == (sample & ALIGN_MASK), f"passthrough R={right:#06x}, expected {sample & ALIGN_MASK:#06x}"

    # A loud sample must not wrap in the 16-bit (L+R)/2 mix (same word on L and R).
    loud = 0x7FC0  # +32704, 10-bit aligned; 2*loud overflows a 16-bit adder
    await xfer_frame(dut, loud, loud)
    left, right = await xfer_frame(dut, 0, 0)
    dut._log.info(f"loud passthrough captured L={left:#06x} R={right:#06x}")
    assert left == (loud & ALIGN_MASK), f"loud L={left:#06x}, expected {loud & ALIGN_MASK:#06x}"
    assert right == (loud & ALIGN_MASK), f"loud R={right:#06x}, expected {loud & ALIGN_MASK:#06x}"

    # All bands off: output becomes silent on the next processed frame.
    dut.ui_in.value = 0x00
    await xfer_frame(dut, sample, sample)
    left, right = await xfer_frame(dut, 0, 0)
    dut._log.info(f"mute captured L={left:#06x} R={right:#06x}")
    assert left == 0 and right == 0, f"mute L={left:#06x} R={right:#06x}"
