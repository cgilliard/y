# The words of lib/base.fam1 that are written in assembly: init and alloc.
#
# lib/base.fam1 is kept by hand, in hex: it is the first file the core
# compiles, and most of it is older than tools/s2fam1.py.  These two words
# are too long for that.  They are written here, and
#     tools/s2fam1.py lib/base.part.S
# writes them as fam1, to be put in lib/base.fam1 in place of what is there
# (each from its `:` line to its `;`).  `tools/s2fam1.py --check` says
# whether what is in lib/base.fam1 is what this file gives.
#
# What the words do is said above them in lib/base.fam1.

# LA reg, label -- reg = the address of label, wherever this code is.
.macro LA reg, label
_la\@:
    .equ    _la_off\@, (\label - _la\@)
    auipc   \reg, %hi(_la_off\@)
    addi    \reg, \reg, %lo(_la_off\@)
.endm

# BE reg, offset, base -- reg = the 4 bytes at offset(base), the highest
# first, as the device tree has its numbers.  Clobbers t0.
.macro BE reg, offset, base
    lbu     \reg, \offset(\base)
    slli    \reg, \reg, 8
    lbu     t0, \offset+1(\base)
    or      \reg, \reg, t0
    slli    \reg, \reg, 8
    lbu     t0, \offset+2(\base)
    or      \reg, \reg, t0
    slli    \reg, \reg, 8
    lbu     t0, \offset+3(\base)
    or      \reg, \reg, t0
.endm

#fam :M init
#        The trap handler first: from here on a trap comes to `trap`, below.
    LA      t0, trap
    csrw    mtvec, t0
    addi    s10, gp, 0                  # s10 = gp = RID floor / region base
    lui     t0, 0x1                     # t0 = 0x1000
    add     s11, gp, t0                 # s11 = gp + 0x1000 = RID top
#        Variable region: 16 KiB (4096 cells) at [s10+0x1000, s10+0x5000), i.e.
#        right after the RID stack. VARBASE = s10 + 0x1000. The `variable` word
#        hands out fixed cells here, so they live in DATA (not code).  Its last
#        two cells are init's own: see above.
    lui     t0, 0x5                     # t0 = 0x5000 = 0x1000 RID + 0x4000 vars
    add     gp,  gp, t0                 # gp += 0x5000 = heap base, above RID+vars

#        The device tree, which a1 points to, says how much memory there is.
#        Its numbers are 4 bytes, the highest first.  It begins with 0xD00DFEED
#        and has at 8 where its structure is and at 12 where its strings are.
    LA      t2, m_no_tree
    beq     a1, x0, trap_next           # no a1: say so, and exit
    andi    t1, a1, 3
    bne     t1, x0, trap_next           # not at a word: not a device tree
    lw      t1, 0(a1)
    lui     t3, 0xEDFE1
    addi    t3, t3, -0x230              # 0xD00DFEED, as lw reads it
    bne     t1, t3, trap_next           # not a device tree
    BE      t3, 8, a1
    add     t3, a1, t3                  # t3 = where we are in the structure
    BE      t4, 12, a1
    add     t4, a1, t4                  # t4 = the strings
    addi    t5, x0, 0                   # t5 = how deep in nodes: the root is 1
    addi    t6, x0, 0                   # t6 = 1 inside the node `memory`
    LA      t2, m_no_memory             # (what to say if it is not found)
#        The structure is words: 1 and a name, a node begins; 2, it ends; 3, a
#        length, a name's place in the strings, and so many bytes, a property;
#        4, nothing; 9, the end.  Names and properties are padded to 4 bytes.
#        Wanted: the property `reg` of the node `memory` (or `memory@...`)
#        that is in the root.
tree_next:
    lw      t1, 0(t3)                   # (1 is 0x01000000 as lw reads it)
    addi    t3, t3, 4
    lui     a2, 0x1000
    beq     t1, a2, tree_node
    lui     a2, 0x2000
    beq     t1, a2, tree_node_end
    lui     a2, 0x3000
    beq     t1, a2, tree_prop
    lui     a2, 0x4000
    beq     t1, a2, tree_next
    jal     x0, trap_next               # the end, or not a device tree
tree_node:
    addi    t5, t5, 1
    addi    a2, x0, 2
    bne     t5, a2, tree_name           # not in the root
    LA      a2, s_memory                # is its name `memory`?
    addi    a3, t3, 0
tree_memory:
    lbu     a4, 0(a2)
    lbu     a5, 0(a3)
    beq     a4, x0, tree_memory_end
    addi    a2, a2, 1
    addi    a3, a3, 1
    beq     a4, a5, tree_memory
    jal     x0, tree_name
tree_memory_end:
    beq     a5, x0, tree_is_memory      # `memory`
    addi    a4, x0, 0x40
    bne     a5, a4, tree_name           # `memory@...`
tree_is_memory:
    addi    t6, x0, 1
tree_name:
    lbu     t1, 0(t3)                   # past the name and its 0,
    addi    t3, t3, 1
    bne     t1, x0, tree_name
    addi    t3, t3, 3
    andi    t3, t3, -4                  # to the next word
    jal     x0, tree_next
tree_node_end:
    addi    a2, x0, 2
    bne     t5, a2, tree_up
    addi    t6, x0, 0                   # a node in the root ends
tree_up:
    addi    t5, t5, -1
    jal     x0, tree_next
tree_prop:
    BE      a2, 0, t3                   # a2 = its length
    BE      a3, 4, t3
    add     a3, t4, a3                  # a3 = its name
    addi    t3, t3, 8                   # t3 = its bytes
    beq     t6, x0, tree_prop_end       # not in `memory`
    addi    a4, x0, 2
    bne     t5, a4, tree_prop_end       # in a node inside it
    lbu     a4, 0(a3)
    addi    a5, x0, 0x72
    bne     a4, a5, tree_prop_end       # r
    lbu     a4, 1(a3)
    addi    a5, x0, 0x65
    bne     a4, a5, tree_prop_end       # e
    lbu     a4, 2(a3)
    addi    a5, x0, 0x67
    bne     a4, a5, tree_prop_end       # g
    lbu     a4, 3(a3)
    beq     a4, x0, tree_reg
tree_prop_end:
    add     t3, t3, a2
    addi    t3, t3, 3
    andi    t3, t3, -4
    jal     x0, tree_next
#        reg is where the memory starts and how much there is: each one
#        number (8 bytes in all) or two, of which the first is the high half
#        and is taken to be 0 (16 bytes in all).
tree_reg:
    addi    a4, x0, 16
    beq     a2, a4, tree_reg_16
    addi    a4, x0, 8
    bne     a2, a4, trap_next           # neither: not understood
    BE      a4, 0, t3
    BE      a5, 4, t3
    jal     x0, tree_end
tree_reg_16:
    BE      a4, 4, t3
    BE      a5, 12, t3
tree_end:
    add     a4, a4, a5                  # a4 = the memory's end

#        From the top down: the loop-control stack, a guard page, the data
#        stack, a guard page, and the heap up to there.  The top is the
#        memory's end -- or the device tree, if that is in the memory (it is
#        then near its end, and must not be written over).
    bgeu    a1, a4, top_set
    addi    a4, a1, 0
top_set:
    srli    a4, a4, 12
    slli    a4, a4, 12                  # a whole number of pages
    addi    s8, a4, 0                   # s8 = loop-control stack top, grows down
    lui     t0, 0x10                    # 64 KiB of it
    sub     a4, a4, t0
    lui     t0, 0x1                     # the guard page above the data stack
    sub     a4, a4, t0
    addi    sp, a4, 0                   # sp = data-stack top, grows down
    lui     t0, 0x400                   # THE DATA STACK'S SIZE: 4 MiB
    sub     a5, a4, t0
    lui     t0, 0x1                     # the guard page below it
    sub     a5, a5, t0                  # a5 = that page = the heap's limit
    LA      t2, m_no_room
    bgeu    gp, a5, trap_next           # no room for a heap at all
    sw      a5, -4(gp)                  # the two cells: the heap's limit,
    sw      a4, -8(gp)                  # and the data-stack top

#        The guard pages: no reading or writing them, by physical memory
#        protection -- entries 0 and 1, each a page (NAPOT), locked so that
#        they hold for machine mode.  A CPU without it traps here, and that
#        trap is sent to guard_end: no guard pages then.
    LA      t0, guard_end
    csrw    mtvec, t0
    srli    t1, a5, 2
    ori     t1, t1, 0x1FF
    csrw    pmpaddr0, t1
    srli    t1, a4, 2
    ori     t1, t1, 0x1FF
    csrw    pmpaddr1, t1
    lui     t1, 0xA
    addi    t1, t1, -0x768              # 0x9898: locked, NAPOT, no access; twice
    csrw    pmpcfg0, t1
guard_end:
    LA      t0, trap
    csrw    mtvec, t0
    jal     x0, init_end

#        trap: say what happened and where, and exit with 1.  In a message a
#        byte of value 1 stands for mepc, 2 for mcause and 3 for mtval, each
#        written as 8 hex digits.  (init comes to trap_next too, with a
#        message of its own in t2.)
trap:
    csrr    t1, mcause
    LA      t2, m_overflow
    addi    t3, x0, 3
    beq     t1, t3, trap_next           # ebreak: a call, the RID stack full
    LA      t2, m_memory
    addi    t3, x0, 11
    beq     t1, t3, trap_next           # ecall: alloc, the heap full
    LA      t2, m_trap
    addi    t3, x0, 5
    beq     t1, t3, trap_guard          # a load,
    addi    t3, x0, 7
    bne     t1, t3, trap_next           # or a store, where it may not be:
trap_guard:
    lui     t3, 0x5
    add     t3, s10, t3                 # the two cells are below the heap base
    csrr    t4, mtval
    lui     t6, 0x1
    lw      t5, -4(t3)
    beq     t5, x0, trap_next           # (init has not set the cells yet)
    sub     t5, t4, t5
    bgeu    t5, t6, trap_guard_above
    LA      t2, m_stack_over            # in the page below the data stack
    jal     x0, trap_next
trap_guard_above:
    lw      t5, -8(t3)
    sub     t5, t4, t5
    bgeu    t5, t6, trap_next
    LA      t2, m_stack_under           # in the page above it
trap_next:
    lui     t0, 0x10000                 # UART base 0x10000000
    lbu     t3, 0(t2)                   # the message's next byte
    addi    t2, t2, 1
    beq     t3, x0, trap_exit
    addi    t4, x0, 4
    bgeu    t3, t4, trap_put            # a byte to write as it is
    csrr    t5, mepc
    addi    t3, t3, -1
    beq     t3, x0, trap_hex            # 1: where the trap was
    csrr    t5, mcause
    addi    t3, t3, -1
    beq     t3, x0, trap_hex            # 2: what kind it was
    csrr    t5, mtval                   # 3: the address or instruction at fault
trap_hex:
    addi    t6, x0, 8                   # 8 hex digits, the highest first
trap_digit:
    srli    t3, t5, 28
    slli    t5, t5, 4
    addi    t4, x0, 10
    bltu    t3, t4, trap_09
    addi    t3, t3, 7                   # A-F
trap_09:
    addi    t3, t3, 0x30
trap_wait:
    lbu     t4, 5(t0)                   # LSR
    andi    t4, t4, 0x20                # THR-empty bit
    beq     t4, x0, trap_wait
    sb      t3, 0(t0)
    addi    t6, t6, -1
    bne     t6, x0, trap_digit
    jal     x0, trap_next
trap_put:
    lbu     t4, 5(t0)
    andi    t4, t4, 0x20
    beq     t4, x0, trap_put
    sb      t3, 0(t0)
    jal     x0, trap_next
trap_exit:
    lui     t0, 0x100                   # SiFive finisher 0x100000
    lui     t1, 0x13
    addi    t1, t1, 0x333               # 0x00013333 = FAIL -> exit 1
    sw      t1, 0(t0)
trap_spin:
    jal     x0, trap_spin               # spin until QEMU exits
s_memory:
    .asciz  "memory"
m_overflow:
    .asciz  "fam: call stack overflow at \1\n"
m_memory:
    .asciz  "fam: out of memory at \1\n"
m_stack_over:
    .asciz  "fam: data stack overflow at \1\n"
m_stack_under:
    .asciz  "fam: data stack underflow at \1\n"
m_trap:
    .asciz  "fam: trap \2 at \1, address \3\n"
m_no_tree:
    .asciz  "fam: no device tree: a1 must point to one when the program starts\n"
m_no_memory:
    .asciz  "fam: the device tree does not say what memory there is\n"
m_no_room:
    .asciz  "fam: not enough memory\n"
    .balign 4, 0
init_end:
#fam ;

#fam : alloc
    lw      t3, 0(sp)                   # t3 = how many bytes are wanted
    addi    t0, t3, 3
    andi    t0, t0, -4                  # t0 = that, as whole cells
    bltu    t0, t3, alloc_fail          # more than there can be
    lui     t1, 0x5
    add     t1, s10, t1
    lw      t1, -4(t1)                  # the heap's limit: init's cell
    sub     t2, t1, gp                  # t2 = how many bytes are left
    bgeu    t2, t0, alloc_ok
alloc_fail:
    ecall                               # the trap handler: out of memory
alloc_ok:
    sw      gp, 0(sp)                   # where they are
    add     gp, gp, t0
#fam ;
