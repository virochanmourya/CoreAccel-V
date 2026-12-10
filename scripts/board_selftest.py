#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""CoreAccel-V on-board self-test: build, simulate, load and check on a Basys 3.

  board_selftest.py build [names...]                 build the board images
  board_selftest.py sim   [names...]                 run them in xsim (default
                                                      snapshot), cycles from the trace
  board_selftest.py run   --port P [names...]        load each one through the
                                                      boot ROM and check its report
  board_selftest.py soak  --port P --minutes M       run the whole list in a loop
  board_selftest.py loader --port P                  loader checks (hello twice,
                                                      corrupted frame, IMEM limit)
  board_selftest.py listen --port P --secs S [--program BIT]

The tests are tests/*.S built unchanged against firmware/board_selftest/test.h
(and firmware/board_selftest/tests/*.S, the board-only ones). Each image ends
with one line "BT <name> PASS|FAIL cyc=<hex> n=<hex> ..." on UART0, then a
software reset back into the boot ROM. `run` needs the BOOT=rom bitstream on
the FPGA (`make bit-rom`; --rom-bit re-programs it over JTAG if the boot ROM
stops answering). Every serial read and every Vivado call has a timeout.
Results go to build/board/results.jsonl (one JSON object per test run) and
build/board/sim_results.json (merged across sim calls).

UART framing errors are counted by the tty layer (INPCK + PARMRK: a bad
byte arrives as 0xFF 0x00 <byte>); the protocol and the reports never send 0xFF.
"""
import argparse
import importlib.util
import json
import os
import re
import shlex
import shutil
import subprocess
import sys
import termios
import time

ROOT = os.path.abspath(os.path.join(os.path.dirname(__file__), ".."))
BUILD = os.path.join(ROOT, "build", "board")
BOARD_DIR = os.path.join(ROOT, "firmware", "board_selftest")

# Tool locations, the same defaults as the Makefile; set GCC / VIVADO_SETTINGS
# in the environment to override them. A GCC that does not exist falls back to
# riscv-none-elf-gcc on PATH. A missing settings file is skipped, and the
# vivado / xsim already on PATH are used.
GCC = os.environ.get("GCC", "/opt/xpack-riscv-none-elf-gcc-15.2.0-1/bin/riscv-none-elf-gcc")
if not os.path.isfile(GCC):
    GCC = shutil.which(GCC) or shutil.which("riscv-none-elf-gcc") or GCC
VIVADO_SETTINGS = os.environ.get("VIVADO_SETTINGS", "/tools/Xilinx/2026.1/Vivado/settings64.sh")
# settings64.sh returns non-zero even on success: follow VIVADO_ENV with ';', never '&&'.
VIVADO_ENV = 'if [ -f {0} ]; then source {0} >/dev/null 2>&1; fi'.format(shlex.quote(VIVADO_SETTINGS))

# Directed tests that need no testbench-only model or hook (SIM_* stimulus,
# HOLD/WAIT/HANG injection, external wiring); hold_drain runs without its
# HOLD_EX_STORES hook (it still checks results). Board-only tests last; the
# *_arm / *_check pairs must stay in this order.
SIM_TESTS = """alu_basic branch_all jal_jalr load_use subword misaligned store_load_ctrl
store_load_tcm tcm_alias_store wb_id_bypass fwd_ex_ex fwd_mem_ex fwd_priority fwd_x0
hold_drain mext_mul mext_div mext_b2b mext_random csr_rw csr_counters csr_illegal illegal
trap_sync trap_precise mac_single mac_back_to_back mac_carry mac_fwd mac_readshift
mac_saturation mac_status mac_tcm_raw bus_err unmapped mmio gpio_loopback irq_timer plic
plic2 dma_regs dma_copy dma_abort dma_err dma_overrun""".split()
SIM_TESTS.remove("gpio_loopback")
BOARD_TESTS = """dma_uart_tx_board dma_pingpong_board rst_sw_arm rst_sw_check wdt_arm
wdt_check""".split()
# Informational: need external wiring the board does not have (run, reported, not counted)
INFO_TESTS = ["gpio_loopback", "gpio_loopback_slow"]
ALL_TESTS = SIM_TESTS + BOARD_TESTS
NO_SIM = {"rst_sw_arm", "rst_sw_check", "wdt_arm", "wdt_check"}   # need the boot ROM / resets
HOST_RX = {"dma_uart_tx_board": bytes([0xA1, 0xA2, 0xA3, 0xA4])}  # host -> UART0 RX after the DMA bytes
SETTLE = {"wdt_arm": 0.6}                  # seconds to wait after the report (watchdog 0.3 s)

IMEM_BYTES, TCM_BYTES = 8192, 4096
TCM_BASE = 0x80000000


def _load_module(name):
    spec = importlib.util.spec_from_file_location(name, os.path.join(ROOT, "scripts", name + ".py"))
    m = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(m)
    return m


LOAD = _load_module("load")
E2H = _load_module("elf2hex")


def die(msg):
    sys.exit("board_selftest.py: error: " + msg)


# ------------------------------------------------------------------ build
def source_of(name):
    if name in ("hello", "imem_limit"):
        return os.path.join(BOARD_DIR, name + ".S")
    if name in BOARD_TESTS or name == "gpio_loopback_slow":
        return os.path.join(BOARD_DIR, "tests", name + ".S")
    if name == "mext_random":
        p = os.path.join(ROOT, "build", "gen", "mext_random.S")
        if not os.path.exists(p):
            subprocess.run(["make", "-s", "-C", ROOT, p], check=True, timeout=120)
        return p
    return os.path.join(ROOT, "tests", name + ".S")


def build_one(name, defs=()):
    out = os.path.join(BUILD, name)
    os.makedirs(out, exist_ok=True)
    elf = os.path.join(out, "test.elf")
    cmd = [GCC, "-march=rv32im_zicsr", "-mabi=ilp32", "-nostdlib", "-nostartfiles", "-static",
           "-I" + BOARD_DIR, "-I" + os.path.join(ROOT, "tests", "common"),
           "-T", os.path.join(BOARD_DIR, "link.ld"), "-DBOARD_NAME=" + name] + list(defs) + \
          ["-o", elf, source_of(name)]
    r = subprocess.run(cmd, capture_output=True, text=True, timeout=60)
    if r.returncode:
        return None, r.stderr.strip()
    subprocess.run([sys.executable, "-I", os.path.join(ROOT, "scripts", "elf2hex.py"), elf, out],
                   check=True, timeout=60)
    return elf, ""


def cmd_build(names):
    ok = True
    for n in names:
        elf, err = build_one(n)
        print("build %-20s %s" % (n, "ok" if elf else "FAILED\n" + err))
        ok &= bool(elf)
    return ok


# ------------------------------------------------------------------ images
def images(elf):
    """Full IMEM and TCM images (zero-filled) of an ELF -> list of frames."""
    data = open(elf, "rb").read()
    segs, _secs, syms = E2H.parse_elf(data)
    imem, tcm = bytearray(IMEM_BYTES), bytearray(TCM_BYTES)
    for a, b in segs:
        if a < IMEM_BYTES:
            imem[a:a + len(b)] = b
        else:
            tcm[a - TCM_BASE:a - TCM_BASE + len(b)] = b
    frames = []
    for base, img in ((0, imem), (TCM_BASE, tcm)):
        for k in range(0, len(img), LOAD.FRAME_BYTES):
            frames.append(LOAD.frame(base + k, bytes(img[k:k + LOAD.FRAME_BYTES])))
    frames.append(LOAD.frame(0, b""))
    return frames, syms, data


def uart_expect(name, syms, data):
    """Bytes the test's DMA must send on UART0 (UART0_EXPECT: one per TCM word)."""
    if "test_uart0_expect" not in syms:
        return b""
    addr, n = syms["test_uart0_expect"], syms.get("test_uart0_expect_n", 0)
    segs, _s, _y = E2H.parse_elf(data)
    for a, b in segs:
        if a <= addr < a + len(b):
            off = addr - a
            return bytes(b[off + 4 * i] for i in range(n))
    die("%s: UART0_EXPECT data not found" % name)


# ------------------------------------------------------------------ serial
class Port:
    def __init__(self, dev, baud):
        import serial
        self.s = serial.Serial(dev, baud, timeout=0.05)
        a = termios.tcgetattr(self.s.fd)
        a[0] |= termios.INPCK | termios.PARMRK
        a[0] &= ~(termios.IGNPAR | termios.ISTRIP | termios.IGNBRK | termios.BRKINT)
        termios.tcsetattr(self.s.fd, termios.TCSANOW, a)
        self.raw = bytearray()
        self.framing = 0
        self.log = open(os.path.join(BUILD, "serial.log"), "ab")

    def _pull(self):
        d = self.s.read(4096)
        if d:
            self.log.write(d)
            self.raw += d

    def _take(self, n):
        """Up to n decoded bytes from the raw buffer (PARMRK decoding)."""
        out = bytearray()
        while self.raw and len(out) < n:
            if self.raw[0] != 0xFF:
                out.append(self.raw.pop(0))
                continue
            if len(self.raw) < 2:
                break
            if self.raw[1] == 0xFF:
                out.append(0xFF)
                del self.raw[:2]
            elif len(self.raw) >= 3:
                self.framing += 1
                del self.raw[:3]
            else:
                break
        return bytes(out)

    def read(self, n, timeout):
        out, t_end = bytearray(), time.time() + timeout
        while len(out) < n and time.time() < t_end:
            out += self._take(n - len(out))
            if len(out) < n:
                self._pull()
        return bytes(out)

    def read_line(self, timeout, prefix=b"BT "):
        """Next line starting with prefix (others are kept in .junk)."""
        buf, t_end = bytearray(), time.time() + timeout
        while time.time() < t_end:
            b = self.read(1, max(0.0, t_end - time.time()))
            if not b:
                break
            buf += b
            if buf.endswith(b"\n"):
                line = bytes(buf).strip()
                buf = bytearray()
                if line.startswith(prefix):
                    return line.decode("ascii", "replace")
                self.junk.append(line)
        return None

    junk = []

    def flush(self):
        time.sleep(0.02)
        self._pull()
        self.raw = bytearray()
        self.s.reset_input_buffer()

    def write(self, b):
        self.s.write(b)
        self.s.flush()


def program(bit, tag):
    """JTAG (volatile) programming with a timeout; True if DONE = 1."""
    log = os.path.join(BUILD, "program_%s.log" % tag)
    cmd = "%s; vivado -mode batch -nojournal -nolog -source %s -tclargs %s" % (
        VIVADO_ENV, os.path.join(ROOT, "scripts", "board_program.tcl"), bit)
    try:
        r = subprocess.run(["bash", "-c", cmd], capture_output=True, text=True, timeout=300)
        out = r.stdout + r.stderr
    except subprocess.TimeoutExpired:
        out = "PROGRAM FAIL timeout"
    open(log, "w").write(out)
    return "PROGRAM OK DONE=1" in out


def handshake(p, tries=3):
    """Magic -> ACK. Returns the reply byte list seen."""
    seen = []
    for _ in range(tries):
        p.flush()
        p.write(LOAD.MAGIC)
        r = p.read(1, 1.5)
        seen.append(r.hex() if r else "none")
        if r and r[0] == LOAD.ACK:
            return True, seen
        time.sleep(0.3)
    return False, seen


def send_frames(p, frames, corrupt=None):
    """Send frames with NAK retry. corrupt = (frame index, byte index): the first
    send of that frame has the byte inverted. Returns (ok, replies, detail)."""
    replies = []
    for i, f in enumerate(frames):
        first = True
        for _ in range(LOAD.MAX_TRIES):
            g = f
            if corrupt and first and corrupt[0] == i:
                g = bytearray(f)
                g[corrupt[1]] ^= 0xFF
                g = bytes(g)
            first = False
            p.write(g)
            r = p.read(1, 2.0)
            replies.append((i, r.hex() if r else "none"))
            if not r or r[0] != LOAD.NAK:
                break
        if not r or r[0] != LOAD.ACK:
            return False, replies, "frame %d reply %s" % (i, r.hex() if r else "none")
    return True, replies, ""


def parse_bt(line):
    m = re.match(r"BT (\S+) (PASS|FAIL) cyc=([0-9a-f]{8}) n=([0-9a-f]{8})(.*)", line or "")
    if not m:
        return None
    return {"name": m.group(1), "status": m.group(2), "cyc": int(m.group(3), 16),
            "n": int(m.group(4), 16), "extra": m.group(5).strip()}


def run_one(p, name, rom_bit, results):
    elf = os.path.join(BUILD, name, "test.elf")
    frames, syms, data = images(elf)
    rec = {"name": name, "t": time.strftime("%H:%M:%S"), "status": "ERROR"}
    t0 = time.time()
    ok, seen = handshake(p)
    if not ok and rom_bit:
        rec["recovery"] = "jtag"
        ok = program(rom_bit, "recover") and handshake(p)[0]
    if not ok:
        rec["detail"] = "no ACK to magic: %s" % seen
        results.append(rec)
        return rec
    ok, _rep, detail = send_frames(p, frames)
    if not ok:
        rec["detail"] = "load: " + detail
        results.append(rec)
        return rec
    rec["load_s"] = round(time.time() - t0, 2)
    exp = uart_expect(name, syms, data)
    if exp:
        got = p.read(len(exp), 5.0)
        rec["uart_dma"] = "ok" if got == exp else "MISMATCH got=%s" % got.hex()
        if name in HOST_RX:
            time.sleep(0.01)
            p.write(HOST_RX[name])
    line = p.read_line(30.0)
    bt = parse_bt(line)
    if not bt or bt["name"] != name:
        rec["detail"] = "no report line (got %r, junk %r)" % (line, p.junk[-3:])
        results.append(rec)
        return rec
    rec.update(bt)
    if exp and rec.get("uart_dma") != "ok":
        rec["status"] = "FAIL"
    rec["framing"] = p.framing
    time.sleep(SETTLE.get(name, 0.05))
    results.append(rec)
    return rec


def write_results(results):
    with open(os.path.join(BUILD, "results.jsonl"), "a") as f:
        for r in results:
            f.write(json.dumps(r) + "\n")


def cmd_run(a, names, loop_minutes=None):
    p = Port(a.port, a.baud)
    loops, t_stop = 0, time.time() + 60 * (loop_minutes or 0)
    tally = {"pass": 0, "fail": 0, "error": 0}
    while True:
        loops += 1
        results = []
        for n in names:
            r = run_one(p, n, a.rom_bit, results)
            key = {"PASS": "pass", "FAIL": "fail"}.get(r["status"], "error")
            tally[key] += 1
            r["loop"] = loops
            print("%3d %-20s %-5s %s %s" % (loops, n, r["status"], r.get("cyc", ""),
                                             r.get("detail", r.get("extra", ""))), flush=True)
        write_results(results)
        if not loop_minutes or time.time() > t_stop:
            break
    print("SUMMARY loops=%d pass=%d fail=%d error=%d framing_errors=%d" % (
        loops, tally["pass"], tally["fail"], tally["error"], p.framing), flush=True)
    return tally["fail"] == 0 and tally["error"] == 0


# ------------------------------------------------------------------ sim
def cmd_sim(names):
    sim_dir = os.path.join(ROOT, "build", "sim")
    r = subprocess.run(["make", "-s", "-C", ROOT, "sim-build"], capture_output=True, text=True,
                       timeout=1800)
    if r.returncode:
        die("make sim-build failed:\n" + r.stdout + r.stderr)
    out = {}
    for n in names:
        if n in NO_SIM:
            continue
        d = os.path.join(BUILD, n)
        args = [l.strip() for l in open(os.path.join(d, "plusargs.txt")) if l.strip()]
        args = [x for x in args if not x.startswith(("HOLD_EX_STORES=", "BUS_WAIT=", "BUS_HANG"))]
        plus = " ".join("-testplusarg %s" % x for x in args + [
            "TEST=" + n, "TIMEOUT=3000000", "SIGOUT=%s/signature.txt" % d,
            "TRACE=%s/commit.log" % d])
        cmd = "%s; cd %s && xsim tb_top -R %s -log %s/xsim.log > /dev/null 2>&1" % (
            VIVADO_ENV, sim_dir, plus, d)
        subprocess.run(["bash", "-c", cmd], timeout=1800)
        log = open(os.path.join(d, "xsim.log")).read()
        res = re.search(r"^RESULT (\S+) test=\S+ cycles=(\d+)", log, re.M)
        x5 = [int(l.split()[1], 16) for l in open(os.path.join(d, "commit.log")) if l.startswith("x5 ")]
        first = open(os.path.join(d, "commit.log")).readline()
        cyc = (x5[-1] - x5[0]) & 0xFFFFFFFF if x5 and first.startswith("x5 ") else None
        out[n] = {"result": res.group(1) if res else "NONE",
                  "tb_cycles": int(res.group(2)) if res else None, "cyc": cyc}
        print("sim %-20s %-7s cyc=%s tb_cycles=%s" % (n, out[n]["result"],
              "%08x" % cyc if cyc is not None else "-", out[n]["tb_cycles"]), flush=True)
    path = os.path.join(BUILD, "sim_results.json")
    merged = json.load(open(path)) if os.path.exists(path) else {}
    merged.update(out)
    with open(path, "w") as f:
        json.dump(merged, f, indent=1)
    return out


# ------------------------------------------------------------------ loader checks
def cmd_loader(a):
    p = Port(a.port, a.baud)
    rep = []

    def hello(tag):
        ok, seen = handshake(p)
        if not ok:
            rep.append("%s: no ACK to magic %s" % (tag, seen))
            return None
        frames, _s, _d = images(os.path.join(BUILD, "hello", "test.elf"))
        ok, _r, det = send_frames(p, frames)
        line = p.read_line(5.0, prefix=b"CoreAccel-V hello") if ok else None
        rep.append("%s: load %s, banner %r" % (tag, "ok" if ok else det, line))
        time.sleep(0.05)
        return line

    l1 = hello("hello #1")
    l2 = hello("hello #2 (after the software reset)")
    # corrupted frame: byte 20 of frame 3 inverted on the first send -> NAK, resend -> ACK
    ok, seen = handshake(p)
    frames, _s, _d = images(os.path.join(BUILD, "hello", "test.elf"))
    ok2, replies, det = send_frames(p, frames, corrupt=(3, 20)) if ok else (False, [], "no ACK")
    f3 = [r for i, r in replies if i == 3]
    line = p.read_line(5.0, prefix=b"CoreAccel-V hello") if ok2 else None
    rep.append("corrupt frame 3: replies to frame 3 = %s (want ['15', '06']), load %s, banner %r" % (
        f3, "ok" if ok2 else det, line))
    time.sleep(0.05)
    # near the IMEM limit
    ok, seen = handshake(p)
    frames, _s, _d = images(os.path.join(BUILD, "imem_limit", "test.elf"))
    ok3, _r, det = send_frames(p, frames) if ok else (False, [], "no ACK")
    line = p.read_line(10.0) if ok3 else None
    rep.append("imem_limit: load %s, report %r" % ("ok" if ok3 else det, line))
    rep.append("framing errors: %d" % p.framing)
    print("\n".join(rep))
    return l1, l2, f3, line


def cmd_listen(a):
    p = Port(a.port, a.baud)
    p.flush()
    if a.program:
        ok = program(a.program, "listen")
        print("program:", "DONE=1" if ok else "FAILED")
    got = p.read(1 << 20, a.secs)
    sys.stdout.write(got.decode("ascii", "replace"))
    print("\n[listen] %d bytes, %d framing errors" % (len(got), p.framing))


def main():
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("cmd", choices=["build", "sim", "run", "soak", "loader", "listen"])
    ap.add_argument("names", nargs="*")
    ap.add_argument("--port", default="/dev/ttyUSB1")
    ap.add_argument("--baud", type=int, default=115200)
    ap.add_argument("--rom-bit", help="BOOT=rom bitstream for JTAG recovery")
    ap.add_argument("--minutes", type=float, default=30)
    ap.add_argument("--secs", type=float, default=5)
    ap.add_argument("--program", help="listen: program this bitstream first")
    a = ap.parse_args()
    os.makedirs(BUILD, exist_ok=True)
    names = a.names or (ALL_TESTS + INFO_TESTS + ["hello", "imem_limit"] if a.cmd == "build" else
                        ALL_TESTS + INFO_TESTS if a.cmd == "sim" else ALL_TESTS)
    if a.cmd == "build":
        sys.exit(0 if cmd_build(names) else 1)
    if a.cmd == "sim":
        cmd_sim(names)
    elif a.cmd == "run":
        sys.exit(0 if cmd_run(a, names) else 1)
    elif a.cmd == "soak":
        sys.exit(0 if cmd_run(a, names, a.minutes) else 1)
    elif a.cmd == "loader":
        cmd_loader(a)
    elif a.cmd == "listen":
        cmd_listen(a)


if __name__ == "__main__":
    main()
