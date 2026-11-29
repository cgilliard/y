# famfile  ( C: -- )   COMPILE-TIME: the macro core.  It reads a .fam file,
#        the macro language of doc/macro-core.md, where the fam core would
#        read low-level fam.
#
#        tools/famc puts a line before a .fam file in the input:
#            famfile M LENGTH NAME
#        M is one letter, what to do with the file; LENGTH is how many
#        bytes it has, in decimal; NAME is the file's name, for messages,
#        and is the rest of the line.  The file's LENGTH bytes come after
#        the line's end.  This word reads them all, and leaves the source
#        cursor (s1) just past them.
#
#        What it can do so far is M = t: write the file's tokens, one a
#        line, and end the compiler with exit code 0:
#            LINE:COLUMN KIND TEXT
#        where KIND is ident, number, string, char, punct or param, and
#        TEXT is the token as it is written.  (That is `tools/famc
#        --tokens`.)
#
#        What is wrong in the file is reported, the first thing only, as
#            NAME:LINE:COLUMN: error: MESSAGE
#        and ends the compiler with exit code 1.  Lines and columns count
#        from 1, and a column is a byte.
#
#        An :I word.  It clobbers t0-t6 and a0-a7.  While it reads:
#            a7 = the UART                  a6 = the file's name (ends at LF)
#            a5 = the file's first byte     a4 = just past its last
#            a3 = the next byte to read     a2 = where the token began
#        There is no jalr here, as nowhere in fam: the one piece of code
#        that is come back from, print_pos, is told where to go next in t6.
#
#        This is written in lib/macro.S; tools/s2fam1.py makes
#        lib/macro.fam1 from it.

# LA reg, label -- reg = the address of label, wherever this code is.
.macro LA reg, label
_la\@:
    .equ    _la_off\@, (\label - _la\@)
    auipc   \reg, %hi(_la_off\@)
    addi    \reg, \reg, %lo(_la_off\@)
.endm

# PUTC reg -- write the byte in reg to the UART.  Clobbers a1.
.macro PUTC reg
_pc\@:
    lbu     a1, 5(a7)                   # LSR
    andi    a1, a1, 0x20                # THR-empty bit
    beqz    a1, _pc\@
    sb      \reg, 0(a7)
.endm

# PUTS -- write the bytes at t5, up to a 0.  Clobbers t0, t5, a1.
.macro PUTS
_ps\@:
    lbu     t0, 0(t5)
    beqz    t0, _ps_end\@
    PUTC    t0
    addi    t5, t5, 1
    j       _ps\@
_ps_end\@:
.endm

# ERROR message, where -- report the message, at the byte the register
# `where` points to, and stop.  A byte of value 1 in the message is
# replaced by the byte in t1.
.macro ERROR message, where
    mv      t2, \where
    LA      t0, \message
    j       error
.endm

# IS_NAME reg, yes -- go to `yes` if the byte in reg can be in a name: a
# letter, a digit or _.  Clobbers t1, t2.
.macro IS_NAME reg, yes
    ori     t1, \reg, 0x20              # a letter, either case, is now a-z
    addi    t1, t1, -'a'
    li      t2, 26
    bltu    t1, t2, \yes
    addi    t1, \reg, -'0'
    li      t2, 10
    bltu    t1, t2, \yes
    li      t1, '_'
    beq     \reg, t1, \yes
.endm

# IS_NAME_START reg, yes -- the same, less the digits: what a name starts with.
.macro IS_NAME_START reg, yes
    ori     t1, \reg, 0x20
    addi    t1, t1, -'a'
    li      t2, 26
    bltu    t1, t2, \yes
    li      t1, '_'
    beq     \reg, t1, \yes
.endm

#fam :I famfile
famfile:
    lui     a7, 0x10000                 # UART base 0x10000000

# The rest of the line: " M LENGTH NAME" and its LF.
    addi    t0, s1, 3
    bgeu    t0, s2, bad_marker
    lbu     t0, 1(s1)
    li      t1, 't'
    bne     t0, t1, bad_marker          # only the tokens, so far
    addi    a3, s1, 3
    li      a4, 0                       # the length, a digit at a time
length:
    bgeu    a3, s2, bad_marker
    lbu     t0, 0(a3)
    addi    t0, t0, -'0'
    li      t1, 10
    bgeu    t0, t1, length_end
    slli    t1, a4, 3
    slli    a4, a4, 1
    add     a4, a4, t1                  # ten times it
    add     a4, a4, t0
    addi    a3, a3, 1
    j       length
length_end:
    addi    a6, a3, 1                   # the name, after the space
    mv      a3, a6
name_end:
    bgeu    a3, s2, bad_marker
    lbu     t0, 0(a3)
    addi    a3, a3, 1
    li      t1, '\n'
    bne     t0, t1, name_end
    mv      a5, a3                      # the file starts after the LF
    add     a4, a5, a4                  # and ends LENGTH bytes on
    bltu    s2, a4, bad_marker          # which the input must have
    mv      s1, a4                      # where the fam core reads on from

# next: the next token, after any whitespace and comments.
next:
    bgeu    a3, a4, finish
    lbu     t0, 0(a3)
    li      t1, ' '
    beq     t0, t1, skip
    li      t1, '\n'
    beq     t0, t1, skip
    li      t1, '\t'
    beq     t0, t1, skip
    li      t1, '\r'
    beq     t0, t1, skip
    mv      a2, a3                      # a token, or a comment, starts here
    li      t1, '/'
    bne     t0, t1, token
    addi    t3, a3, 1
    bgeu    t3, a4, token
    lbu     t3, 0(t3)
    beq     t3, t1, line_comment        # //
    li      t1, '*'
    beq     t3, t1, block_comment       # /*
    j       token
skip:
    addi    a3, a3, 1
    j       next

# A // comment: to the end of the line.
line_comment:
    addi    a3, a3, 1
    bgeu    a3, a4, finish
    lbu     t0, 0(a3)
    li      t1, '\n'
    bne     t0, t1, line_comment
    j       next

# A /* comment: to its */, those of the comments inside it not counting.
block_comment:
    li      t3, 0                       # t3 = how many are open
block_open:
    addi    t3, t3, 1
    addi    a3, a3, 2
block_scan:
    addi    t0, a3, 1
    bgeu    t0, a4, block_unclosed      # not two bytes left
    lbu     t0, 0(a3)
    lbu     t1, 1(a3)
    li      t2, '/'
    bne     t0, t2, block_star
    li      t2, '*'
    beq     t1, t2, block_open          # /*
    j       block_other
block_star:
    li      t2, '*'
    bne     t0, t2, block_other
    li      t2, '/'
    bne     t1, t2, block_other
    addi    a3, a3, 2                   # */
    addi    t3, t3, -1
    bnez    t3, block_scan
    j       next
block_other:
    addi    a3, a3, 1
    j       block_scan
block_unclosed:
    ERROR   m_comment, a2

# token: t0 = its first byte, which is at a3 and a2.
token:
    IS_NAME_START t0, ident
    addi    t1, t0, -'0'
    li      t2, 10
    bltu    t1, t2, number
    li      t1, '"'
    beq     t0, t1, string
    li      t1, '\''
    beq     t0, t1, char
    li      t1, '$'
    beq     t0, t1, param

# A punctuator: the first in the table, which has the longest first, that
# is what the next bytes are.  An entry is its length and its bytes.
    LA      t3, puncts
punct_try:
    lbu     t4, 0(t3)                   # t4 = this one's length
    beqz    t4, punct_none              # the table's end
    add     t5, a3, t4
    bltu    a4, t5, punct_no            # the file has not that many bytes
    li      t5, 0                       # t5 = how many bytes are the same
punct_byte:
    add     t1, t3, t5
    lbu     t1, 1(t1)
    add     t2, a3, t5
    lbu     t2, 0(t2)
    bne     t1, t2, punct_no
    addi    t5, t5, 1
    bne     t5, t4, punct_byte
    add     a3, a3, t4
    LA      a0, k_punct
    j       emit
punct_no:
    addi    t3, t3, 4
    j       punct_try
punct_none:
    mv      t1, t0
    ERROR   m_character, a3

# An identifier.
ident:
    LA      a0, k_ident
# name_rest: the rest of a name, and that is the token, of the kind in a0.
name_rest:
    addi    a3, a3, 1
    bgeu    a3, a4, emit
    lbu     t0, 0(a3)
    IS_NAME t0, name_rest
    j       emit

# A parameter: $ and a name.
param:
    addi    a3, a3, 1
    bgeu    a3, a4, param_bad
    lbu     t0, 0(a3)
    LA      a0, k_param
    IS_NAME_START t0, name_rest
param_bad:
    ERROR   m_dollar, a2

# A number: decimal, or hex after 0x, or binary after 0b; a _ may stand
# between two digits; and a name right after it is its suffix.
number:
    LA      a0, k_number
    li      t1, '0'
    bne     t0, t1, decimal
    addi    t3, a3, 1
    bgeu    t3, a4, decimal
    lbu     t3, 0(t3)
    li      t1, 'x'
    beq     t3, t1, hex
    li      t1, 'b'
    beq     t3, t1, binary
decimal:
    addi    a3, a3, 1
decimal_next:
    bgeu    a3, a4, emit
    lbu     t0, 0(a3)
    addi    t1, t0, -'0'
    li      t2, 10
    bltu    t1, t2, decimal
    li      t1, '_'
    bne     t0, t1, suffix
    addi    t3, a3, 1                   # a _: is a digit after it?
    bgeu    t3, a4, suffix
    lbu     t3, 0(t3)
    addi    t3, t3, -'0'
    bgeu    t3, t2, suffix
    j       decimal                     # yes: it is between two digits
# suffix: the number's digits are done, and t0 = the byte after them.
suffix:
    IS_NAME_START t0, name_rest
    j       emit

hex:
    addi    a3, a3, 2
    bgeu    a3, a4, hex_none
    lbu     t0, 0(a3)
    li      t6, 0                       # t6 = 0: no digit yet
hex_next:
    addi    t1, t0, -'0'
    li      t2, 10
    bltu    t1, t2, hex_digit
    ori     t1, t0, 0x20
    addi    t1, t1, -'a'
    li      t2, 6
    bltu    t1, t2, hex_digit
    beqz    t6, hex_none
    li      t1, '_'
    bne     t0, t1, suffix
    addi    t3, a3, 1                   # a _: is a hex digit after it?
    bgeu    t3, a4, suffix
    lbu     t3, 0(t3)
    addi    t1, t3, -'0'
    li      t2, 10
    bltu    t1, t2, hex_digit
    ori     t1, t3, 0x20
    addi    t1, t1, -'a'
    li      t2, 6
    bgeu    t1, t2, suffix
hex_digit:
    li      t6, 1
    addi    a3, a3, 1
    bgeu    a3, a4, emit
    lbu     t0, 0(a3)
    j       hex_next
hex_none:
    ERROR   m_hex, a2

binary:
    addi    a3, a3, 2
    bgeu    a3, a4, binary_none
    lbu     t0, 0(a3)
    li      t6, 0                       # t6 = 0: no digit yet
binary_next:
    addi    t1, t0, -'0'
    li      t2, 2
    bltu    t1, t2, binary_digit
    li      t2, 10
    bltu    t1, t2, binary_bad          # 2 to 9
    beqz    t6, binary_none
    li      t1, '_'
    bne     t0, t1, suffix
    addi    t3, a3, 1                   # a _: is a binary digit after it?
    bgeu    t3, a4, suffix
    lbu     t3, 0(t3)
    addi    t3, t3, -'0'
    li      t2, 2
    bgeu    t3, t2, suffix
binary_digit:
    li      t6, 1
    addi    a3, a3, 1
    bgeu    a3, a4, emit
    lbu     t0, 0(a3)
    j       binary_next
binary_none:
    ERROR   m_binary, a2
binary_bad:
    mv      t1, t0
    ERROR   m_binary_digit, a3

# A string: to the next ", on the same line.
string:
    addi    a3, a3, 1
    bgeu    a3, a4, string_unclosed
    lbu     t0, 0(a3)
    li      t1, '\n'
    beq     t0, t1, string_unclosed
    li      t1, '"'
    beq     t0, t1, string_end
    li      t1, '\\'
    bne     t0, t1, string
    li      t6, 0                       # an escape: come back to string
    j       escape
string_end:
    addi    a3, a3, 1
    LA      a0, k_string
    j       emit
string_unclosed:
    ERROR   m_string, a2

# A character: one byte, or one escape, between two '.
char:
    addi    a3, a3, 1
    bgeu    a3, a4, char_unclosed
    lbu     t0, 0(a3)
    li      t1, '\n'
    beq     t0, t1, char_unclosed
    li      t1, '\''
    beq     t0, t1, char_size           # '' has no byte
    li      t1, '\\'
    bne     t0, t1, char_close
    li      t6, 1                       # an escape: come back to char_close
    j       escape
char_close:
    addi    a3, a3, 1
    bgeu    a3, a4, char_unclosed
    lbu     t0, 0(a3)
    li      t1, '\n'
    beq     t0, t1, char_unclosed
    li      t1, '\''
    bne     t0, t1, char_size           # more than one byte
    addi    a3, a3, 1
    LA      a0, k_char
    j       emit
char_unclosed:
    ERROR   m_char, a2
char_size:
    ERROR   m_char_size, a2

# escape: a3 is at a \.  Check what is after it, and leave a3 at the
# escape's last byte; then on to string (t6 = 0) or char_close (t6 = 1).
escape:
    addi    t3, a3, 1
    bgeu    t3, a4, escape_unclosed
    lbu     t0, 0(t3)
    li      t1, '\n'
    beq     t0, t1, escape_unclosed
    LA      t4, escapes
escape_try:
    lbu     t1, 0(t4)
    beqz    t1, escape_x
    addi    t4, t4, 1
    bne     t0, t1, escape_try
    mv      a3, t3
    j       escape_end
escape_x:
    li      t1, 'x'
    bne     t0, t1, escape_bad
    addi    t4, a3, 3                   # \xNN: two hex digits
    bgeu    t4, a4, escape_x_bad
    lbu     t5, 2(a3)
    li      t4, 2
escape_hex:
    addi    t1, t5, -'0'
    li      t2, 10
    bltu    t1, t2, escape_hex_ok
    ori     t1, t5, 0x20
    addi    t1, t1, -'a'
    li      t2, 6
    bgeu    t1, t2, escape_x_bad
escape_hex_ok:
    lbu     t5, 3(a3)
    addi    t4, t4, -1
    bnez    t4, escape_hex
    addi    a3, a3, 3
escape_end:
    beqz    t6, string
    j       char_close
escape_bad:
    mv      t1, t0
    ERROR   m_escape, a3
escape_x_bad:
    ERROR   m_escape_hex, a3
escape_unclosed:
    bnez    t6, char_unclosed
    j       string_unclosed

# emit: a token: [a2, a3), of the kind whose name a0 points to.  Write
# "LINE:COLUMN KIND TEXT".
emit:
    mv      t2, a2
    li      t6, 0
    j       print_pos
emit_kind:
    li      t0, ' '
    PUTC    t0
    mv      t5, a0
    PUTS
    li      t0, ' '
    PUTC    t0
    mv      t5, a2
emit_text:
    lbu     t0, 0(t5)
    PUTC    t0
    addi    t5, t5, 1
    bne     t5, a3, emit_text
    li      t0, '\n'
    PUTC    t0
    j       next

# finish: the file's end.  The tokens are all there is to do: exit with 0.
finish:
    li      t0, 0x100000                # SiFive finisher
    li      t1, 0x5555                  # PASS -> exit 0
    sw      t1, 0(t0)
finish_spin:
    j       finish_spin

# print_pos: write "LINE:COLUMN" for the byte t2 points to, counting the
# file's lines up to it; then on to emit_kind (t6 = 0) or error_text
# (t6 = 1).  Clobbers t0-t5 and a1; not a0 or a2.
print_pos:
    li      t3, 1                       # t3 = the line
    mv      t4, a5                      # t4 = where it starts
    mv      t5, a5
pos_scan:
    bgeu    t5, t2, pos_found
    lbu     t1, 0(t5)
    addi    t5, t5, 1
    li      t0, '\n'
    bne     t1, t0, pos_scan
    addi    t3, t3, 1
    mv      t4, t5
    j       pos_scan
pos_found:
    sub     t4, t2, t4
    addi    t4, t4, 1                   # t4 = the column
# Write t3 in decimal: for each power of ten, largest first, how many times
# it can be taken away is a digit.  Then the same for t4, if it is not 0.
pos_number:
    LA      t5, powers
    li      t0, 0                       # t0 = 0 until a digit is written
pos_power:
    lw      t1, 0(t5)
    li      t2, 0                       # t2 = the digit
pos_take:
    bltu    t3, t1, pos_digit
    sub     t3, t3, t1
    addi    t2, t2, 1
    j       pos_take
pos_digit:
    or      t0, t0, t2                  # no zeros before the first digit,
    sltiu   a1, t1, 2
    or      t0, t0, a1                  # but the last digit always
    beqz    t0, pos_no_digit
    addi    t2, t2, '0'
    PUTC    t2
pos_no_digit:
    addi    t5, t5, 4
    li      a1, 1
    bne     t1, a1, pos_power
    beqz    t4, pos_end                 # that was the column
    li      t0, ':'
    PUTC    t0
    mv      t3, t4
    li      t4, 0
    j       pos_number
pos_end:
    beqz    t6, emit_kind
    j       error_text

# error: t0 = the message, t2 = the byte it is about, t1 = a byte to put in
# the message where it has a byte of value 1.  Write
# "NAME:LINE:COLUMN: error: MESSAGE", and exit with 1.
error:
    mv      a0, t0
    mv      a2, t1
    mv      t5, a6                      # the file's name, up to its LF
error_name:
    lbu     t0, 0(t5)
    li      t1, '\n'
    beq     t0, t1, error_pos
    PUTC    t0
    addi    t5, t5, 1
    j       error_name
error_pos:
    li      t0, ':'
    PUTC    t0
    li      t6, 1
    j       print_pos
error_text:
    LA      t5, m_error
    PUTS
    mv      t5, a0
error_byte:
    lbu     t0, 0(t5)
    addi    t5, t5, 1
    beqz    t0, fail
    li      t1, 1
    beq     t0, t1, error_insert
    PUTC    t0
    j       error_byte
# The byte for the message, in a2: as it is if it can be seen, and
# otherwise as \xNN.
error_insert:
    addi    t1, a2, -0x20
    li      t2, 0x5F
    bgeu    t1, t2, error_hex           # not 0x20 to 0x7E
    PUTC    a2
    j       error_byte
error_hex:
    li      t0, '\\'
    PUTC    t0
    li      t0, 'x'
    PUTC    t0
    srli    t0, a2, 4
    li      t3, 2                       # two digits, the high one first
error_hex_digit:
    andi    t0, t0, 15
    li      t1, 10
    bltu    t0, t1, error_hex_09
    addi    t0, t0, 'A' - '0' - 10
error_hex_09:
    addi    t0, t0, '0'
    PUTC    t0
    mv      t0, a2
    addi    t3, t3, -1
    bnez    t3, error_hex_digit
    j       error_byte

# bad_marker: the line famc should have written is not as it should be.
bad_marker:
    LA      t5, m_marker
    PUTS
# fail: end the line, and exit with 1.
fail:
    li      t0, '\n'
    PUTC    t0
    li      t0, 0x100000                # SiFive finisher
    li      t1, 0x13333                 # FAIL -> exit 1
    sw      t1, 0(t0)
fail_spin:
    j       fail_spin

# The powers of ten, for print_pos.
powers:
    .word   1000000000, 100000000, 10000000, 1000000, 100000
    .word   10000, 1000, 100, 10, 1

# The punctuators, the longest first: the length of each, and its bytes.
# The table ends with a length of 0.  (To add one, add it here, before any
# that is the start of it.)
puncts:
    .byte   3, '<', '<', '='
    .byte   3, '>', '>', '='
    .byte   3, '.', '.', '.'
    .byte   2, ':', ':', 0
    .byte   2, '-', '>', 0
    .byte   2, '<', '<', 0
    .byte   2, '>', '>', 0
    .byte   2, '&', '&', 0
    .byte   2, '|', '|', 0
    .byte   2, '=', '=', 0
    .byte   2, '!', '=', 0
    .byte   2, '<', '=', 0
    .byte   2, '>', '=', 0
    .byte   2, '+', '=', 0
    .byte   2, '-', '=', 0
    .byte   2, '*', '=', 0
    .byte   2, '/', '=', 0
    .byte   2, '%', '=', 0
    .byte   2, '&', '=', 0
    .byte   2, '|', '=', 0
    .byte   2, '^', '=', 0
    .byte   1, '(', 0, 0
    .byte   1, ')', 0, 0
    .byte   1, '{', 0, 0
    .byte   1, '}', 0, 0
    .byte   1, '[', 0, 0
    .byte   1, ']', 0, 0
    .byte   1, ',', 0, 0
    .byte   1, ';', 0, 0
    .byte   1, '.', 0, 0
    .byte   1, ':', 0, 0
    .byte   1, '+', 0, 0
    .byte   1, '-', 0, 0
    .byte   1, '*', 0, 0
    .byte   1, '/', 0, 0
    .byte   1, '%', 0, 0
    .byte   1, '&', 0, 0
    .byte   1, '|', 0, 0
    .byte   1, '^', 0, 0
    .byte   1, '~', 0, 0
    .byte   1, '!', 0, 0
    .byte   1, '<', 0, 0
    .byte   1, '>', 0, 0
    .byte   1, '=', 0, 0
    .byte   0, 0, 0, 0

# What may come after a \ (besides x and two hex digits).
escapes:
    .asciz  "ntr0\\\"'"

# The kinds of token, as --tokens names them.
k_ident:
    .asciz  "ident"
k_number:
    .asciz  "number"
k_string:
    .asciz  "string"
k_char:
    .asciz  "char"
k_punct:
    .asciz  "punct"
k_param:
    .asciz  "param"

# The messages.  \1 is where a byte goes.
m_error:
    .asciz  ": error: "
m_character:
    .asciz  "unexpected character '\1'"
m_string:
    .asciz  "unterminated string"
m_char:
    .asciz  "unterminated character"
m_comment:
    .asciz  "unterminated comment"
m_escape:
    .asciz  "unknown escape '\\\1'"
m_escape_hex:
    .asciz  "expected two hex digits after '\\x'"
m_char_size:
    .asciz  "a character literal is one byte"
m_hex:
    .asciz  "expected hex digits after '0x'"
m_binary:
    .asciz  "expected binary digits after '0b'"
m_binary_digit:
    .asciz  "invalid digit '\1' in a binary number"
m_dollar:
    .asciz  "expected a name after '$'"
m_marker:
    .asciz  "famfile: the line before the file is not as tools/famc writes it"
    .balign 4, 0
#fam ;

#fam use base::*;
