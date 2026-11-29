# use  ( C: -- )   COMPILE-TIME: read a `use` statement from the source
#        and check it.  It emits nothing: the files a program's `use`
#        statements name are put in the input, before the program, by
#        tools/famc.  This word is what lets the core read past them --
#        and refuses the ones that are not written properly.
#
#        A statement is one of
#            use abc::def::name;
#            use abc::def::*;
#        that is: `use`; spaces or tabs; a path, which is names with `::`
#        between them, a name being letters, digits and `_` and not
#        starting with a digit; spaces or tabs, if any; `;`; and then
#        whitespace or the end of the input.  It is all on one line.
#
#        The path's last name is a word, a macro or an immediate word that
#        the file wants, and what is before it the file that defines it:
#        tools/famc takes abc::def to be the file abc/def.fam1 of the
#        library.  So a path has two names at least.  In place of the last
#        name, `*` is everything in the file.
#
#        A name that is wanted must be defined by the time the statement
#        is read -- famc has put the file that defines it earlier in the
#        input.  That it is defined is all that is checked: not which file
#        defined it, and every name of a file that is there can be used,
#        named or not.
#
#        A statement not written so, or wanting a name that is not
#        defined, stops the compiler with exit code 1 and
#            ? use src XXXXXXXX
#        where XXXXXXXX is how far into the input the wrong byte is (for a
#        name not defined, where the name starts), in hex -- as the core's
#        own `? src XXXXXXXX out XXXXXXXX` says.
#
#        An :I word.  It reads the source at s1, bounded by s2, and
#        leaves s1 just past the `;`; clobbers t0-t6 and a0-a7.
#
#        This is written in lib/use.S; tools/s2fam1.py makes lib/use.fam1
#        from it.

#fam :I use
use:
    addi    a6, x0, 0                   # a6 = how many names the path has so far
    addi    a7, x0, 0                   # a7 = 1 once the path has ended with *
#        Spaces and tabs before the path
sp1:
    bgeu    s1, s2, bad                 # the input ends: no path
    lbu     t0, 0(s1)
    addi    t1, x0, 0x20
    beq     t0, t1, sp1_skip            # a space
    addi    t1, x0, 0x09
    bne     t0, t1, name                # not a tab: a name starts here
sp1_skip:
    addi    s1, s1, 1
    jal     x0, sp1
#        T0 = the byte a name must start with: a letter or _ (or it is the
#        * that ends a path).  The name is packed as the core packs the
#        names in its table, to look the last one up there: t5 = its bytes
#        0-3, t6 = its bytes 4-7, lowest first.
name:
    addi    a5, s1, 0                   # a5 = where this name starts
    addi    t5, x0, 0
    addi    t6, x0, 0
    addi    t4, x0, 0                   # t4 = its length
    addi    t2, x0, 26
    addi    t1, x0, 0x2A
    beq     t0, t1, star                # *
    ori     t1, t0, 0x20                # a letter, either case, is now a-z
    addi    t1, t1, -0x61
    bltu    t1, t2, name_add
    addi    t1, x0, 0x5F
    bne     t0, t1, bad                 # nor _: not a name
#        T0 is a byte of the name: pack it, if it is one of the first 8
name_add:
    addi    t1, x0, 8
    bgeu    t4, t1, name_next
    andi    t1, t4, 3
    slli    t1, t1, 3
    sll     t3, t0, t1
    addi    t1, x0, 4
    bltu    t4, t1, name_lo
    or      t6, t6, t3
    jal     x0, name_next
name_lo:
    or      t5, t5, t3
#        The rest of the name: letters, digits and _
name_next:
    addi    t4, t4, 1
    addi    s1, s1, 1
    bgeu    s1, s2, bad                 # the input ends: no ';'
    lbu     t0, 0(s1)
    ori     t1, t0, 0x20
    addi    t1, t1, -0x61
    bltu    t1, t2, name_add            # a letter
    addi    t1, x0, 0x5F
    beq     t0, t1, name_add            # _
    addi    t1, t0, -0x30
    addi    t3, x0, 10
    bltu    t1, t3, name_add            # a digit
#        After a name: '::' and another name (or *), or the end of the path
    addi    a6, a6, 1
    addi    t1, x0, 0x3A
    bne     t0, t1, sp2                 # not ':': the path has ended
    addi    t3, s1, 1
    bgeu    t3, s2, bad
    lbu     t3, 0(t3)
    bne     t3, t1, bad                 # one ':' alone
    addi    s1, s1, 2
    bgeu    s1, s2, bad                 # the input ends after '::'
    lbu     t0, 0(s1)
    jal     x0, name
#        A * where a name would start: everything in the file.  It ends the
#        path, and cannot be all of it
star:
    beq     a6, x0, bad                 # no file before it
    addi    a6, a6, 1
    addi    a7, x0, 1
    addi    s1, s1, 1
    bgeu    s1, s2, bad                 # the input ends: no ';'
    lbu     t0, 0(s1)
#        Spaces and tabs after the path, t0 = the byte at s1
sp2:
    addi    t1, x0, 0x20
    beq     t0, t1, sp2_skip
    addi    t1, x0, 0x09
    bne     t0, t1, semi
sp2_skip:
    addi    s1, s1, 1
    bgeu    s1, s2, bad                 # the input ends: no ';'
    lbu     t0, 0(s1)
    jal     x0, sp2
#        The ';', and after it whitespace or the end of the input
semi:
    addi    t1, x0, 0x3B
    bne     t0, t1, bad                 # not ';'
    addi    s1, s1, 1
    bgeu    s1, s2, check               # the input ends: good
    lbu     t0, 0(s1)
    addi    t1, x0, 0x20
    beq     t0, t1, check               # a space
    addi    t1, t0, -0x09
    addi    t3, x0, 5
    bltu    t1, t3, check               # tab, LF, VT, FF or CR
    jal     x0, bad
#        The statement is written properly.  Its path must be a file and
#        something in it; and if that is a name, not *, the name must be
#        defined: one of those in the core's name table, which is 20 bytes
#        for each from s7 to s6, the packed name first
check:
    addi    t1, x0, 2
    bltu    a6, t1, bad_name            # one name: a file, and nothing in it
    bne     a7, x0, done                # *: everything
    addi    t1, x0, 8
    bltu    t1, t4, bad_name            # longer than any name defined
    addi    t0, s7, 0
find:
    bgeu    t0, s6, bad_name            # not in the table
    lw      t1, 0(t0)
    bne     t1, t5, find_next
    lw      t1, 4(t0)
    beq     t1, t6, done                # there it is
find_next:
    addi    t0, t0, 20
    jal     x0, find
#        What is wrong is the path's last name
bad_name:
    addi    s1, a5, 0
#        S1 = the byte that is wrong.  Write "? use src XXXXXXXX", where
#        XXXXXXXX is how far s1 is into the input (as the core's own "?
#        src" is),
#        And exit with 1.
bad:
    lui     t0, 0x10000                 # UART base 0x10000000
    lui     t3, 0x100
    add     t3, s7, t3                  # the core's call-site table, whose
    lw      t3, 24(t3)                  # word 24 is where the input starts
    sub     a1, s1, t3                  # a1 = how far in s1 is
    lui     a2, 0x73752
    addi    a2, a2, 0x03F               # a2 = "? us"
    lui     a3, 0x72732
    addi    a3, a3, 0x065               # a3 = "e sr"
    lui     a4, 0x2
    addi    a4, a4, 0x063               # a4 = "c "
#        Write the bytes of a2, lowest first, then those of a3 and a4
text:
    lbu     t1, 5(t0)                   # LSR
    andi    t1, t1, 0x20                # THR-empty bit
    beq     t1, x0, text
    sb      a2, 0(t0)
    srli    a2, a2, 8
    bne     a2, x0, text
    addi    a2, a3, 0
    addi    a3, a4, 0
    addi    a4, x0, 0
    bne     a2, x0, text
    addi    t5, x0, 8                   # 8 hex digits
#        Write the top 4 bits of a1 as a hex digit
hex:
    srli    a0, a1, 28
    slli    a1, a1, 4
    addi    t2, x0, 10
    bltu    a0, t2, hex_digit
    addi    a0, a0, 7                   # A-F
hex_digit:
    addi    a0, a0, 0x30
hex_wait:
    lbu     t1, 5(t0)
    andi    t1, t1, 0x20
    beq     t1, x0, hex_wait
    sb      a0, 0(t0)
    addi    t5, t5, -1
    bne     t5, x0, hex
    addi    a0, x0, 0x0A                # LF
lf_wait:
    lbu     t1, 5(t0)
    andi    t1, t1, 0x20
    beq     t1, x0, lf_wait
    sb      a0, 0(t0)
    lui     t0, 0x100                   # SiFive finisher 0x100000
    lui     t1, 0x13
    addi    t1, t1, 0x333               # 0x00013333 = FAIL -> exit 1
    sw      t1, 0(t0)
spin:
    jal     x0, spin                    # spin until QEMU exits
#        The statement is good, and s1 is just past its ';'
done:
#fam ;

# This file's comments are the `//` of lib/base.fam1, so it names that file,
# and tools/famc puts it before this one.  The statement is down here
# because only from here on is there a `use` for the core to read it with.
#fam use base::*;
