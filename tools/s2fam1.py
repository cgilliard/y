#!/usr/bin/env python3
# s2fam1 -- convert a RISC-V assembly file into fam1: the hex words the
# core (bin/fam) compiles, keeping the comments.
#
# The words of the library that are machine code -- lib/use.fam1, and
# whatever else is written so -- have a .S beside them, and the .fam1 is made
# from it by this script and committed.  tools/famc and scripts/build.sh
# read only the .fam1, so building needs neither this script nor an
# assembler; this is for whoever changes the .S, or wants to see that the
# .fam1 is what the .S says.  (It is to fam1 what tools/s2fam0.py is to fam0.)
#
# In the .fam1, each instruction is a line: its 4 bytes, lowest first, as one
# hex word, the `,` that emits it, and the assembly as a comment:
#     83C20400 ,   // lbu  t0, 0(s1)             ( the next byte )
# The rest of the .S becomes this:
#     # text          // text          a comment, as it is
#     name:           // name:         a label: only a comment, in the .fam1
#     #fam text       text             a line of fam1, as it is: what starts
#                                      and ends a definition (`:I name`,
#                                      `;`), a `use` statement, ...
#     (blank)         (blank)
# An instruction's own `# comment` goes in ( ) after it.  A line that is
# several words (a `li` of a large number, a string) is several lines, the
# later ones marked `+`.
#
# Data is converted as instructions are: `.ascii`, `.asciz`, `.byte`,
# `.word` become the hex words of their bytes.  Words are 4 bytes, so data
# must be made up to a multiple of 4 before the next instruction or the
# end of a definition: `.balign 4, 0` (with the `, 0`: without it the
# assembler pads code only with whole instructions).
#
# So a .S is the bodies of its definitions, and `#fam` lines around them:
#     #fam :I name
#     name:
#         ...instructions...
#     #fam ;
# Every branch and jump must be to a label in the file, and the code must
# not care where it is: the core puts it where it likes.  So the address of
# a label is to be had only relative to the pc: `auipc` and `addi` with the
# %hi and %lo of a difference of two labels, not `la`.  The comments are
# `//`, the word of lib/base.fam1: that must be compiled before the .fam1 is.
# In a `:M` definition no comment may have a `;` standing alone, for there
# the first one ends the body; that is refused here.
#
# A file NAME.part.S is the source of only some of the definitions of
# NAME.fam1, the rest of which is kept by hand (lib/base.fam1 is).  --all
# leaves those alone: what such a file gives is put into the .fam1 by hand.
# --check says whether every definition it gives is in the .fam1 as given.
#
# Usage:
#   s2fam1.py lib/use.S -o lib/use.fam1           convert one file
#   s2fam1.py lib/use.S                          the same, to standard output
#   s2fam1.py --all                              convert every lib/*.S
#   s2fam1.py --check                            convert every lib/*.S and say
#                                               whether each committed .fam1
#                                               is identical (exit 1 if not)
# It needs python3 and the GNU assembler, objdump, objcopy and nm for
# RISC-V (riscv64-unknown-elf-as, -objdump, -objcopy, -nm).

import os, re, subprocess, sys

AS    = "riscv64-unknown-elf-as"
ODUMP = "riscv64-unknown-elf-objdump"
NM    = "riscv64-unknown-elf-nm"
OCOPY = "riscv64-unknown-elf-objcopy"

USAGE = "usage: s2fam1.py INPUT.S [-o OUTPUT.fam1] | --all | --check"

def every(check):
    """--all / --check: each lib/*.S to (or against) the .fam1 beside it."""
    import glob
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    bad = 0
    for inp in sorted(glob.glob(os.path.join(root, "lib", "**", "*.S"), recursive=True)):
        part = inp.endswith(".part.S")
        out = (inp[:-7] if part else inp[:-2]) + ".fam1"
        name = os.path.relpath(out, root)
        text = convert(inp)
        if part:
            if not check: continue
            # its definitions: each from the line that begins it to its `;`
            have = open(out).read() if os.path.isfile(out) else ""
            defs = re.findall(r"^:[MI]? .*?^;$", text, re.M | re.S)
            same = bool(defs) and all("\n" + d + "\n" in have for d in defs)
            print(name, f"has what {os.path.basename(inp)} gives" if same
                  else f"DIFFERS from what {os.path.basename(inp)} gives")
            bad += not same
            continue
        if not check:
            open(out, "w").write(text); print("wrote", name); continue
        same = os.path.isfile(out) and open(out).read() == text
        print(name, "is what its .S gives" if same else "DIFFERS from what its .S gives")
        bad += not same
    return 1 if bad else 0

def main():
    inp, out = None, None
    args = sys.argv[1:]
    if args in (["--all"], ["--check"]): return every(args == ["--check"])
    i = 0
    while i < len(args):
        a = args[i]
        if a in ("-o", "--output") and i + 1 < len(args): out = args[i+1]; i += 2
        elif a in ("-h", "--help"):
            print(USAGE); return 0
        elif a.startswith("-"): sys.exit(f"s2fam1: unknown option: {a}")
        else: inp = a; i += 1
    if inp is None: sys.exit(USAGE)
    if not os.path.isfile(inp): sys.exit(f"s2fam1: input not found: {inp}")
    text = convert(inp)
    if out: open(out, "w").write(text)
    else: sys.stdout.write(text)
    return 0

def split_comment(line):
    """(code, comment) of a source line: at the first # that is not in a string."""
    quote = None
    k = 0
    while k < len(line):
        c = line[k]
        if quote:
            if c == "\\": k += 1
            elif c == quote: quote = None
        elif c in "\"'": quote = c
        elif c == "#": return line[:k], line[k+1:]
        k += 1
    return line, ""

def convert(inp):
    """The fam1 text for the assembly file inp."""
    obj, lst, raw = inp + ".s2fam1.o", inp + ".s2fam1.lst", inp + ".s2fam1.bin"
    try:
        subprocess.run([AS, "-march=rv32i_zicsr", "-mabi=ilp32", f"-aln={lst}",
                        "--listing-cont-lines=1000000", "-o", obj, inp], check=True)
        listing = open(lst).read()
        relocs = subprocess.run([ODUMP, "-r", obj], check=True, capture_output=True, text=True).stdout
        undefined = subprocess.run([NM, "-u", obj], check=True, capture_output=True, text=True).stdout.split()
        subprocess.run([OCOPY, "-O", "binary", "-j", ".text", obj, raw], check=True)
        binary = open(raw, "rb").read()
    finally:
        for f in (obj, lst, raw):
            if os.path.exists(f): os.remove(f)
    undefined = [u for u in undefined if u != "U"]
    if undefined:
        sys.exit(f"s2fam1: {inp}: not defined in the file: {' '.join(undefined)}")
    # Branches and jumps to labels in the file are complete in the object.
    # Anything else that is left for a linker (`la`, `call`, ...) is not.
    for m in re.finditer(r"^[0-9a-f]+\s+(R_RISCV_\w+)\s+(\S+)", relocs, re.M):
        if m.group(1) not in ("R_RISCV_BRANCH", "R_RISCV_JAL"):
            sys.exit(f"s2fam1: {inp}: {m.group(1)} for {m.group(2)}: "
                     "an address the assembler leaves to a linker (use auipc with %hi/%lo of a difference)")

    # The listing: for each source line that makes bytes,
    #     "   9 0000 B7523412 \t    li t0, 0x12345678"
    # then, if there are more than fit, lines of "   9      93828267 ".
    first_re = re.compile(r"^\s*(\d+) ([0-9a-f]{4,}) ([0-9A-F]+)\s*\t")
    more_re  = re.compile(r"^\s*(\d+)\s+([0-9A-F]+)\s*$")
    by_line, at = {}, {}                    # source line -> its bytes; -> its address
    for ln in listing.splitlines():
        m = first_re.match(ln)
        if m:
            n = int(m.group(1)); at.setdefault(n, int(m.group(2), 16))
            by_line[n] = by_line.get(n, b"") + bytes.fromhex(m.group(3)); continue
        m = more_re.match(ln)
        if m: by_line[int(m.group(1))] += bytes.fromhex(m.group(2))
    if b"".join(by_line[n] for n in sorted(by_line)) != binary:
        sys.exit(f"s2fam1: {inp}: the listing and the object do not agree")

    out = []
    in_macro = False                        # between `#fam :M ...` and its `#fam ;`
    part = b""                              # bytes of a word not complete yet
    def comment(n, text):
        if in_macro and ";" in text.split():
            sys.exit(f"s2fam1: {inp}:{n}: a ';' alone in a comment would end the :M body")
        return ("// " + text).rstrip()
    def whole(n):
        if part: sys.exit(f"s2fam1: {inp}:{n}: what is before this does not end on a 4-byte boundary")
    lines = open(inp).read().splitlines()
    for n, raw in enumerate(lines, 1):
        s = raw.strip()
        if s.startswith("#fam ") or s == "#fam":
            whole(n)
            fam = s[4:].strip()
            words = fam.split()
            if words[:1] == [":M"]: in_macro = True
            if ";" in words: in_macro = False
            out.append(fam)
        elif s == "":
            out.append("")
        elif s.startswith("#"):
            out.append(comment(n, raw.strip()[1:].removeprefix(" ")))
        elif n in by_line:
            code, note = split_comment(s)
            code = re.sub(r"^\w+:\s*", "", code.strip())        # a label on the line
            parts = code.split(None, 1)
            data = parts[0].startswith(".")
            if not data and (at[n] % 4 or len(by_line[n]) % 4):
                sys.exit(f"s2fam1: {inp}:{n}: an instruction that is not on a 4-byte boundary")
            code = f"{parts[0]:<4} {parts[1] if len(parts) > 1 else ''}".rstrip()
            text = f"{code:<28}( {note.strip()} )" if note.strip() else code
            if part:                        # the line starts inside a word
                out.append(comment(n, text)); text = None
            part += by_line[n]
            while len(part) >= 4:
                out.append(f"{part[:4].hex().upper()} ,   " + comment(n, "  +" if text is None else text))
                part, text = part[4:], None
            if text is not None:            # not a whole word yet
                out.append(comment(n, text))
        else:
            out.append(comment(n, s))       # a label, or a directive: nothing to emit
    whole(len(lines))
    return "\n".join(out) + "\n"

if __name__ == "__main__":
    sys.exit(main())
