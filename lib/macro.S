# fam:  ( C: -- )   COMPILE-TIME: the macro core.  It reads a .fam file, the
#        macro language of doc/macro-core.md, where the fam core would read
#        low-level fam; expands its macros; and gives the fam core what the
#        file has become, as low-level fam, to compile.
#
#        tools/famc puts a line before a .fam file in the input:
#            fam: M LENGTH NAME
#        M is one letter, what to do with the file; LENGTH is how many
#        bytes it has, in decimal; NAME is the file's name, for messages,
#        and is the rest of the line.  The file's LENGTH bytes come after
#        the line's end.  M is one of
#            c   compile: read the file, and leave what it has become for
#                the fam core to read next, before what comes after the
#                file in the input
#            e   expand: write what the file has become, and end the
#                compiler with exit code 0 (`tools/famc --expand`)
#            t   tokens: write the file's tokens, one a line, as
#                LINE:COLUMN KIND TEXT, and end the compiler with exit
#                code 0 (`tools/famc --tokens`).  KIND is ident, number,
#                string, char, punct or param.
#
#        What a file becomes: each macro call is replaced by the macro's
#        body with the arguments in it, and that is read again, until no
#        macro call is left.  Then a name is a word of fam, a number is
#        that number as fam writes it (in hex), and `{` `}` `;` are
#        nothing.  For c, a name NAME is written as
#            fam: i ADDRESS NAME
#        ADDRESS being where the name is in the input (8 hex digits): this
#        word again, which, when the fam core comes to it, sees that NAME
#        is defined -- by then, whatever the file defines before it is --
#        and leaves NAME for the fam core to read.
#
#        What is wrong in a file is reported, the first thing only, as
#            NAME:LINE:COLUMN: error: MESSAGE
#        and ends the compiler with exit code 1.  Lines and columns count
#        from 1, and a column is a byte.  The place is where what is wrong
#        is written: in a macro's body, or in a call's argument, if it is
#        there.
#
#        Memory.  The macro core keeps what it knows in the library's heap
#        (gp, which the fam core leaves to its library): on its first call
#        it takes the heap's start for itself --
#            1 KiB     its return-id stack (below)
#            1 KiB     its variables, and the files it has read (64 at most)
#            1 MiB     the macros
#            256 KiB   the expansion stack: what is being read, innermost
#                      last (a file, a macro's body, an argument), and the
#                      arguments of each macro call being expanded
#        -- and so must be the first to use that heap.  After that, what
#        each file becomes is written at gp, and stays there.
#
#        Registers.  An :I word; it clobbers t0-t6 and a0-a7.
#            a7 = its variables (S_...)      a6 = its return-id stack
#            a5 = what is being read (a frame, F_...)
#            a3 = the next byte to read      a4 = where what is read ends
#            a2 = where the token began      a0 = the token's kind
#        It uses sp, the compile-time data stack, for the brackets that are
#        open, and leaves it as it was.
#
#        There is no jalr here, as nowhere in fam.  A piece of code that is
#        come back from is gone to with CALL, which pushes a number for the
#        place on the return-id stack, and comes back with RET, which goes
#        to `dispatch`: that pops the number and jumps to its place.  (As
#        in src/fam.S.)  CALL and RET use t5 and t6.
#
#        This is written in lib/macro.S; tools/s2fam1.py makes
#        lib/macro.fam1 from it.

.altmacro

# The library's heap, from the name table's base (s7): STACK_TOP and
# LIB_HEAP of src/fam.S.
.equ    LIB_START, 0x710000
.equ    LIB_END,   0x1710000

.equ    RSTACK,     0x400               # the return-id stack, below the variables
.equ    MAGIC,      0x4D4D4146          # "FAMM": the variables are set up

# The variables, from a7.
.equ    S_MAGIC,     0
.equ    S_NFILES,    4                  # how many files are in S_FILES
.equ    S_MACROS,    8                  # the macro defined last (they are a list)
.equ    S_ARENA,     12                 # where the next macro goes
.equ    S_ARENA_END, 16
.equ    S_XBASE,     20                 # the expansion stack: its start,
.equ    S_XFREE,     24                 # its first free byte,
.equ    S_XEND,      28                 # and its end
.equ    S_OUT,       32                 # where what the file becomes starts
.equ    S_MODE,      36                 # the M of the line before the file
.equ    S_BRACE,     40                 # sp when no brace of the file is open
.equ    S_FSTART,    44                 # the file's first byte
.equ    S_M,         48                 # the macro being called or defined
.equ    S_CALLPOS,   52                 # where the call or definition begins
# for a message:
.equ    S_T0,        56                 # \2: the text from here
.equ    S_T1,        60                 #     to here
.equ    S_N1,        64                 # \3: a number
.equ    S_N2,        68                 # \4: a number
.equ    S_POS2,      72                 # \5: a place, written LINE:COLUMN
.equ    S_BYTE,      76                 # \1: a byte
# to keep things in across a CALL:
.equ    S_V1,        80
.equ    S_V2,        84
.equ    S_V3,        88
.equ    S_V4,        92
.equ    S_V5,        96
.equ    S_V6,        100
.equ    S_E1,        104                # (error's own)
.equ    S_E2,        108
.equ    S_E3,        112
.equ    S_E4,        116                # (print_pos's own)
# for a call's arguments (see call):
.equ    S_REC,       120                # the call they are put in
.equ    S_SKIP,      124                # 1: they are only gone past
.equ    S_CNT,       128                # how many there are so far
.equ    S_PEND,      132                # where a last argument that is a call starts
.equ    S_TERM,      136                # what ends the list: ) or {
.equ    S_OPEN,      140                # the list's (
.equ    S_BASE,      144                # sp when no bracket inside is open
.equ    S_SAVE,      148                # a3 before a token that may not be read
.equ    S_ASTART,    152                # this argument: where it starts,
.equ    S_AEND,      156                #   where it ends,
.equ    S_ATOKS,     160                #   how many tokens it has,
.equ    S_AFIRST,    164                #   and its first token, if that is a $x
.equ    S_COMMA,     168                # 1 once the list has had a comma
.equ    S_PARAM,     172                # the block parameter being looked for
.equ    S_KW0,       176                # the word before a block: from here
.equ    S_KW1,       180                #   to here (in define: its length)
.equ    S_OUTPOS,    184                # where the call being read begins
.equ    S_FILES,     256                # the files: name, first byte, end
.equ    MAX_FILES,   64
.equ    S_ARENA_BASE, 0x400
.equ    ARENA_SIZE,  0x100000
.equ    X_SIZE,      0x40000
.equ    STATE_SIZE,  0x400 + ARENA_SIZE + X_SIZE

# A frame of the expansion stack: something being read.
.equ    F_PREV,      0                  # the frame it was come to from (0: the file)
.equ    F_BASE,      4                  # the stack's first free byte before it
.equ    F_CUR,       8                  # where reading it has got to (when not in a3)
.equ    F_END,       12
.equ    F_ENV,       16                 # the call whose parameters its $names are
.equ    F_REP,       20                 # for a $x...{ } block: the block's start,
.equ    F_REPENV,    24                 # the call whose arguments it is for each of,
.equ    F_REPI,      28                 # and which of them is next
.equ    F_SIZE,      32

# A call, on the expansion stack before the frame of its macro's body.
.equ    R_MACRO,     0
.equ    R_NARGS,     4
.equ    R_ARGS,      8                  # the arguments, 16 bytes each:
.equ    A_START,     0                  #   where it starts,
.equ    A_END,       4                  #   where it ends,
.equ    A_ENV,       8                  #   and the call that its $names are of
.equ    A_SIZE,      16

# A macro.
.equ    M_NEXT,      0
.equ    M_NAME,      4
.equ    M_LEN,       8
.equ    M_NPARAMS,   12
.equ    M_VAR,       16                 # 1 if the last parameter has ...
.equ    M_BODY,      20
.equ    M_BODYEND,   24
.equ    M_NBLOCKS,   28                 # how many block parameters, which are the last
.equ    M_PARAMS,    32                 # the parameters, 16 bytes each:
.equ    P_NAME,      0                  #   its name,
.equ    P_LEN,       4                  #   and how long that is;
.equ    P_KW,        8                  #   for a block parameter, the word before
.equ    P_KWLEN,     12                 #   it, and how long that is (0: none)
.equ    P_SIZE,      16

# The kinds of token.
.equ    K_END,       0
.equ    K_IDENT,     1
.equ    K_NUMBER,    2
.equ    K_STRING,    3
.equ    K_CHAR,      4
.equ    K_PUNCT,     5
.equ    K_PARAM,     6

# CALL target -- go to target, to come back here at its RET.
.set    N_CALLS, 0
.macro EMIT_CALL id, target
    addi    a6, a6, -4
    addi    t6, a7, -RSTACK
    bltu    a6, t6, fatal_internal      # too many CALLs deep
    li      t6, \id
    sw      t6, 0(a6)
    j       \target
Lret_\id:
.endm
.macro CALL target
    EMIT_CALL %N_CALLS, \target
    .set    N_CALLS, N_CALLS + 1
.endm
.macro RET
    j       dispatch
.endm

# BST lo, hi -- jump to the place of the CALL whose number is in t6, which
# is from lo to hi: a search, halving.
.macro BST lo, hi
    .if \lo > \hi
        j       fatal_internal
    .else
        .if \lo == \hi
            j   Lret_\lo
        .else
            BST_NODE %((\lo + \hi) / 2), \lo, \hi
        .endif
    .endif
.endm
.macro BST_NODE mid, lo, hi
    li      t5, \mid
    beq     t6, t5, Lret_\mid
    blt     t6, t5, Lleft_\mid
    BST     %(\mid + 1), \hi
Lleft_\mid:
    BST     \lo, %(\mid - 1)
.endm

# LA reg, label -- reg = the address of label, wherever this code is.
.macro LA reg, label
_la\@:
    .equ    _la_off\@, (\label - _la\@)
    auipc   \reg, %hi(_la_off\@)
    addi    \reg, \reg, %lo(_la_off\@)
.endm

# PUTC reg -- write the byte in reg to the UART.  Clobbers t3, t4.
.macro PUTC reg
    lui     t4, 0x10000                 # UART base 0x10000000
_pc\@:
    lbu     t3, 5(t4)                   # LSR
    andi    t3, t3, 0x20                # THR-empty bit
    beqz    t3, _pc\@
    sb      \reg, 0(t4)
.endm

# OUT reg -- the byte in reg is the next of what the file becomes.
.macro OUT reg
    sb      \reg, 0(gp)
    addi    gp, gp, 1
.endm

# CHECK_OUT -- stop if the heap has not 64 bytes left.  Clobbers t0.
.macro CHECK_OUT
    li      t0, LIB_END - 64
    add     t0, s7, t0
    bltu    t0, gp, fatal_memory
.endm

# ERROR message, where -- report the message, at the byte the register
# `where` points to, and stop.  In the message a byte of value 1 is replaced
# by the byte in t1, and 2 to 5 by what is in S_T0 to S_POS2.
.macro ERROR message, where
    mv      t2, \where
    LA      t0, \message
    j       error
.endm

# ERROR_TOKEN message -- the same, at the token [a2, a3), which is the text
# for the message too.
.macro ERROR_TOKEN message
    sw      a2, S_T0(a7)
    sw      a3, S_T1(a7)
    ERROR   \message, a2
.endm

# FATAL message -- write the message, and stop: for what is not about any
# place in a file.
.macro FATAL message
    LA      a1, \message
    j       fatal
.endm

# NOT_PUNCT byte, no -- go to `no` unless the token is the punctuator that
# is that one byte.  Clobbers t0, t1; t0 is the token's first byte after.
.macro NOT_PUNCT byte, no
    li      t0, K_PUNCT
    bne     a0, t0, \no
    sub     t0, a3, a2
    li      t1, 1
    bne     t0, t1, \no
    lbu     t0, 0(a2)
    li      t1, \byte
    bne     t0, t1, \no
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

#fam :I fam:
entry:
    li      t0, LIB_START + RSTACK
    add     a7, s7, t0                  # the variables are always here
    mv      a6, a7                      # no CALL yet
    lw      t0, S_MAGIC(a7)
    li      t1, MAGIC
    beq     t0, t1, ready
# The first time: take the heap's start, which must not have been taken.
    li      t0, LIB_START
    add     t0, s7, t0
    bne     gp, t0, fatal_first
    li      t1, RSTACK + STATE_SIZE
    add     gp, gp, t1
    li      t1, MAGIC
    sw      t1, S_MAGIC(a7)
    sw      zero, S_NFILES(a7)
    sw      zero, S_MACROS(a7)
    li      t0, S_ARENA_BASE
    add     t0, a7, t0
    sw      t0, S_ARENA(a7)
    li      t1, ARENA_SIZE
    add     t0, t0, t1
    sw      t0, S_ARENA_END(a7)
    sw      t0, S_XBASE(a7)
    li      t1, X_SIZE
    add     t0, t0, t1
    sw      t0, S_XEND(a7)
ready:
    addi    t0, s1, 3
    bgeu    t0, s2, bad_marker
    lbu     t0, 1(s1)                   # the M
    sw      t0, S_MODE(a7)
    li      t1, 'i'
    beq     t0, t1, name_check
    li      t1, 'c'
    beq     t0, t1, marker
    li      t1, 'e'
    beq     t0, t1, marker
    li      t1, 't'
    bne     t0, t1, bad_marker

# The rest of the line: " M LENGTH NAME" and its LF.
marker:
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
    addi    a2, a3, 1                   # the name, after the space
    mv      a3, a2
name_end:
    bgeu    a3, s2, bad_marker
    lbu     t0, 0(a3)
    addi    a3, a3, 1
    li      t1, '\n'
    bne     t0, t1, name_end
    add     a4, a3, a4                  # the file is from a3 to a4,
    bltu    s2, a4, bad_marker          # which the input must have
    sw      a3, S_FSTART(a7)
    lw      t0, S_NFILES(a7)            # one more file
    li      t1, MAX_FILES
    bgeu    t0, t1, fatal_files
    slli    t1, t0, 3
    slli    t2, t0, 2
    add     t1, t1, t2                  # 12 bytes for each
    add     t1, a7, t1
    sw      a2, S_FILES(t1)
    sw      a3, S_FILES+4(t1)
    sw      a4, S_FILES+8(t1)
    addi    t0, t0, 1
    sw      t0, S_NFILES(a7)
    lw      t0, S_MODE(a7)
    li      t1, 't'
    bne     t0, t1, compile

# tokens: write each token of the file, as "LINE:COLUMN KIND TEXT".
tokens:
    CALL    lex
    beqz    a0, exit_ok
    sw      a0, S_V1(a7)
    mv      t2, a2
    lw      t0, S_FSTART(a7)
    CALL    print_pos
    li      t0, ' '
    PUTC    t0
    lw      t0, S_V1(a7)
    LA      a1, k_ident
    li      t1, K_IDENT
    beq     t0, t1, tokens_kind
    LA      a1, k_number
    li      t1, K_NUMBER
    beq     t0, t1, tokens_kind
    LA      a1, k_string
    li      t1, K_STRING
    beq     t0, t1, tokens_kind
    LA      a1, k_char
    li      t1, K_CHAR
    beq     t0, t1, tokens_kind
    LA      a1, k_punct
    li      t1, K_PUNCT
    beq     t0, t1, tokens_kind
    LA      a1, k_param
tokens_kind:
    CALL    puts
    li      t0, ' '
    PUTC    t0
    mv      a1, a2
    mv      t1, a3
    CALL    put_span
    li      t0, '\n'
    PUTC    t0
    j       tokens

# name_check: "fam: i ADDRESS NAME".  NAME is to be a word of fam now; it is
# left for the fam core to read.
name_check:
    addi    t0, s1, 12
    bgeu    t0, s2, bad_marker
    addi    t0, s1, 3
    li      t1, 8
    li      t2, 0                       # the address, a hex digit at a time
name_check_digit:
    lbu     t3, 0(t0)
    addi    t3, t3, -'0'
    li      t4, 10
    bltu    t3, t4, name_check_09
    addi    t3, t3, -7                  # A-F
name_check_09:
    slli    t2, t2, 4
    or      t2, t2, t3
    addi    t0, t0, 1
    addi    t1, t1, -1
    bnez    t1, name_check_digit
    sw      t2, S_V3(a7)
    addi    s1, s1, 11                  # the fam core reads on from the name
    addi    t0, s1, 1
    mv      t1, t0
name_check_end:
    bgeu    t1, s2, name_check_have
    lbu     t3, 0(t1)
    li      t4, ' ' + 1
    bltu    t3, t4, name_check_have     # whitespace
    addi    t1, t1, 1
    j       name_check_end
name_check_have:
    sw      t0, S_T0(a7)
    sw      t1, S_T1(a7)
    sub     t1, t1, t0
    CALL    fam_defined
    bnez    a0, done
    lw      t2, S_V3(a7)
    ERROR   m_undefined, t2

# compile: read the file [a3, a4), and write what it becomes at gp.
compile:
    lw      t4, S_XBASE(a7)             # the first frame: the file
    sw      zero, F_PREV(t4)
    sw      t4, F_BASE(t4)
    sw      a3, F_CUR(t4)
    sw      a4, F_END(t4)
    sw      zero, F_ENV(t4)
    sw      zero, F_REP(t4)
    addi    t0, t4, F_SIZE
    sw      t0, S_XFREE(a7)
    mv      a5, t4
    sw      sp, S_BRACE(a7)
    sw      gp, S_OUT(a7)

# main: the next token of what is being read, and what to do about it.
main:
    CALL    token
    beqz    a0, file_end
    li      t0, K_IDENT
    beq     a0, t0, main_ident
    li      t0, K_NUMBER
    beq     a0, t0, main_number
    li      t0, K_PARAM
    beq     a0, t0, main_param
    li      t0, K_PUNCT
    beq     a0, t0, main_punct
no_meaning:
    ERROR_TOKEN m_meaning

# A name: `macro` or `use` (in a file, not in what a macro became); a
# macro, to call; or a word of fam.
main_ident:
    lw      t0, F_PREV(a5)
    bnez    t0, main_name
    LA      t2, s_macro
    CALL    is_word
    bnez    a0, define
    LA      t2, s_use
    CALL    is_word
    bnez    a0, use
main_name:
    CALL    find_macro
    bnez    a1, call
    sub     t0, a3, a2
    li      t1, 8
    bltu    t1, t0, undefined           # longer than a word of fam can be
    CHECK_OUT
    lw      t0, S_MODE(a7)
    li      t1, 'e'
    beq     t0, t1, main_name_text
    LA      t1, s_check                 # "fam: i "
main_name_check:
    lbu     t0, 0(t1)
    beqz    t0, main_name_address
    OUT     t0
    addi    t1, t1, 1
    j       main_name_check
main_name_address:
    mv      t0, a2                      # where the name is, as 8 hex digits
    li      t1, 8
main_name_digit:
    srli    t2, t0, 28
    slli    t0, t0, 4
    li      t3, 10
    bltu    t2, t3, main_name_09
    addi    t2, t2, 7                   # A-F
main_name_09:
    addi    t2, t2, '0'
    OUT     t2
    addi    t1, t1, -1
    bnez    t1, main_name_digit
    li      t0, ' '
    OUT     t0
main_name_text:
    mv      t0, a2
main_name_byte:
    lbu     t1, 0(t0)
    OUT     t1
    addi    t0, t0, 1
    bne     t0, a3, main_name_byte
    li      t0, '\n'
    OUT     t0
    j       main
undefined:
    ERROR_TOKEN m_undefined

# A number: its value, as fam writes numbers (in hex, the letters capital).
# a1 = the value so far, t0 = the next byte of the token.
main_number:
    mv      t0, a2
    li      a1, 0
    lbu     t1, 0(t0)
    li      t2, '0'
    bne     t1, t2, number_decimal
    addi    t2, t0, 1
    bgeu    t2, a3, number_decimal      # 0 alone
    lbu     t1, 1(t0)
    li      t2, 'x'
    beq     t1, t2, number_hex
    li      t2, 'b'
    beq     t1, t2, number_binary
number_decimal:
    bgeu    t0, a3, number_out
    lbu     t1, 0(t0)
    addi    t0, t0, 1
    li      t2, '_'
    beq     t1, t2, number_decimal
    addi    t1, t1, -'0'
    li      t2, 10
    bgeu    t1, t2, no_meaning          # a suffix: nothing here knows any
    li      t2, 429496729               # ten times more than this is too much,
    bltu    t2, a1, number_large
    bne     a1, t2, number_decimal_add
    li      t3, 6                       # and ten times this and 6 is
    bgeu    t1, t3, number_large
number_decimal_add:
    slli    t2, a1, 3
    slli    a1, a1, 1
    add     a1, a1, t2
    add     a1, a1, t1
    j       number_decimal
number_hex:
    addi    t0, t0, 2
number_hex_next:
    bgeu    t0, a3, number_out
    lbu     t1, 0(t0)
    addi    t0, t0, 1
    li      t2, '_'
    beq     t1, t2, number_hex_next
    addi    t3, t1, -'0'
    li      t2, 10
    bltu    t3, t2, number_hex_add
    ori     t3, t1, 0x20
    addi    t3, t3, -'a'
    li      t2, 6
    bgeu    t3, t2, no_meaning          # a suffix
    addi    t3, t3, 10
number_hex_add:
    srli    t2, a1, 28
    bnez    t2, number_large
    slli    a1, a1, 4
    or      a1, a1, t3
    j       number_hex_next
number_binary:
    addi    t0, t0, 2
number_binary_next:
    bgeu    t0, a3, number_out
    lbu     t1, 0(t0)
    addi    t0, t0, 1
    li      t2, '_'
    beq     t1, t2, number_binary_next
    addi    t1, t1, -'0'
    li      t2, 2
    bgeu    t1, t2, no_meaning          # a suffix
    bltz    a1, number_large
    slli    a1, a1, 1
    or      a1, a1, t1
    j       number_binary_next
number_large:
    ERROR_TOKEN m_fit
number_out:
    CHECK_OUT
    li      t1, 8                       # 8 hex digits, less the zeros before
    li      t2, 0                       # t2 = 0 until a digit is written
number_digit:
    srli    t0, a1, 28
    slli    a1, a1, 4
    addi    t1, t1, -1
    or      t2, t2, t0
    seqz    t3, t1
    or      t3, t3, t2                  # (the last digit always)
    beqz    t3, number_digit
    li      t3, 10
    bltu    t0, t3, number_09
    addi    t0, t0, 7                   # A-F
number_09:
    addi    t0, t0, '0'
    OUT     t0
    bnez    t1, number_digit
    li      t0, ' '
    OUT     t0
    j       main

# A punctuator.  ; { } are nothing -- but the braces of a file must pair
# up (those of a macro's body and of an argument already do).  Nothing else
# has a meaning.
main_punct:
    sub     t0, a3, a2
    li      t1, 1
    bne     t0, t1, no_meaning
    lbu     t0, 0(a2)
    li      t1, ';'
    beq     t0, t1, main_semicolon
    li      t1, '{'
    beq     t0, t1, main_open
    li      t1, ')'
    beq     t0, t1, unmatched
    li      t1, ']'
    beq     t0, t1, unmatched
    li      t1, '}'
    bne     t0, t1, no_meaning
    lw      t0, F_PREV(a5)
    bnez    t0, main
    lw      t0, S_BRACE(a7)
    beq     sp, t0, unmatched
    addi    sp, sp, 4
    j       main
main_open:
    lw      t0, F_PREV(a5)
    bnez    t0, main
    addi    sp, sp, -4
    bltu    sp, s9, fatal_brackets
    sw      a2, 0(sp)
    j       main
main_semicolon:
    CHECK_OUT
    li      t0, '\n'
    OUT     t0
    j       main
unmatched:
    ERROR_TOKEN m_unmatched

# A parameter, $x: read the argument that is its, next.  If `...` and a
# block come after it, read the block once for each argument that is left.
main_param:
    lw      t0, F_ENV(a5)
    beqz    t0, param_outside
    sw      t0, S_V1(a7)                # the call
    lw      a1, R_MACRO(t0)
    addi    t0, a2, 1
    sub     t1, a3, t0
    CALL    find_param
    bltz    a0, param_unknown
    sw      a0, S_V2(a7)                # which parameter
    sw      a2, S_V3(a7)
    sw      a3, S_V4(a7)
    CALL    lex                         # is `...` next?
    li      t0, K_PUNCT
    bne     a0, t0, param_plain
    sub     t0, a3, a2
    li      t1, 3
    bne     t0, t1, param_plain
    lbu     t0, 0(a2)
    li      t1, '.'
    beq     t0, t1, repeat
param_plain:
    lw      a2, S_V3(a7)                # no: that token is not read yet
    lw      a3, S_V4(a7)
    lw      t3, S_V1(a7)
    lw      a0, S_V2(a7)
    lw      t4, R_MACRO(t3)
    lw      t0, M_VAR(t4)
    lw      t1, M_NPARAMS(t4)
    addi    t1, t1, -1
    beqz    t0, param_one
    bne     a0, t1, param_one
# the parameter with ...: the arguments that are left, one after another
    lw      t2, R_NARGS(t3)
    bgeu    t1, t2, main                # none
    addi    t0, t1, 1
    beq     t0, t2, param_one           # one: it is read as any argument is
    sw      a2, S_V3(a7)                # more: as $x...{ $x } would be, the
    mv      a2, a3                      # block being this very $x
    j       repeat_block
param_one:
    slli    t0, a0, 4
    add     t0, t3, t0
    lw      t2, R_ARGS+A_ENV(t0)        # its $names are of where it was written
    lw      t1, R_ARGS+A_END(t0)
    lw      t0, R_ARGS+A_START(t0)
    beq     t0, t1, main                # nothing in it
    lw      t5, M_NAME(t4)              # (the macro's name, should there be no room)
    sw      t5, S_T0(a7)
    lw      t6, M_LEN(t4)
    add     t5, t5, t6
    sw      t5, S_T1(a7)
    lw      t3, S_XFREE(a7)
    CALL    push_frame
    j       main
param_outside:
    ERROR_TOKEN m_param_outside
param_unknown:
    ERROR_TOKEN m_param_unknown

# repeat: $x...{ block }, and a3 is past the `...`.
repeat:
    CALL    lex                         # the {
    sw      a3, S_V3(a7)                # the block starts after it
    li      t0, 1
    sw      t0, S_V4(a7)                # how many { are open
repeat_scan:
    CALL    lex
    li      t0, K_PUNCT
    bne     a0, t0, repeat_scan
    sub     t0, a3, a2
    li      t1, 1
    bne     t0, t1, repeat_scan
    lbu     t0, 0(a2)
    li      t1, '{'
    bne     t0, t1, repeat_close
    lw      t0, S_V4(a7)
    addi    t0, t0, 1
    sw      t0, S_V4(a7)
    j       repeat_scan
repeat_close:
    li      t1, '}'
    bne     t0, t1, repeat_scan
    lw      t0, S_V4(a7)
    addi    t0, t0, -1
    sw      t0, S_V4(a7)
    bnez    t0, repeat_scan
# The block is [S_V3, a2), and reading goes on at a3 after it.  A new call
# is made for it, as the old one but with one argument for the parameter
# with ...: the first of those left, to begin with.
repeat_block:
    lw      t0, S_V1(a7)                # the call
    lw      t4, R_MACRO(t0)
    lw      t1, M_NPARAMS(t4)           # t1 = how many arguments the new one has
    lw      t2, R_NARGS(t0)
    bltu    t2, t1, main                # none is left: the block is not read
    lw      t2, M_NAME(t4)
    sw      t2, S_T0(a7)
    lw      t3, M_LEN(t4)
    add     t2, t2, t3
    sw      t2, S_T1(a7)
    lw      t3, S_XFREE(a7)             # t3 = the new call
    slli    t1, t1, 4                   # its arguments: so many bytes
    addi    t2, t1, R_ARGS + F_SIZE
    add     t2, t3, t2
    lw      t5, S_XEND(a7)
    bltu    t5, t2, too_deep
    sw      t4, R_MACRO(t3)
    srli    t5, t1, 4
    sw      t5, R_NARGS(t3)
    li      t2, 0
repeat_copy:
    add     t5, t0, t2
    lw      t6, R_ARGS(t5)
    add     t5, t3, t2
    sw      t6, R_ARGS(t5)
    addi    t2, t2, 4
    bne     t2, t1, repeat_copy
    add     t2, t3, t1
    addi    t2, t2, R_ARGS
    sw      t2, S_XFREE(a7)
    sw      t0, S_V2(a7)
    lw      t0, S_V3(a7)
    mv      t1, a2
    mv      t2, t3
    CALL    push_frame
    lw      t0, S_V3(a7)
    sw      t0, F_REP(a5)
    lw      t0, S_V2(a7)
    sw      t0, F_REPENV(a5)
    li      t0, 1
    sw      t0, F_REPI(a5)
    j       main

# call: a1 = a macro, and [a2, a3) is its name: read its arguments, and
# then its body.  The arguments can be written three ways:
#     name(a, b, { block })       all in the parentheses
#     name(a, b) { block }        the blocks after them
#     name a, b { block }         and no parentheses at all
# the last two only for a macro that has block parameters.  A block
# parameter that has a word before it -- `else {otherwise}` -- is given by
# that word and the block; or is left out, and then has nothing in it, as
# have the block parameters after it.  And where the last parameter is
# such a one, a call of a macro may stand for the block: `else if ...`.
# That call is not read as a call here, only gone past, to find where it
# ends: `shape` is done again for it, S_SKIP set, and what it is gone past
# becomes the one argument (S_PEND is where it starts).
call:
    sw      a1, S_M(a7)
    sw      a2, S_CALLPOS(a7)
    sw      a2, S_OUTPOS(a7)
    sw      a2, S_T0(a7)                # (its name, for any message)
    sw      a3, S_T1(a7)
    sw      zero, S_SKIP(a7)
    sw      zero, S_PEND(a7)
    lw      t3, S_XFREE(a7)             # the call goes here
    addi    t0, t3, R_ARGS + A_SIZE + F_SIZE
    lw      t1, S_XEND(a7)
    bltu    t1, t0, too_deep
    sw      t3, S_REC(a7)
    sw      a1, R_MACRO(t3)
    sw      zero, R_NARGS(t3)
# shape: the arguments of a call of the macro S_M, a3 being past its name.
shape:
    sw      zero, S_CNT(a7)
    sw      a3, S_SAVE(a7)
    CALL    lex
    NOT_PUNCT 0x28, shape_bare
    li      t0, ')'
    sw      t0, S_TERM(a7)              # the list ends at the )
    sw      a2, S_OPEN(a7)
    j       list
shape_bare:
    lw      t0, S_M(a7)
    lw      t0, M_NBLOCKS(t0)
    beqz    t0, call_no_paren
    lw      a3, S_SAVE(a7)              # that token is not read yet
    li      t0, '{'
    sw      t0, S_TERM(a7)              # the list ends before the first {
# list: the arguments that have commas between them.
list:
    sw      sp, S_BASE(a7)              # sp when no bracket inside is open
    sw      zero, S_ASTART(a7)          # where this argument starts: nowhere yet
    sw      zero, S_COMMA(a7)           # 1 once there has been a comma
    sw      zero, S_ATOKS(a7)           # how many tokens this argument has
list_token:
    sw      a3, S_SAVE(a7)
    CALL    lex
    beqz    a0, list_ended
    li      t0, K_PUNCT
    bne     a0, t0, list_content
    sub     t0, a3, a2
    li      t1, 1
    bne     t0, t1, list_content
    lbu     t0, 0(a2)
    li      t1, '{'
    bne     t0, t1, list_bracket
    lw      t1, S_BASE(a7)
    bne     sp, t1, list_open
    lw      t1, S_TERM(a7)
    li      t2, '{'
    bne     t1, t2, list_open
    lw      a3, S_SAVE(a7)              # the { that ends the list: it is a
    lw      t0, S_ASTART(a7)            # block's, and not read yet
    lw      t1, S_COMMA(a7)
    or      t0, t0, t1
    beqz    t0, trailing                # nothing before it
    CALL    add_arg
    j       trailing
list_bracket:
    li      t1, '('
    beq     t0, t1, list_open
    li      t1, '['
    beq     t0, t1, list_open
    li      t1, ')'
    beq     t0, t1, list_close
    li      t1, ']'
    beq     t0, t1, list_close
    li      t1, '}'
    beq     t0, t1, list_close
    li      t1, ','
    bne     t0, t1, list_content
    lw      t1, S_BASE(a7)
    bne     sp, t1, list_content        # a comma inside brackets
    CALL    add_arg
    li      t0, 1
    sw      t0, S_COMMA(a7)
    sw      zero, S_ASTART(a7)
    sw      zero, S_ATOKS(a7)
    j       list_token
list_open:
    addi    sp, sp, -4
    bltu    sp, s9, fatal_brackets
    sw      a2, 0(sp)
    j       list_content
list_close:
    lw      t1, S_BASE(a7)
    beq     sp, t1, list_end            # nothing inside is open
    lw      t2, 0(sp)                   # it must close the last one opened
    lbu     t3, 0(t2)
    addi    t3, t3, 1                   # ( and )
    li      t4, ')'
    beq     t3, t4, list_close_which
    addi    t3, t3, 1                   # [ and ], { and }
list_close_which:
    beq     t0, t3, list_closed
    mv      t0, t2
    mv      a1, a2
    j       unclosed
list_closed:
    addi    sp, sp, 4
list_content:
    lw      t0, S_ASTART(a7)
    bnez    t0, list_content_end
    sw      a2, S_ASTART(a7)            # the argument's first token:
    sw      zero, S_AFIRST(a7)
    li      t0, K_PARAM
    bne     a0, t0, list_content_end
    sw      a2, S_AFIRST(a7)            # a $x (see add_arg)
list_content_end:
    sw      a3, S_AEND(a7)
    lw      t0, S_ATOKS(a7)
    addi    t0, t0, 1
    sw      t0, S_ATOKS(a7)
    j       list_token
list_end:
    lw      t1, S_TERM(a7)
    li      t2, ')'
    bne     t1, t2, block_missing       # no parentheses, and no { come to
    beq     t0, t2, list_end_paren
    lw      t0, S_OPEN(a7)              # a ] or } where the ) should be
    mv      a1, a2
    j       unclosed
list_end_paren:
    lw      t0, S_ASTART(a7)            # the last argument -- unless there was
    lw      t1, S_COMMA(a7)             # nothing at all between the ( and )
    or      t0, t0, t1
    beqz    t0, trailing
    CALL    add_arg
    j       trailing
list_ended:
    lw      t1, S_TERM(a7)
    li      t2, ')'
    bne     t1, t2, block_missing
    lw      t0, S_OPEN(a7)              # the (, or what is open inside
    lw      t1, S_BASE(a7)
    beq     sp, t1, list_ended_at
    lw      t0, 0(sp)
list_ended_at:
    mv      a1, a3
    j       unclosed

# trailing: the blocks after the list, for the block parameters that have
# no argument yet.
trailing:
    lw      t4, S_M(a7)
    lw      t0, S_CNT(a7)
    lw      t1, M_NPARAMS(t4)
    bgeu    t0, t1, shape_end           # every parameter has its argument
    lw      t2, M_NBLOCKS(t4)
    sub     t2, t1, t2
    bltu    t0, t2, shape_end           # the next is not a block parameter
    slli    t3, t0, 4
    add     t3, t4, t3
    sw      t3, S_PARAM(a7)
    sw      a3, S_SAVE(a7)
    CALL    lex
    lw      t3, S_PARAM(a7)
    lw      t0, M_PARAMS+P_KWLEN(t3)
    beqz    t0, trailing_block          # no word before it: its { is to be here
    li      t1, K_IDENT
    bne     a0, t1, trailing_none
    sub     t1, a3, a2
    bne     t1, t0, trailing_none
    lw      t2, M_PARAMS+P_KW(t3)
    li      t1, 0
trailing_word:
    add     t5, t2, t1
    lbu     t5, 0(t5)
    add     t6, a2, t1
    lbu     t6, 0(t6)
    bne     t5, t6, trailing_none
    addi    t1, t1, 1
    bne     t1, t0, trailing_word
    sw      a2, S_KW0(a7)               # the word: a block is next,
    sw      a3, S_KW1(a7)
    CALL    lex
    NOT_PUNCT 0x7B, trailing_chain
    j       block
trailing_none:
    lw      a3, S_SAVE(a7)              # not the word: this block is left out,
    sw      zero, S_ASTART(a7)          # and has nothing in it
    sw      zero, S_ATOKS(a7)
    mv      a2, a3
    CALL    add_arg
    j       trailing
trailing_block:
    NOT_PUNCT 0x7B, block_missing
# block: a2 is at a {: to the } that closes it is one argument.
block:
    sw      a2, S_ASTART(a7)
    sw      sp, S_BASE(a7)
block_push:
    addi    sp, sp, -4
    bltu    sp, s9, fatal_brackets
    sw      a2, 0(sp)
block_token:
    CALL    lex
    beqz    a0, block_ended
    li      t0, K_PUNCT
    bne     a0, t0, block_token
    sub     t0, a3, a2
    li      t1, 1
    bne     t0, t1, block_token
    lbu     t0, 0(a2)
    li      t1, '('
    beq     t0, t1, block_push
    li      t1, '['
    beq     t0, t1, block_push
    li      t1, '{'
    beq     t0, t1, block_push
    li      t1, ')'
    beq     t0, t1, block_close
    li      t1, ']'
    beq     t0, t1, block_close
    li      t1, '}'
    bne     t0, t1, block_token
block_close:
    lw      t2, 0(sp)                   # it must close the last one opened
    lbu     t3, 0(t2)
    addi    t3, t3, 1                   # ( and )
    li      t4, ')'
    beq     t3, t4, block_close_which
    addi    t3, t3, 1                   # [ and ], { and }
block_close_which:
    beq     t0, t3, block_closed
    mv      t0, t2
    mv      a1, a2
    j       unclosed
block_closed:
    addi    sp, sp, 4
    lw      t0, S_BASE(a7)
    bne     sp, t0, block_token
    sw      a3, S_AEND(a7)              # that was the block's }
    li      t0, 2
    sw      t0, S_ATOKS(a7)
    CALL    add_arg
    j       trailing
block_ended:
    lw      t0, 0(sp)
    mv      a1, a3
    j       unclosed
# After the word, not a {.  If it is the last parameter and a macro's name,
# that macro's call is the argument: go past it.
trailing_chain:
    lw      t4, S_M(a7)
    lw      t0, S_CNT(a7)
    lw      t1, M_NPARAMS(t4)
    addi    t1, t1, -1
    bne     t0, t1, block_word_missing
    li      t0, K_IDENT
    bne     a0, t0, block_word_missing
    CALL    find_macro
    beqz    a1, block_word_missing
    lw      t0, S_SKIP(a7)
    bnez    t0, trailing_chain_on
    sw      a2, S_PEND(a7)              # the argument of the call being read
trailing_chain_on:                      # starts here
    li      t0, 1
    sw      t0, S_SKIP(a7)
    sw      a1, S_M(a7)
    sw      a2, S_CALLPOS(a7)
    j       shape
block_word_missing:
    lw      t0, S_KW0(a7)
    sw      t0, S_T0(a7)
    lw      t0, S_KW1(a7)
    sw      t0, S_T1(a7)
    ERROR   m_block_word, a2
block_missing:
    lw      t4, S_M(a7)
    lw      t0, M_NAME(t4)
    sw      t0, S_T0(a7)
    lw      t1, M_LEN(t4)
    add     t0, t0, t1
    sw      t0, S_T1(a7)
    ERROR   m_block_missing, a2

# shape_end: the call's text ends at a3.
shape_end:
    lw      t3, S_REC(a7)
    lw      t4, R_MACRO(t3)
    lw      t0, R_NARGS(t3)
    lw      t1, S_PEND(a7)
    beqz    t1, shape_fill
# a call was gone past: it is the last argument
    slli    t2, t0, 4
    add     t2, t3, t2
    addi    t5, t2, R_ARGS + A_SIZE + F_SIZE
    lw      t6, S_XEND(a7)
    bltu    t6, t5, too_deep
    sw      t1, R_ARGS+A_START(t2)
    sw      a3, R_ARGS+A_END(t2)
    lw      t5, F_ENV(a5)
    sw      t5, R_ARGS+A_ENV(t2)
    addi    t0, t0, 1
    sw      t0, R_NARGS(t3)
    j       call_count
# the block parameters that were left out have arguments with nothing in them
shape_fill:
    lw      t1, M_NPARAMS(t4)
    bgeu    t0, t1, call_count
    lw      t2, M_NBLOCKS(t4)
    sub     t2, t1, t2
    bltu    t0, t2, call_count          # not a block parameter: too few
    slli    t2, t0, 4
    add     t5, t4, t2
    lw      t5, M_PARAMS+P_KWLEN(t5)
    beqz    t5, call_count              # one that cannot be left out
    add     t2, t3, t2
    addi    t5, t2, R_ARGS + A_SIZE + F_SIZE
    lw      t6, S_XEND(a7)
    bltu    t6, t5, too_deep
    sw      a3, R_ARGS+A_START(t2)
    sw      a3, R_ARGS+A_END(t2)
    sw      zero, R_ARGS+A_ENV(t2)
    addi    t0, t0, 1
    sw      t0, R_NARGS(t3)
    j       shape_fill
call_count:
    lw      t3, S_REC(a7)
    lw      t4, R_MACRO(t3)
    lw      t0, M_NAME(t4)              # (its name, for any message)
    sw      t0, S_T0(a7)
    lw      t1, M_LEN(t4)
    add     t0, t0, t1
    sw      t0, S_T1(a7)
    lw      t0, R_NARGS(t3)
    lw      t1, M_NPARAMS(t4)
    lw      t2, M_VAR(t4)
    bnez    t2, call_count_var
    beq     t0, t1, call_body
    bnez    t0, call_count_bad
    li      a1, 1
    bne     t1, a1, call_count_bad
    sw      a3, R_ARGS+A_START(t3)      # f() for one parameter: one argument,
    sw      a3, R_ARGS+A_END(t3)        # with nothing in it
    sw      zero, R_ARGS+A_ENV(t3)
    sw      a1, R_NARGS(t3)
    j       call_body
call_count_bad:
    sw      t1, S_N1(a7)
    sw      t0, S_N2(a7)
    lw      t2, S_OUTPOS(a7)
    ERROR   m_count, t2
call_count_var:
    addi    t1, t1, -1                  # all but the one with ... must be there
    bgeu    t0, t1, call_body
    sw      t1, S_N1(a7)
    sw      t0, S_N2(a7)
    lw      t2, S_OUTPOS(a7)
    ERROR   m_count_var, t2
call_body:
    lw      t0, R_NARGS(t3)
    slli    t0, t0, 4
    addi    t0, t0, R_ARGS
    add     t0, t3, t0
    sw      t0, S_XFREE(a7)             # the call is on the stack
    lw      t0, M_BODY(t4)
    lw      t1, M_BODYEND(t4)
    mv      t2, t3
    CALL    push_frame
    j       main
call_no_paren:
    lw      t4, S_M(a7)
    lw      t0, M_NAME(t4)
    sw      t0, S_T0(a7)
    lw      t1, M_LEN(t4)
    add     t0, t0, t1
    sw      t0, S_T1(a7)
    lw      t2, S_CALLPOS(a7)
    ERROR   m_call_paren, t2

# add_arg: one more argument: from S_ASTART to S_AEND, or with nothing in
# it, at the , or ) which is at a2.  It is put in the call S_REC, unless
# S_SKIP; and counted in S_CNT.  But an argument that is just $x, x being
# the parameter with ... of the macro whose body this is, is not one
# argument: it is all the arguments that $x has, each one an argument of
# this call.  (That is how they are passed on.)
add_arg:
    lw      t3, S_REC(a7)
    lw      t0, S_ATOKS(a7)
    li      t1, 1
    bne     t0, t1, add_arg_one         # not one token
    lw      t0, S_AFIRST(a7)
    beqz    t0, add_arg_one             # not a $x
    lw      t4, F_ENV(a5)
    beqz    t4, add_arg_one             # not in a macro's body
    lw      a1, R_MACRO(t4)
    lw      t1, M_VAR(a1)
    beqz    t1, add_arg_one             # which has no parameter with ...
    addi    t0, t0, 1
    lw      t1, S_AEND(a7)
    sub     t1, t1, t0
    CALL    find_param
    lw      t3, S_REC(a7)
    lw      t4, F_ENV(a5)
    lw      a1, R_MACRO(t4)
    lw      t1, M_NPARAMS(a1)
    addi    t1, t1, -1                  # t1 = which of its arguments is next
    bne     a0, t1, add_arg_one         # another parameter
    lw      t2, R_NARGS(t4)
add_arg_each:
    bgeu    t1, t2, add_arg_end
    lw      t0, S_SKIP(a7)
    bnez    t0, add_arg_each_count
    lw      t0, R_NARGS(t3)
    slli    t5, t0, 4
    add     t5, t3, t5
    addi    t6, t5, R_ARGS + A_SIZE + F_SIZE
    lw      a1, S_XEND(a7)
    bltu    a1, t6, too_deep
    slli    t6, t1, 4
    add     t6, t4, t6
    lw      a1, R_ARGS+A_START(t6)
    sw      a1, R_ARGS+A_START(t5)
    lw      a1, R_ARGS+A_END(t6)
    sw      a1, R_ARGS+A_END(t5)
    lw      a1, R_ARGS+A_ENV(t6)
    sw      a1, R_ARGS+A_ENV(t5)
    addi    t0, t0, 1
    sw      t0, R_NARGS(t3)
add_arg_each_count:
    lw      t0, S_CNT(a7)
    addi    t0, t0, 1
    sw      t0, S_CNT(a7)
    addi    t1, t1, 1
    j       add_arg_each
add_arg_one:
    lw      t0, S_SKIP(a7)
    bnez    t0, add_arg_one_count
    lw      t0, R_NARGS(t3)
    slli    t1, t0, 4
    add     t1, t3, t1
    addi    t2, t1, R_ARGS + A_SIZE + F_SIZE
    lw      t4, S_XEND(a7)
    bltu    t4, t2, too_deep
    lw      t2, S_ASTART(a7)
    lw      t4, S_AEND(a7)
    bnez    t2, add_arg_set
    mv      t2, a2
    mv      t4, a2
add_arg_set:
    sw      t2, R_ARGS+A_START(t1)
    sw      t4, R_ARGS+A_END(t1)
    lw      t2, F_ENV(a5)               # its $names are of the call whose
    sw      t2, R_ARGS+A_ENV(t1)        # macro's body it is written in
    addi    t0, t0, 1
    sw      t0, R_NARGS(t3)
add_arg_one_count:
    lw      t0, S_CNT(a7)
    addi    t0, t0, 1
    sw      t0, S_CNT(a7)
add_arg_end:
    RET

# unclosed: the bracket at t0 was not closed when a1 was come to.
unclosed:
    sw      t0, S_POS2(a7)
    sw      t0, S_T0(a7)
    addi    t1, t0, 1
    sw      t1, S_T1(a7)
    lbu     t1, 0(t0)
    addi    t1, t1, 1                   # ( and )
    li      t2, ')'
    beq     t1, t2, unclosed_error
    addi    t1, t1, 1                   # [ and ], { and }
unclosed_error:
    ERROR   m_close, a1

# define: `macro name(parameters) { body }`, and a2 is at the `macro`.
define:
    sw      a2, S_CALLPOS(a7)
    CALL    lex
    li      t0, K_IDENT
    bne     a0, t0, define_no_name
    CALL    find_macro
    bnez    a1, define_twice
    lw      t3, S_ARENA(a7)
    addi    t0, t3, M_PARAMS
    lw      t1, S_ARENA_END(a7)
    bltu    t1, t0, fatal_macros
    sw      t3, S_M(a7)
    sw      a2, M_NAME(t3)
    sub     t0, a3, a2
    sw      t0, M_LEN(t3)
    sw      zero, M_NPARAMS(t3)
    sw      zero, M_VAR(t3)
    sw      zero, M_NBLOCKS(t3)
    sw      zero, S_V5(a7)              # 1 after a comma
    CALL    lex
    NOT_PUNCT 0x28, define_no_paren
# A parameter is `name`; or `name...`, the last one; or a block parameter,
# `{name}`, or with a word before it `word {name}`.  The block parameters
# come after the others.
define_param:
    CALL    lex
    li      t0, K_IDENT
    beq     a0, t0, define_param_name
    li      t0, K_PUNCT
    bne     a0, t0, define_param_none
    sub     t0, a3, a2
    li      t1, 1
    bne     t0, t1, define_param_none
    lbu     t0, 0(a2)
    li      t1, '{'
    bne     t0, t1, define_param_none
    sw      zero, S_KW0(a7)             # {name}: no word before it
    sw      zero, S_KW1(a7)
    j       define_block
define_param_none:
    lw      t0, S_V5(a7)
    bnez    t0, define_no_param         # a parameter must follow a comma
    NOT_PUNCT 0x29, define_no_param
    j       define_body
define_param_name:
    sw      a2, S_V3(a7)                # a name -- or the word before a block
    sw      a3, S_V4(a7)                # parameter, if a { is next
    CALL    lex
    li      t0, K_PUNCT
    bne     a0, t0, define_param_plain
    sub     t0, a3, a2
    li      t1, 1
    bne     t0, t1, define_param_plain
    lbu     t0, 0(a2)
    li      t1, '{'
    bne     t0, t1, define_param_plain
    lw      t0, S_V3(a7)
    sw      t0, S_KW0(a7)
    lw      t1, S_V4(a7)
    sub     t1, t1, t0
    sw      t1, S_KW1(a7)
    j       define_block
define_param_plain:
    sw      a0, S_V6(a7)                # (the token after the name is kept)
    lw      a1, S_M(a7)
    lw      t0, M_VAR(a1)
    bnez    t0, define_var_last         # the one with ... was to be the last
    lw      t0, M_NBLOCKS(a1)
    bnez    t0, define_block_order      # and the block parameters come last
    lw      t0, S_V3(a7)
    lw      t1, S_V4(a7)
    sub     t1, t1, t0
    CALL    find_param
    bgez    a0, define_param_twice
    lw      t0, S_V3(a7)
    lw      t1, S_V4(a7)
    sub     t1, t1, t0
    li      t2, 0
    li      t3, 0
    CALL    define_add
    lw      a0, S_V6(a7)
    li      t0, K_PUNCT
    bne     a0, t0, define_param_after
    sub     t0, a3, a2
    li      t1, 3
    bne     t0, t1, define_param_after
    lbu     t0, 0(a2)
    li      t1, '.'
    bne     t0, t1, define_param_after
    lw      a1, S_M(a7)                 # ...
    li      t0, 1
    sw      t0, M_VAR(a1)
    CALL    lex
    j       define_param_after
# a block parameter: a3 is past its {, and S_KW0 is the word before it (of
# S_KW1 bytes), if any
define_block:
    lw      a1, S_M(a7)
    lw      t0, M_VAR(a1)
    bnez    t0, define_block_var
    CALL    lex
    li      t0, K_IDENT
    bne     a0, t0, define_block_name
    lw      a1, S_M(a7)
    mv      t0, a2
    sub     t1, a3, a2
    CALL    find_param
    bgez    a0, define_block_twice
    mv      t0, a2
    sub     t1, a3, a2
    lw      t2, S_KW0(a7)
    lw      t3, S_KW1(a7)
    CALL    define_add
    lw      a1, S_M(a7)
    lw      t0, M_NBLOCKS(a1)
    addi    t0, t0, 1
    sw      t0, M_NBLOCKS(a1)
    CALL    lex
    NOT_PUNCT 0x7D, define_block_close
    CALL    lex
define_param_after:
    li      t0, K_PUNCT
    bne     a0, t0, define_no_comma
    sub     t0, a3, a2
    li      t1, 1
    bne     t0, t1, define_no_comma
    lbu     t0, 0(a2)
    li      t1, ')'
    beq     t0, t1, define_body
    li      t1, ','
    bne     t0, t1, define_no_comma
    li      t0, 1
    sw      t0, S_V5(a7)
    j       define_param
# define_add: one more parameter of the macro S_M: its name is t1 bytes at
# t0, and the word before it t3 bytes at t2 (0 for none).  Clobbers t4-t6,
# a0, a1.
define_add:
    lw      a1, S_M(a7)
    lw      t4, M_NPARAMS(a1)
    slli    t5, t4, 4
    add     t5, a1, t5
    addi    t6, t5, M_PARAMS + P_SIZE
    lw      a0, S_ARENA_END(a7)
    bltu    a0, t6, fatal_macros
    sw      t0, M_PARAMS+P_NAME(t5)
    sw      t1, M_PARAMS+P_LEN(t5)
    sw      t2, M_PARAMS+P_KW(t5)
    sw      t3, M_PARAMS+P_KWLEN(t5)
    addi    t4, t4, 1
    sw      t4, M_NPARAMS(a1)
    RET
# The body: to the } that closes its {, the brackets inside it pairing up.
# Its parameters are checked now, where they are written.
define_body:
    CALL    lex
    NOT_PUNCT 0x7B, define_no_body
    lw      a1, S_M(a7)
    sw      a3, M_BODY(a1)
    sw      sp, S_V2(a7)                # sp when the body's { is closed
    j       define_open
define_token:
    CALL    lex
define_have:
    beqz    a0, define_unclosed
    li      t0, K_PARAM
    beq     a0, t0, define_dollar
    li      t0, K_PUNCT
    bne     a0, t0, define_token
    sub     t0, a3, a2
    li      t1, 1
    bne     t0, t1, define_token
    lbu     t0, 0(a2)
    li      t1, '('
    beq     t0, t1, define_open
    li      t1, '['
    beq     t0, t1, define_open
    li      t1, '{'
    beq     t0, t1, define_open
    li      t1, ')'
    beq     t0, t1, define_close
    li      t1, ']'
    beq     t0, t1, define_close
    li      t1, '}'
    bne     t0, t1, define_token
define_close:
    lw      t2, 0(sp)                   # it must close the last one opened
    lbu     t3, 0(t2)
    addi    t3, t3, 1                   # ( and )
    li      t4, ')'
    beq     t3, t4, define_close_which
    addi    t3, t3, 1                   # [ and ], { and }
define_close_which:
    beq     t0, t3, define_closed
    mv      t0, t2
    mv      a1, a2
    j       unclosed
define_closed:
    addi    sp, sp, 4
    lw      t0, S_V2(a7)
    bne     sp, t0, define_token
# that was the body's }: the macro is defined
    lw      a1, S_M(a7)
    sw      a2, M_BODYEND(a1)
    lw      t0, S_MACROS(a7)
    sw      t0, M_NEXT(a1)
    sw      a1, S_MACROS(a7)
    lw      t0, M_NPARAMS(a1)
    slli    t0, t0, 4
    addi    t0, t0, M_PARAMS
    add     t0, a1, t0
    sw      t0, S_ARENA(a7)
    j       main
define_open:
    addi    sp, sp, -4
    bltu    sp, s9, fatal_brackets
    sw      a2, 0(sp)
    j       define_token
define_unclosed:
    lw      t0, 0(sp)
    mv      a1, a3
    j       unclosed
# $x in the body: x is to be a parameter; and if `...` is after it, the one
# with ..., with a { after that.
define_dollar:
    lw      a1, S_M(a7)
    addi    t0, a2, 1
    sub     t1, a3, t0
    CALL    find_param
    bltz    a0, param_unknown
    sw      a0, S_V3(a7)
    sw      a2, S_V4(a7)
    sw      a3, S_V1(a7)
    CALL    lex
    li      t0, K_PUNCT
    bne     a0, t0, define_have
    sub     t0, a3, a2
    li      t1, 3
    bne     t0, t1, define_have
    lbu     t0, 0(a2)
    li      t1, '.'
    bne     t0, t1, define_have
    lw      t0, S_V4(a7)                # (the $x, for any message)
    sw      t0, S_T0(a7)
    lw      t1, S_V1(a7)
    sw      t1, S_T1(a7)
    lw      a1, S_M(a7)
    lw      t1, M_VAR(a1)
    beqz    t1, define_not_var
    lw      t1, M_NPARAMS(a1)
    addi    t1, t1, -1
    lw      t2, S_V3(a7)
    bne     t1, t2, define_not_var
    CALL    lex
    NOT_PUNCT 0x7B, define_no_block
    j       define_open
define_not_var:
    ERROR   m_not_var, t0
define_no_block:
    ERROR   m_no_block, a2
define_no_name:
    ERROR   m_def_name, a2
define_twice:
    ERROR_TOKEN m_def_twice
define_no_paren:
    ERROR   m_def_paren, a2
define_no_param:
    ERROR   m_def_param, a2
define_var_last:
    lw      t2, S_V3(a7)
    ERROR   m_def_var_last, t2
define_block_order:
    lw      t2, S_V3(a7)
    ERROR   m_def_block_order, t2
define_block_var:
    ERROR   m_def_block_var, a2
define_block_name:
    ERROR   m_def_block_name, a2
define_block_close:
    ERROR   m_def_block_close, a2
define_block_twice:
    ERROR_TOKEN m_def_param_twice
define_param_twice:
    lw      t2, S_V3(a7)
    sw      t2, S_T0(a7)
    lw      t0, S_V4(a7)
    sw      t0, S_T1(a7)
    ERROR   m_def_param_twice, t2
define_no_comma:
    ERROR   m_def_comma, a2
define_no_body:
    ERROR   m_def_body, a2

# use: `use file::name;` or `use file::*;`.  The file is in the input
# already (tools/famc saw to that); the name is to be a macro, or a word of
# fam.
use:
    sw      zero, S_V3(a7)              # how many names so far
use_name:
    CALL    lex
    li      t0, K_IDENT
    bne     a0, t0, use_star
    sw      a2, S_V4(a7)                # the last name
    sw      a3, S_V1(a7)
    lw      t0, S_V3(a7)
    addi    t0, t0, 1
    sw      t0, S_V3(a7)
    CALL    lex
    li      t0, K_PUNCT
    bne     a0, t0, use_no_end
    lbu     t0, 0(a2)
    sub     t1, a3, a2
    li      t2, 2
    beq     t1, t2, use_colons
    li      t2, 1
    bne     t1, t2, use_no_end
    li      t2, ';'
    bne     t0, t2, use_no_end
    lw      t0, S_V3(a7)
    li      t1, 2
    bltu    t0, t1, use_no_item
    sw      a3, S_V5(a7)                # (where reading goes on)
    lw      a2, S_V4(a7)
    lw      a3, S_V1(a7)
    CALL    find_macro
    bnez    a1, use_end
    mv      t0, a2
    sub     t1, a3, a2
    CALL    fam_defined
    beqz    a0, undefined
use_end:
    lw      a3, S_V5(a7)
    j       main
use_colons:
    li      t2, ':'
    bne     t0, t2, use_no_end
    j       use_name
use_star:
    lw      t0, S_V3(a7)
    beqz    t0, use_no_path
    NOT_PUNCT 0x2A, use_no_path
    CALL    lex
    NOT_PUNCT 0x3B, use_no_end
    j       main
use_no_path:
    ERROR   m_use_path, a2
use_no_end:
    ERROR   m_use_end, a2
use_no_item:
    lw      t2, S_V4(a7)
    ERROR   m_use_item, t2

# file_end: the file has been read.
file_end:
    lw      t0, S_BRACE(a7)
    beq     sp, t0, file_end_out
    lw      t0, 0(sp)                   # a { of the file is still open
    mv      a1, a4
    j       unclosed
file_end_out:
    CHECK_OUT
    li      t0, '\n'
    OUT     t0
    lw      t0, S_MODE(a7)
    li      t1, 'e'
    bne     t0, t1, file_end_core
    lw      a1, S_OUT(a7)               # expand: write it, and that is all
    mv      t1, gp
    CALL    put_span
    j       exit_ok
# The fam core is to read what the file became, and then to go on where the
# file ends: as it does for a macro of its own, with a frame on its stack
# (tp) of where to go on and how far.
file_end_core:
    addi    tp, tp, -8
    li      t0, 0x1000
    add     t0, s10, t0                 # that stack's floor
    bltu    tp, t0, fatal_nesting
    sw      a4, 0(tp)
    sw      s2, 4(tp)
    lw      s1, S_OUT(a7)
    mv      s2, gp
    j       done

# token: the next token of what is being read: a0, [a2, a3).  When what is
# read ends, reading goes on where it was come to from; a0 = 0 at the end of
# the file.  Clobbers t0-t6, a1.
token:
    CALL    lex
    bnez    a0, token_end
    lw      t0, F_REP(a5)
    beqz    t0, token_back
# a $x...{ } block: once more, for the next argument, if there is one
    lw      t1, F_REPENV(a5)
    lw      t2, R_MACRO(t1)
    lw      t2, M_NPARAMS(t2)
    addi    t2, t2, -1                  # t2 = which parameter has ...
    lw      t3, R_NARGS(t1)
    sub     t3, t3, t2                  # t3 = how many arguments are its
    lw      t4, F_REPI(a5)
    bgeu    t4, t3, token_back
    add     t3, t2, t4
    slli    t3, t3, 4
    add     t3, t1, t3
    lw      t1, F_ENV(a5)               # the call made for the block
    slli    t2, t2, 4
    add     t1, t1, t2
    lw      t5, R_ARGS+A_START(t3)
    sw      t5, R_ARGS+A_START(t1)
    lw      t5, R_ARGS+A_END(t3)
    sw      t5, R_ARGS+A_END(t1)
    lw      t5, R_ARGS+A_ENV(t3)
    sw      t5, R_ARGS+A_ENV(t1)
    addi    t4, t4, 1
    sw      t4, F_REPI(a5)
    mv      a3, t0
    j       token
token_back:
    lw      t0, F_PREV(a5)
    beqz    t0, token_end               # the file's end
    lw      t1, F_BASE(a5)
    sw      t1, S_XFREE(a7)
    mv      a5, t0
    lw      a3, F_CUR(a5)
    lw      a4, F_END(a5)
    j       token
token_end:
    RET

# push_frame: read [t0, t1) next, its $names being of the call t2; t3 is to
# be the stack's first free byte again after it.  Clobbers t4-t6.
push_frame:
    sw      a3, F_CUR(a5)
    lw      t4, S_XFREE(a7)
    addi    t5, t4, F_SIZE
    lw      t6, S_XEND(a7)
    bltu    t6, t5, too_deep
    sw      a5, F_PREV(t4)
    sw      t3, F_BASE(t4)
    sw      t0, F_CUR(t4)
    sw      t1, F_END(t4)
    sw      t2, F_ENV(t4)
    sw      zero, F_REP(t4)
    sw      t5, S_XFREE(a7)
    mv      a5, t4
    mv      a3, t0
    mv      a4, t1
    RET
too_deep:
    ERROR   m_deep, a2

# is_word: a0 = 1 if the token [a2, a3) is the bytes at t2 (which end with a
# 0), else 0.  Clobbers t0-t3.
is_word:
    mv      t0, a2
is_word_byte:
    lbu     t1, 0(t2)
    beq     t0, a3, is_word_end
    lbu     t3, 0(t0)
    bne     t1, t3, is_word_no
    addi    t0, t0, 1
    addi    t2, t2, 1
    j       is_word_byte
is_word_end:
    seqz    a0, t1
    RET
is_word_no:
    li      a0, 0
    RET

# find_macro: a1 = the macro whose name is [a2, a3), or 0.  Clobbers t0-t4.
find_macro:
    lw      a1, S_MACROS(a7)
    sub     t1, a3, a2
find_macro_next:
    beqz    a1, find_macro_end
    lw      t0, M_LEN(a1)
    bne     t0, t1, find_macro_other
    lw      t2, M_NAME(a1)
    mv      t3, a2
find_macro_byte:
    beq     t3, a3, find_macro_end
    lbu     t0, 0(t2)
    lbu     t4, 0(t3)
    bne     t0, t4, find_macro_other
    addi    t2, t2, 1
    addi    t3, t3, 1
    j       find_macro_byte
find_macro_other:
    lw      a1, M_NEXT(a1)
    j       find_macro_next
find_macro_end:
    RET

# find_param: a0 = which parameter of the macro a1 has the name of t1 bytes
# at t0, counting from 0; or -1.  Clobbers t2-t6.
find_param:
    li      a0, 0
find_param_next:
    lw      t6, M_NPARAMS(a1)
    bgeu    a0, t6, find_param_none
    slli    t2, a0, 4
    add     t2, a1, t2
    lw      t3, M_PARAMS+P_LEN(t2)
    bne     t3, t1, find_param_other
    lw      t2, M_PARAMS+P_NAME(t2)
    mv      t3, t0
    add     t4, t0, t1
find_param_byte:
    beq     t3, t4, find_param_end
    lbu     t5, 0(t2)
    lbu     t6, 0(t3)
    bne     t5, t6, find_param_other
    addi    t2, t2, 1
    addi    t3, t3, 1
    j       find_param_byte
find_param_other:
    addi    a0, a0, 1
    j       find_param_next
find_param_none:
    li      a0, -1
find_param_end:
    RET

# fam_defined: a0 = 1 if the t1 bytes at t0 are the name of a word of fam
# (or a macro, or an immediate word, of fam's), else 0.  The name is packed
# as the fam core packs the names of its table -- t2 = its bytes 0-3, t3 =
# its bytes 4-7, lowest first -- and looked for there: 20 bytes for each
# name, from s7 to s6.  A name that reads as a hex number is never a word:
# the fam core takes it for the number.  Clobbers t0-t6, a1.
fam_defined:
    li      a0, 0
    li      t2, 8
    bltu    t2, t1, fam_defined_end     # longer than any
    li      t2, 0
    li      t3, 0
    li      t4, 0                       # t4 = which byte
    li      a1, 1                       # a1 = 1 while every byte is a hex digit
fam_defined_pack:
    beq     t4, t1, fam_defined_packed
    add     t5, t0, t4
    lbu     t5, 0(t5)
    addi    t6, t5, -'0'
    sltiu   t6, t6, 10
    bnez    t6, fam_defined_hex
    addi    t6, t5, -'A'
    sltiu   t6, t6, 6
    bnez    t6, fam_defined_hex
    li      a1, 0
fam_defined_hex:
    andi    t6, t4, 3
    slli    t6, t6, 3
    sll     t5, t5, t6
    li      t6, 4
    bltu    t4, t6, fam_defined_lo
    or      t3, t3, t5
    j       fam_defined_packed_one
fam_defined_lo:
    or      t2, t2, t5
fam_defined_packed_one:
    addi    t4, t4, 1
    j       fam_defined_pack
fam_defined_packed:
    bnez    a1, fam_defined_end
    mv      t4, s7
fam_defined_look:
    bgeu    t4, s6, fam_defined_end
    lw      t5, 0(t4)
    bne     t5, t2, fam_defined_other
    lw      t5, 4(t4)
    bne     t5, t3, fam_defined_other
    li      a0, 1
    RET
fam_defined_other:
    addi    t4, t4, 20
    j       fam_defined_look
fam_defined_end:
    RET

# lex: the next token of [a3, a4), after any whitespace and comments:
# a0 = its kind, and it is [a2, a3).  At the end, a0 = 0 (and a2 = a3 = a4).
# Clobbers t0-t6, a1.
lex:
    bgeu    a3, a4, lex_end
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
    bne     t0, t1, lex_first
    addi    t3, a3, 1
    bgeu    t3, a4, lex_first
    lbu     t3, 0(t3)
    beq     t3, t1, line_comment        # //
    li      t1, '*'
    beq     t3, t1, block_comment       # /*
    j       lex_first
skip:
    addi    a3, a3, 1
    j       lex

# A // comment: to the end of the line.
line_comment:
    addi    a3, a3, 1
    bgeu    a3, a4, lex_end
    lbu     t0, 0(a3)
    li      t1, '\n'
    bne     t0, t1, line_comment
    j       lex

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
    j       lex
block_other:
    addi    a3, a3, 1
    j       block_scan
block_unclosed:
    ERROR   m_comment, a2

# lex_first: t0 = its first byte, which is at a3 and a2.
lex_first:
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
    li      a0, K_PUNCT
    RET
punct_no:
    addi    t3, t3, 4
    j       punct_try
punct_none:
    mv      t1, t0
    ERROR   m_character, a3

# An identifier.
ident:
    li      a0, K_IDENT
# name_rest: the rest of a name, and that is the token, of the kind in a0.
name_rest:
    addi    a3, a3, 1
    bgeu    a3, a4, lex_token
    lbu     t0, 0(a3)
    IS_NAME t0, name_rest
    RET

# A parameter: $ and a name.
param:
    addi    a3, a3, 1
    bgeu    a3, a4, param_bad
    lbu     t0, 0(a3)
    li      a0, K_PARAM
    IS_NAME_START t0, name_rest
param_bad:
    ERROR   m_dollar, a2

# A number: decimal, or hex after 0x, or binary after 0b; a _ may stand
# between two digits; and a name right after it is its suffix.
number:
    li      a0, K_NUMBER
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
    bgeu    a3, a4, lex_token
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
    RET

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
    bgeu    a3, a4, lex_token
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
    bgeu    a3, a4, lex_token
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
    li      a0, K_STRING
    RET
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
    li      a0, K_CHAR
    RET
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

lex_token:
    RET
lex_end:
    mv      a2, a3
    li      a0, K_END
    RET

# puts: write the bytes at a1, up to a 0.  Clobbers t0, t3, t4, a1.
puts:
    lbu     t0, 0(a1)
    beqz    t0, puts_end
    PUTC    t0
    addi    a1, a1, 1
    j       puts
puts_end:
    RET

# put_span: write the bytes from a1 up to t1.  Clobbers t0, t3, t4, a1.
put_span:
    bgeu    a1, t1, put_span_end
    lbu     t0, 0(a1)
    PUTC    t0
    addi    a1, a1, 1
    j       put_span
put_span_end:
    RET

# print_dec: write a1 in decimal: for each power of ten, largest first, how
# many times it can be taken away is a digit.  Clobbers t0-t6, a1.
print_dec:
    LA      t2, powers
    li      t0, 0                       # t0 = 0 until a digit is written
print_dec_power:
    lw      t1, 0(t2)
    li      t5, 0                       # t5 = the digit
print_dec_take:
    bltu    a1, t1, print_dec_digit
    sub     a1, a1, t1
    addi    t5, t5, 1
    j       print_dec_take
print_dec_digit:
    or      t0, t0, t5                  # no zeros before the first digit,
    sltiu   t6, t1, 2
    or      t0, t0, t6                  # but the last digit always
    beqz    t0, print_dec_next
    addi    t5, t5, '0'
    PUTC    t5
print_dec_next:
    addi    t2, t2, 4
    li      t6, 1
    bne     t1, t6, print_dec_power
    RET

# print_pos: write "LINE:COLUMN" for the byte t2 points to, in the file
# whose first byte is at t0: the lines up to it are counted.  Clobbers
# t0-t6, a1.
print_pos:
    li      t1, 1                       # t1 = the line
    mv      t3, t0                      # t3 = where it starts
print_pos_scan:
    bgeu    t0, t2, print_pos_found
    lbu     t4, 0(t0)
    addi    t0, t0, 1
    li      t5, '\n'
    bne     t4, t5, print_pos_scan
    addi    t1, t1, 1
    mv      t3, t0
    j       print_pos_scan
print_pos_found:
    sub     t3, t2, t3
    addi    t3, t3, 1
    sw      t3, S_E4(a7)                # the column
    mv      a1, t1
    CALL    print_dec
    li      t0, ':'
    PUTC    t0
    lw      a1, S_E4(a7)
    CALL    print_dec
    RET

# find_file: t0 = the file (of S_FILES) that the byte t2 points to is in;
# the last one, if it is in none.  Clobbers t1, t3.
find_file:
    lw      t1, S_NFILES(a7)
    addi    t0, a7, S_FILES
    beqz    t1, find_file_end           # (there is always one)
find_file_next:
    lw      t3, 4(t0)
    bltu    t2, t3, find_file_other
    lw      t3, 8(t0)
    bgeu    t3, t2, find_file_end       # up to its end, and the end too
find_file_other:
    addi    t1, t1, -1
    beqz    t1, find_file_end
    addi    t0, t0, 12
    j       find_file_next
find_file_end:
    RET

# error: t0 = the message, t2 = the byte it is about, t1 = a byte for the
# message.  Write "NAME:LINE:COLUMN: error: MESSAGE", and exit with 1.  In
# the message a byte of value 1 is the byte, 2 the text from S_T0 to S_T1, 3
# and 4 the numbers S_N1 and S_N2, and 5 the place S_POS2 as LINE:COLUMN.
error:
    sw      t0, S_E1(a7)
    sw      t2, S_E2(a7)
    sw      t1, S_BYTE(a7)
    mv      a6, a7                      # (nothing is come back to any more)
    CALL    find_file
    sw      t0, S_E3(a7)
    lw      a1, 0(t0)                   # the file's name, up to its LF
error_name:
    lbu     t0, 0(a1)
    li      t1, '\n'
    beq     t0, t1, error_pos
    PUTC    t0
    addi    a1, a1, 1
    j       error_name
error_pos:
    li      t0, ':'
    PUTC    t0
    lw      t2, S_E2(a7)
    lw      t0, S_E3(a7)
    lw      t0, 4(t0)
    CALL    print_pos
    LA      a1, m_error
    CALL    puts
error_next:
    lw      t1, S_E1(a7)
    lbu     t0, 0(t1)
    addi    t1, t1, 1
    sw      t1, S_E1(a7)
    beqz    t0, fail
    li      t1, 6
    bltu    t0, t1, error_insert
    PUTC    t0
    j       error_next
error_insert:
    addi    t0, t0, -1
    beqz    t0, error_byte
    addi    t0, t0, -1
    beqz    t0, error_text
    addi    t0, t0, -1
    beqz    t0, error_n1
    addi    t0, t0, -1
    beqz    t0, error_n2
    lw      t2, S_POS2(a7)              # a place
    CALL    find_file
    lw      t0, 4(t0)
    CALL    print_pos
    j       error_next
error_text:
    lw      a1, S_T0(a7)
    lw      t1, S_T1(a7)
    CALL    put_span
    j       error_next
error_n1:
    lw      a1, S_N1(a7)
    CALL    print_dec
    j       error_next
error_n2:
    lw      a1, S_N2(a7)
    CALL    print_dec
    j       error_next
# The byte: as it is if it can be seen, and otherwise as \xNN.
error_byte:
    lw      t2, S_BYTE(a7)
    addi    t1, t2, -0x20
    li      t0, 0x5F
    bgeu    t1, t0, error_hex           # not 0x20 to 0x7E
    PUTC    t2
    j       error_next
error_hex:
    li      t0, '\\'
    PUTC    t0
    li      t0, 'x'
    PUTC    t0
    srli    t0, t2, 4
    li      a1, 2                       # two digits, the high one first
error_hex_digit:
    andi    t0, t0, 15
    li      t1, 10
    bltu    t0, t1, error_hex_09
    addi    t0, t0, 7                   # A-F
error_hex_09:
    addi    t0, t0, '0'
    PUTC    t0
    mv      t0, t2
    addi    a1, a1, -1
    bnez    a1, error_hex_digit
    j       error_next

# What is wrong, but not at any place in a file.
bad_marker:
    FATAL   m_marker
fatal_first:
    FATAL   m_first
fatal_files:
    FATAL   m_files
fatal_macros:
    FATAL   m_macros
fatal_memory:
    FATAL   m_memory
fatal_brackets:
    FATAL   m_brackets
fatal_nesting:
    FATAL   m_nesting
fatal_internal:
    FATAL   m_internal
# fatal: write the bytes at a1, up to a 0, and stop.  (No CALL: it may be
# the CALLs that have gone wrong.)
fatal:
    lbu     t0, 0(a1)
    beqz    t0, fail
    PUTC    t0
    addi    a1, a1, 1
    j       fatal
# fail: end the line, and exit with 1.
fail:
    li      t0, '\n'
    PUTC    t0
    li      t0, 0x100000                # SiFive finisher
    li      t1, 0x13333                 # FAIL -> exit 1
    sw      t1, 0(t0)
fail_spin:
    j       fail_spin
# exit_ok: exit with 0.
exit_ok:
    li      t0, 0x100000                # SiFive finisher
    li      t1, 0x5555                  # PASS -> exit 0
    sw      t1, 0(t0)
exit_ok_spin:
    j       exit_ok_spin

# dispatch: RET comes here: to the place after the CALL whose number is on
# top of the return-id stack.
dispatch:
    lw      t6, 0(a6)
    addi    a6, a6, 4
    BST     0, %(N_CALLS - 1)

# The powers of ten, for print_dec.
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

# Words of the macro language, and of what a file becomes.
s_macro:
    .asciz  "macro"
s_use:
    .asciz  "use"
s_check:
    .asciz  "fam: i "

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

# The messages.  \1 is where a byte goes, \2 some text of the file, \3 and
# \4 numbers, \5 a place.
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
m_meaning:
    .asciz  "'\2' has no meaning here"
m_undefined:
    .asciz  "'\2' is not defined"
m_fit:
    .asciz  "\2 does not fit in 32 bits"
m_unmatched:
    .asciz  "unmatched '\2'"
m_close:
    .asciz  "expected '\1' to close the '\2' at \5"
m_def_name:
    .asciz  "expected a name after 'macro'"
m_def_twice:
    .asciz  "macro '\2' is already defined"
m_def_paren:
    .asciz  "expected '(' after the macro's name"
m_def_param:
    .asciz  "expected a parameter's name"
m_def_comma:
    .asciz  "expected ',' or ')'"
m_def_var_last:
    .asciz  "only the last parameter can have '...'"
m_def_param_twice:
    .asciz  "parameter '\2' is named twice"
m_def_body:
    .asciz  "expected '{' to begin the macro's body"
m_call_paren:
    .asciz  "expected '(' after macro '\2'"
m_block_missing:
    .asciz  "expected '{' after the arguments of macro '\2'"
m_block_word:
    .asciz  "expected '{' after '\2'"
m_def_block_name:
    .asciz  "expected a parameter's name after '{'"
m_def_block_close:
    .asciz  "expected '}' after the block parameter's name"
m_def_block_order:
    .asciz  "a parameter after a block parameter must be a block parameter too"
m_def_block_var:
    .asciz  "a macro with a '...' parameter cannot have block parameters"
m_count:
    .asciz  "wrong number of arguments for macro '\2': expected \3, got \4"
m_count_var:
    .asciz  "wrong number of arguments for macro '\2': expected at least \3, got \4"
m_param_unknown:
    .asciz  "'\2' is not a parameter of this macro"
m_param_outside:
    .asciz  "'\2' is only allowed in a macro's body"
m_no_block:
    .asciz  "expected '{' after '\2...'"
m_not_var:
    .asciz  "'\2' is not a parameter with '...'"
m_deep:
    .asciz  "macro expansion is too deep (in macro '\2')"
m_use_path:
    .asciz  "expected a path after 'use': file::name or file::*"
m_use_end:
    .asciz  "expected '::' or ';' in a use statement"
m_use_item:
    .asciz  "a use statement names a file and something in it: file::name or file::*"
m_marker:
    .asciz  "fam: the line before the file is not as tools/famc writes it"
m_first:
    .asciz  "fam: the macro core must be the first to use the library's heap"
m_files:
    .asciz  "fam: too many .fam files"
m_macros:
    .asciz  "fam: too many macros"
m_memory:
    .asciz  "fam: out of memory"
m_brackets:
    .asciz  "fam: brackets nested too deeply"
m_nesting:
    .asciz  "fam: too much is being read at once"
m_internal:
    .asciz  "fam: the macro core has gone wrong"
    .balign 4, 0
# done: back to the fam core, which reads on from s1.
done:
#fam ;

#fam use base::*;
