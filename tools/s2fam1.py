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
# several instructions (a `li` of a large number) is several lines, the
# later ones marked `+` with what the disassembler calls them.
#
# So a .S is the bodies of its definitions, and `#fam` lines around them:
#     #fam :I name
#     name:
#         ...instructions...
#     #fam ;
# Every branch and jump must be to a label in the file, and the code must
# not care where it is: the core puts it where it likes.  The comments are
# `//`, the word of lib/base.fam1: that must be compiled before the .fam1 is.
# In a `:M` definition no comment may have a `;` standing alone, for there
# the first one ends the body; that is refused here.
#
# Usage:
#   s2fam1.py lib/use.S -o lib/use.fam1           convert one file
#   s2fam1.py lib/use.S                          the same, to standard output
#   s2fam1.py --all                              convert every lib/*.S
#   s2fam1.py --check                            convert every lib/*.S and say
#                                               whether each committed .fam1
#                                               is identical (exit 1 if not)
# It needs python3 and the GNU assembler, objdump and nm for RISC-V
# (riscv64-unknown-elf-as, -objdump, -nm).

import os, re, subprocess, sys

AS    = "riscv64-unknown-elf-as"
ODUMP = "riscv64-unknown-elf-objdump"
NM    = "riscv64-unknown-elf-nm"

USAGE = "usage: s2fam1.py INPUT.S [-o OUTPUT.fam1] | --all | --check"

def every(check):
    """--all / --check: each lib/*.S to (or against) the .fam1 beside it."""
    import glob
    root = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    bad = 0
    for inp in sorted(glob.glob(os.path.join(root, "lib", "**", "*.S"), recursive=True)):
        out = inp[:-2] + ".fam1"
        name = os.path.relpath(out, root)
        text = convert(inp)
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

def convert(inp):
    """The fam text for the assembly file inp."""
    obj = inp + ".s2fam1.o"
    try:
        subprocess.run([AS, "-g", "-march=rv32i_zicsr", "-mabi=ilp32", "-o", obj, inp], check=True)
        dis = subprocess.run([ODUMP, "-dlz", obj], check=True, capture_output=True, text=True).stdout
        undefined = subprocess.run([NM, "-u", obj], check=True, capture_output=True, text=True).stdout.split()
    finally:
        if os.path.exists(obj): os.remove(obj)
    undefined = [u for u in undefined if u != "U"]
    if undefined:
        sys.exit(f"s2fam1: {inp}: not defined in the file: {' '.join(undefined)}")

    # objdump -dl: instructions in address order, each after the `file:NNN`
    # line that says which source line it is from.  An instruction is
    #     "  9c:\t00050493          \tmv\ts1,a0"
    line_re = re.compile(r"^\S*:(\d+)$")
    insn_re = re.compile(r"^\s*[0-9a-f]+:\t([0-9a-f]{8})\s+(.*)$")
    short_re = re.compile(r"^\s*[0-9a-f]+:\t[0-9a-f]{4}\s")
    by_line = {}                            # source line -> [(word, disassembly)]
    cur = 0
    for ln in dis.splitlines():
        m = line_re.match(ln)
        if m: cur = int(m.group(1)); continue
        if short_re.match(ln):
            sys.exit(f"s2fam1: {inp}:{cur}: not a 4-byte instruction (data is not converted)")
        m = insn_re.match(ln)
        if m:
            v = m.group(1)
            word = (v[6:8] + v[4:6] + v[2:4] + v[0:2]).upper()
            by_line.setdefault(cur, []).append((word, re.sub(r"\s+", " ", m.group(2)).strip()))

    out = []
    in_macro = False                        # between `#fam :M ...` and its `#fam ;`
    def comment(n, text):
        if in_macro and ";" in text.split():
            sys.exit(f"s2fam1: {inp}:{n}: a ';' alone in a comment would end the :M body")
        return ("// " + text).rstrip()
    for n, raw in enumerate(open(inp).read().splitlines(), 1):
        s = raw.strip()
        if s.startswith("#fam ") or s == "#fam":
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
            code, _, note = s.partition("#")
            code = re.sub(r"^\w+:\s*", "", code.strip())        # a label on the line
            parts = code.split(None, 1)
            code = f"{parts[0]:<5}{parts[1] if len(parts) > 1 else ''}".rstrip()
            text = f"{code:<28}( {note.strip()} )" if note.strip() else code
            for k, (word, asm) in enumerate(by_line[n]):
                out.append(f"{word} ,   " + comment(n, text if k == 0 else "  + " + asm))
        else:
            out.append(comment(n, s))       # a label, or a directive: nothing to emit
    return "\n".join(out) + "\n"

if __name__ == "__main__":
    sys.exit(main())
