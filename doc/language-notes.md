# Language notes (parked)

Notes from the design discussion about the language that will be built *on*
the macro system: operators and their precedence, number types, how types
mix, `bool`, pointers. None of it is being built yet. It is kept as input
for when the macro library is designed, and the choices in it are to be
tried out with working macros before any is fixed.

What is being built now is in [macro-core.md](macro-core.md). Where the two
disagree about tokens, that document is the current one.

## 1. The reader

**A. Whitespace** separates tokens and is otherwise ignored, newlines included.
Tokens do not need whitespace between them: `a+b`, `f(x)`, `if(x){`.

**B. Comments.** `//` to the end of the line, and `/* ... */`, which
may span lines and nests: `/* a /* b */ still a comment */`. An unclosed
block comment is an error at its `/*`.

**C. Names.** A letter or `_`, then letters, digits and `_`. Any length, case
matters. (The core's 8-byte limit does not apply: these live in the library's
own tables.)

**D. Numbers.** A number has one of eight types: `i8` `i16` `i32` `i64`
`u8` `u16` `u32` `u64`. A suffix says which; without one it is `i32`.

| Form | Example | Notes |
|---|---|---|
| decimal | `42`, `1_000_000` | the default; `_` allowed between digits |
| hex | `0x2A`, `0xFFFF_FFFFu32` | either case |
| binary | `0b1010u8` | |
| suffixed | `1234u64`, `7i8`, `0xFFu8` | the suffix follows the digits directly |
| character | `'a'`, `'\n'` | a `u8`; same escapes as strings |

A number that does not fit its type is an error. There is no negative
literal: `-1` is unary minus applied to `1`. So that the most negative value
can be written, a signed type accepts one more than its largest value
(`128i8`, which is how `-128i8` is read); see open question 2.

**E. Strings.** `"..."` on one line, with escapes `\n` `\t` `\r` `\0` `\\` `\"`
`\'` and `\xNN`. The reader only produces the token; what a string *is* at
runtime is decided later.

**F. Punctuation.** `(` `)` `{` `}` `[` `]` `,` `;` `::` `.`

**G. Operators** are the ones in section 2, matched longest first (`<<=`
before `<<` before `<`).

**H. Anything else** (a stray `@`, an unclosed string, a bad escape) is an
error at that byte.

## 2. Expressions

Precedence, tightest first. Each operator is rewritten to a call of the macro
named beside it, so `a + b * 2` becomes `add(a, mul(b, 2))`.

| Level | Operators | Macros | Groups |
|---|---|---|---|
| 1 | `f(x)` `a[i]` `a.b` | call as written, `index`, `field` | left |
| 2 | unary `-` `!` `~` `*` `&` | `neg` `not` `inv` `deref` `addr` | right |
| 3 | `as` | `cast` | left |
| 4 | `*` `/` `%` | `mul` `div` `rem` | left |
| 5 | `+` `-` | `add` `sub` | left |
| 6 | `<<` `>>` | `shl` `shr` | left |
| 7 | `&` | `and` | left |
| 8 | `^` | `xor` | left |
| 9 | `\|` | `or` | left |
| 10 | `==` `!=` `<` `>` `<=` `>=` | `eq` `ne` `lt` `gt` `le` `ge` | none |
| 11 | `&&` | `land` | left |
| 12 | `\|\|` | `lor` | left |
| 13 | `=` `+=` `-=` `*=` `/=` `%=` `<<=` `>>=` `&=` `^=` `\|=` | `set`, and `set` of the operation | right |

**I. Bitwise operators bind tighter than comparisons** (levels 7-9 above 10).
This is Rust's order, not C's: `a & mask == 0` means `(a & mask) == 0`.

**J. Comparisons do not chain.** `a < b < c` is an error, as in Rust.

**K. `!` is logical, `~` is bitwise**, as in C.

**L. `&&` and `||` short-circuit.** They need nothing special: macro
arguments are pasted as text, so `land(a, b)` only evaluates `b` if its body
gets that far.

**M. Compound assignment** rewrites to plain: `x += 1` becomes
`set(x, add(x, 1))`. The left side is written twice, so it must be free of
side effects.

**N. Parentheses** group; `(a + b) * c` becomes `mul(add(a, b), c)`.

**O. A call's arguments** are expressions separated by `,`. An argument may
also be a block `{ ... }`, passed through as text.

**P. Signedness comes from the type.** `<`, `>`, `<=`, `>=`, `>>`, `/`
and `%` are signed on `i` types and unsigned on `u` types. There is one
macro per operator (`lt`, not `lt` and `ltu`); it picks the code to emit from
the types of its operands. An unsuffixed number is `i32`, so the default is
signed.

**Q. `as` converts.** `x as u64` becomes `cast(x, u64)`. Its right side
is a type name, not an expression.

**R. `.` `[ ]` and unary `*` `&` are in from the start**, with the
precedence above. `index`, `field`, `deref` and `addr` get their meaning when
pointers, arrays and structs do.

**S. Trailing blocks.** A macro can be defined as taking a block last.
For those, the parentheses may be left out:

    while i < n { ... }              is    while(i < n, { ... })
    if a == b { ... } else { ... }   is    if(a == b, { ... }, { ... })

The parser knows which names these are because a macro is defined before it
is used. For such a name, everything up to the `{` is the argument, so a `{`
can never begin an expression. `else` is the one word allowed between two
blocks of the same call. It may be followed by a block, or by another `if`,
so `if a { } else if b { } else { }` is nested calls:
`if(a, { }, { if(b, { }, { }) })`.

## 3. Types in expressions (parked: for the library, later)

There are nine types: the eight number types of rule D, and `bool`.

**T. A comparison gives a `bool` (new).** So do `!`, `&&` and `||`, which
also require `bool` operands, as do the conditions of `if` and `while`.
An integer is never taken for a `bool`: write `if x != 0 { ... }`.

**U. An unsuffixed number takes the type of the other operand (new)** when
there is one, and is `i32` otherwise. In `x + 1` with `x: u64` the `1` is a
`u64`; in `x == 1` likewise. If it does not fit that type it is an error.

**V. Two operands of different types (new)** are brought to one type, as in
C, when no value can change by it:

| Operands | Result |
|---|---|
| same type | that type |
| both narrower than 32 bits, different | `i32` (every value of each fits) |
| narrower than 32 bits, and `i32` or `i64` | the wider one |
| `i32` and `i64` | `i64` |
| `u32` and `u64` | `u64` |
| any unsigned type, and a wider signed type | the signed one |

Anything else is an error, and needs `as`: a signed type with an unsigned
type that is as wide or wider (`i32` and `u32`, `i32` and `u64`, `i8` and
`u32`). Those are the mixes where C quietly turns -1 into a large number.

**W. Storing (new).** A value may be assigned, or passed, to a type that
holds every value of its own type. To a narrower type, or between signed and
unsigned, needs `as`.

**X. `bool` and integers convert only with `as` (new):** `b as i32` is 0 or
1; `x as bool` is not allowed (write `x != 0`).

## 4. Errors

Reported with the position of the offending byte: unknown character, unclosed
string, comment or bracket, number out of range for its type, unknown number
suffix, an operator with a missing operand, chained comparisons, mismatched
`)` `]` `}`. (Type errors, from rules T-X, are found later, by the
primitives, not by the reader or the parser.)

## 5. What the decisions above bring with them

- **Types are now part of the language, not a later addition.** With one
  untyped word, a macro like `add` could paste the same code every time.
  With eight number types, `add` has to know what it was given. The way to
  do that in a one-pass, macro-based compiler is a compile-time *type stack*
  kept alongside the code being emitted: each primitive looks at the types
  on top, checks them, emits the matching code, and leaves the result's
  type. The primitives are still few, but each is bigger than "paste this".
- **64-bit values are two words on this CPU.** Every arithmetic and
  comparison primitive needs a 64-bit version, and `i64`/`u64` values take
  two slots on the data stack.
- **This CPU has no multiply or divide instruction** (the build runs rv32i
  with `m=false`). `mul`, `div` and `rem` will be software routines, in
  32- and 64-bit, signed and unsigned forms.
- **The same digits read differently in the two languages.** `10` is ten
  here and sixteen in low-level fam. Agreed as intended.
- **Low-level fam is unaffected.** Hex words, `,`, `:` `:M` `:I` and
  `lib/*.fam1` as they are today keep working; these rules apply only where
  the new reader has taken over the source.

## Open questions

Needed for the reader and parser:

1. **Negative numbers.** Is a minus directly before a number part of the
   number (`-128i8` is one token's worth, and `128i8` is an error), or
   always the operator (`neg(128i8)`)? Proposal: part of the number.
2. **What follows `as`.** The parser has to know where a type ends.
   Proposal: zero or more `*`, then a name (`u64`, `*u8`, `**u32`).

Parked with section 3:

3. **Two operands of the same narrow type:** stay narrow and wrap (as
   drafted in rule V), or promote to `i32` as C does and let assignment
   narrow silently?
4. **Pointers:** whether `p + 1` moves by an element or a byte, `p[i]`,
   conversions, null.
