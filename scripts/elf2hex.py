#!/usr/bin/env python3
# SPDX-License-Identifier: Apache-2.0
"""Split a CoreAccel-V ELF into $readmemh word images.

Usage: elf2hex.py <file.elf> <outdir>
       elf2hex.py --rom <loader.elf> <outdir>   (boot ROM: writes bootrom.hex only)

Writes into <outdir>:
  imem.hex      .text words for IMEM  (0x0000_0000, 8 KB)
  tcm.hex       initialised data for TCM (0x8000_0000, 4 KB); omitted if empty
  expected.hex  contents of the non-loaded .expected section (tests only)
  plusargs.txt  KEY=VALUE lines consumed by the xsim harness
                (DBUS_ERRORS / ILLEGAL_ERRORS / MISALIGNED_ERRORS=<n> if the ELF
                 defines expected_dbus_errors / _illegal_errors / _misaligned_errors,
                 HOLD_EX_STORES=<n> if it defines test_hold_ex_stores;
                BOOT=rom, BOOT_CASE=<n>, BOOT_MODE=<n>, CLK_SEL=<n>,
                NO_PIN_RESET=<n>, TIMEOUT=<n> if it defines test_boot_rom /
                test_boot_case / test_boot_mode / test_clk_sel /
                test_no_pin_reset / test_timeout)

Only PT_LOAD segments with file contents are emitted, routed by physical
address. Anything outside IMEM/TCM is an error, so a stray section can never
silently produce a 2 GB binary or land in the wrong memory. The boot ROM
region (0x0001_0000, 4 KB) is accepted only with --rom, and then it is the
only one: the loader must be .text only.
"""
import os
import struct
import sys

REGIONS = {
    "imem": (0x00000000, 8 * 1024),
    "tcm": (0x80000000, 4 * 1024),
}
ROM_REGION = (0x00010000, 4 * 1024)


def die(msg):
    sys.exit("elf2hex: error: " + msg)


def parse_elf(data):
    if data[:4] != b"\x7fELF" or data[4] != 1 or data[5] != 1:
        die("not a 32-bit little-endian ELF")
    (e_phoff, e_shoff, _flags, _ehsize, e_phentsize, e_phnum,
     e_shentsize, e_shnum, e_shstrndx) = struct.unpack_from("<IIIHHHHHH", data, 0x1C)

    segments = []
    for i in range(e_phnum):
        p_type, p_offset, _vaddr, p_paddr, p_filesz, _memsz, _f, _a = struct.unpack_from(
            "<IIIIIIII", data, e_phoff + i * e_phentsize)
        if p_type == 1 and p_filesz:
            segments.append((p_paddr, data[p_offset:p_offset + p_filesz]))

    sections = []
    for i in range(e_shnum):
        sections.append(struct.unpack_from("<IIIIIIIIII", data, e_shoff + i * e_shentsize))
    shstr = sections[e_shstrndx]

    def name_at(strtab_hdr, off):
        start = strtab_hdr[4] + off
        return data[start:data.index(b"\0", start)].decode()

    named = {name_at(shstr, s[0]): s for s in sections}

    symbols = {}
    for s in sections:
        if s[1] == 2:  # SHT_SYMTAB
            strtab = sections[s[6]]
            for j in range(s[5] // 16):
                st_name, st_value = struct.unpack_from("<II", data, s[4] + j * 16)
                if st_name:
                    symbols[name_at(strtab, st_name)] = st_value
    return segments, named, symbols


def words_of(blob):
    blob = blob + b"\0" * (-len(blob) % 4)
    return [struct.unpack_from("<I", blob, k)[0] for k in range(0, len(blob), 4)]


def write_hex(path, base, chunks):
    """chunks: list of (byte_addr, bytes). Emits @word_index records."""
    lines, nxt = [], None
    for addr, blob in sorted(chunks):
        if (addr - base) % 4:
            die("segment at 0x%08x is not word aligned" % addr)
        idx = (addr - base) // 4
        if idx != nxt:
            lines.append("@%x" % idx)
        ws = words_of(blob)
        lines.extend("%08x" % w for w in ws)
        nxt = idx + len(ws)
    with open(path, "w") as f:
        f.write("\n".join(lines) + "\n")


def main():
    argv = sys.argv[1:]
    rom = argv[:1] == ["--rom"]
    if rom:
        argv = argv[1:]
    if len(argv) != 2:
        die("usage: elf2hex.py [--rom] <file.elf> <outdir>")
    elf, outdir = argv[0], os.path.abspath(argv[1])
    with open(elf, "rb") as f:
        segments, sections, symbols = parse_elf(f.read())

    if rom:
        base, size = ROM_REGION
        for addr, blob in segments:
            if not (base <= addr and addr + len(blob) <= base + size):
                die("ROM image: segment 0x%08x..0x%08x is outside the boot ROM"
                    % (addr, addr + len(blob)))
        for name in sections:
            if name.startswith((".data", ".sdata", ".bss", ".sbss", ".rodata", ".srodata")) \
                    and sections[name][5]:
                die("ROM image: section %s is not allowed (the loader is .text only)" % name)
        if not segments:
            die("ROM image: no .text")
        write_hex(os.path.join(outdir, "bootrom.hex"), base, segments)
        return

    routed = {k: [] for k in REGIONS}
    for addr, blob in segments:
        for name, (base, size) in REGIONS.items():
            if base <= addr and addr + len(blob) <= base + size:
                routed[name].append((addr, blob))
                break
        else:
            die("segment 0x%08x..0x%08x is outside IMEM/TCM" % (addr, addr + len(blob)))

    if not routed["imem"]:
        die("no .text found for IMEM")

    args = []
    for name, chunks in routed.items():
        if chunks:
            path = os.path.join(outdir, name + ".hex")
            write_hex(path, REGIONS[name][0], chunks)
            args.append("%s=%s" % (name.upper(), path))

    if ".expected" in sections:
        hdr = sections[".expected"]
        with open(elf, "rb") as f:
            f.seek(hdr[4])
            exp = words_of(f.read(hdr[5]))
        if "begin_signature" not in symbols or "end_signature" not in symbols:
            die(".expected present but begin_signature/end_signature missing")
        sig_begin, sig_end = symbols["begin_signature"], symbols["end_signature"]
        sig_room = (sig_end - sig_begin) // 4
        if len(exp) > sig_room:
            die("%d checks but signature region holds only %d words" % (len(exp), sig_room))
        tcm_base, tcm_size = REGIONS["tcm"]
        if not (tcm_base <= sig_begin and sig_end <= tcm_base + tcm_size):
            die("signature region must live in TCM")
        path = os.path.join(outdir, "expected.hex")
        with open(path, "w") as f:
            f.write("".join("%08x\n" % w for w in exp))
        args += ["EXPECTED=%s" % path, "SIG_BEGIN=%08x" % sig_begin, "SIG_WORDS=%d" % len(exp)]

    if "test_boot_rom" in symbols:         # run in the BOOT=rom snapshot (tb_top_rom)
        args.append("BOOT=rom")
    for sym, key in (("test_boot_case", "BOOT_CASE"), ("test_boot_mode", "BOOT_MODE"),
                     ("test_clk_sel", "CLK_SEL"), ("test_no_pin_reset", "NO_PIN_RESET"),
                     ("test_timeout", "TIMEOUT")):   # TIMEOUT: wins over the Makefile's
        if sym in symbols:
            args.append("%s=%d" % (key, symbols[sym]))
    if "test_hold_ex_stores" in symbols:   # listed before the Makefile's HOLD, so it wins
        args.append("HOLD_EX_STORES=%d" % symbols["test_hold_ex_stores"])
    if "test_bus_wait" in symbols:         # same: wins over the Makefile's WAIT
        args.append("BUS_WAIT=%d" % symbols["test_bus_wait"])
    if "test_bus_hang_addr" in symbols:
        args.append("BUS_HANG_ADDR=%08x" % symbols["test_bus_hang_addr"])
    if "test_bus_hang_cycles" in symbols:
        args.append("BUS_HANG_CYCLES=%d" % symbols["test_bus_hang_cycles"])
    if "test_uart0_expect" in symbols:     # bytes UART0 must send (one per TCM word)
        args.append("UART0_EXPECT=%08x" % symbols["test_uart0_expect"])
        args.append("UART0_EXPECT_N=%d" % symbols.get("test_uart0_expect_n", 0))
    for sym, key in (("expected_dbus_errors", "DBUS_ERRORS"),
                     ("expected_illegal_errors", "ILLEGAL_ERRORS"),
                     ("expected_misaligned_errors", "MISALIGNED_ERRORS"),
                     ("expected_other_traps", "OTHER_TRAPS")):
        if sym in symbols:
            args.append("%s=%d" % (key, symbols[sym]))

    with open(os.path.join(outdir, "plusargs.txt"), "w") as f:
        f.write("\n".join(args) + "\n")


if __name__ == "__main__":
    main()
