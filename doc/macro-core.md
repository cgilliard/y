# The macro core: tokens and how macros use them

This defines the three kinds of token the macro core reads (identifiers,
literals and punctuators) and what the core does with them. It is
deliberately small. It says nothing about operators' meanings, precedence,
types, or any particular macro such as `if` or `fn`: those belong to the
library that will be written with this, and notes on them are parked in
[language-notes.md](language-notes.md).

Where there is a real choice still to try out, it is marked **Option** and
listed again at the end.

**What is built so far:** sections 0 to 3, in `lib/macro.S`: the tokens,
macro definitions and calls (block parameters and the calls without
parentheses among them), and the errors. `tools/famc` compiles `.fam`
files; `tools/famc --expand FILE.fam` writes what a file becomes, and
`--tokens` its tokens. `scripts/test.sh` checks all three against
`test/tokens/`, `test/macro/` and `test/run/`. Section 4 is what is not
built.

## 0. Files

There are two kinds of source file, told apart by extension:

| Extension | What it is | Read by |
|---|---|---|
| `.fam` | the macro language, defined here | the macro core |
| `.fam1` | low-level fam: hex words and `:` `:M` `:I` definitions | the fam core, as today |

(`.fam0`, hex bytes, is the stage before: what `fam0.seed` compiles.)

A file is wholly one or the other. `tools/famc` puts a line before every
`.fam` file in the input, `fam: c LENGTH NAME`, giving its length and its
name. `fam:` is the macro core's one word: it reads the whole file by the
rules below, and leaves what the file has become, which is low-level fam,
for the fam core to read before it goes on with the rest of the input.
Machine code can only be written in `.fam1` files; a `.fam` file uses
those words by name. A file of either kind may `use` files of either kind.

Two things follow for `.fam` files:

- `use` statements in them are read by the macro core, since the fam core's
  own `use` word never sees the file. They are written the same way.
- `tools/famc`, which scans files for `use` statements to find
  dependencies, has to skip `/* ... */` comments there as well as `//`.

  It looks only for `use` followed by a path, outside comments and
  strings, and the path must be written without spaces in it.

## 1. Tokens

Source is a sequence of tokens. **Whitespace** (space, tab, newline, carriage
return) and **comments** separate tokens and are otherwise dropped. Tokens do
not need whitespace between them: `f(x)`, `a+b`, `if(x){`.

Comments are `//` to the end of the line, and `/* ... */`, which may span
lines and nests.

### Identifiers

A letter or `_`, followed by any number of letters, digits and `_`. Case
matters. There is no length limit in the macro core itself.

### Literals

| Kind | Examples | Rule |
|---|---|---|
| decimal | `42` `1_000_000` | digits, `_` allowed between them |
| hex | `0x2A` `0xFFFF_FFFF` | `0x`, then hex digits of either case |
| binary | `0b1010` | `0b`, then `0` and `1` |
| character | `'a'` `'\n'` | one byte |
| string | `"hello\n"` | on one line |

A number may be followed directly by a **suffix**, which is an identifier:
`1234u64`, `7i8`, `0xFFu8`. The macro core does not know what any suffix
means. It keeps the suffix as part of the token and passes it along.

A `_` belongs to the digits only when a digit follows it; otherwise it
begins the suffix. `0x` and `0b` are lower case, and must have a digit
after them. A digit from 2 to 9 straight after binary digits is an error
rather than a new token.

Escapes in characters and strings: `\n` `\t` `\r` `\0` `\\` `\"` `\'` `\xNN`.

### Punctuators

Seven have meaning to the macro core: the brackets and separators, and
the `...` of a parameter that takes the arguments that are left.

    (  )  {  }  ,  ;  ...

The rest are recognised as tokens and passed through untouched. The core
gives them no meaning; they are there so the library can.

    [  ]  .  ::  :  ->
    +  -  *  /  %  &  |  ^  ~  !  <  >  =
    <<  >>  &&  ||  ==  !=  <=  >=
    +=  -=  *=  /=  %=  &=  |=  ^=  <<=  >>=

The longest match wins: `<<=` is one token, not `<<` then `=`; and `<>=`
is `<` then `>=`.

This list is a table in the reader, and adding to it later is a small
change: `++` would be one more entry. The one thing to watch is that a new
punctuator changes how existing text is split wherever its characters
already stood together: with `++` in the table, `a++b` stops being `a` `+`
`+` `b`.

### Parameters

`$` followed directly by an identifier, as in `$x`, is a parameter token.
It is only allowed inside a macro's body.

### Anything else

A byte that starts no token (`@`, `#`, a `$` with no name after it, a
control character), an
unclosed string or block comment, or a bad escape is an error at that byte.

## 2. How macros use tokens

### Balanced sequences

Wherever the core has to find the end of something, it counts brackets:
`(` `)`, `[` `]` and `{` `}` must pair up and nest properly. What is inside
a string, a character or a comment is never counted.

### Defining

    macro name(p1, p2) { body }

- `name` and the parameters are identifiers. There may be no parameters:
  `macro name() { body }`.
- In the body, a parameter is written with `$` before its name: parameter
  `p1` is `$p1`. An identifier without `$` is never a parameter, so a
  parameter cannot be confused with a word or macro of the same name.
- `body` is any balanced sequence of tokens. It is stored as tokens, not
  expanded, and not checked beyond being balanced.
- A macro must be defined before it is used. Defining a name twice is an
  error.
- `macro` is only this at the top of a file. In what a macro call becomes
  it is a name like any other.

The last parameter may be written with `...` after it, and then takes all
the arguments that are left, however many, including none:

    macro name(p1, rest...) { body }
    macro name(all...) { body }

A parameter written in braces is a **block parameter**: its argument is a
`{ ... }` block. Block parameters come after the others, and one may have a
word before it, which is then to be written before its block in a call:

    macro while(condition, {body}) { ... }
    macro if(condition, {then}, else {otherwise}) { ... }

In the body they are `$body`, `$then`, `$otherwise`, like any parameter. A
macro cannot have both a `...` parameter and block parameters.

### Calling

    name(arg1, arg2)

- An identifier that names a macro, followed by `(`, is a call. Followed by
  anything else it is an error. (A macro with no parameters is still called
  with `()`.) The `(` must be in the same piece of text as the name: a
  body that ends with a macro's name does not call it with what comes after
  the call of that body.
- Arguments are balanced sequences, separated by the commas that are not
  inside any bracket. So `f(a, g(b, c), { x; y })` has three arguments.
- An argument may be empty. The number of arguments must equal the number
  of parameters; or, for a macro whose last parameter has `...`, be at
  least the number of parameters before it.
- With nothing between the parentheses, `f()`, there are no arguments;
  except that for a macro of exactly one parameter it is that one
  argument, empty.

A macro with block parameters can be called in two more ways. Its blocks
may be written after the parentheses, and then the parentheses may be left
out as well:

    while(x, { a })        all in the parentheses
    while (x) { a }        the block after them
    while x { a }          and no parentheses

- Without parentheses, the arguments are what is before the first `{` that
  is in no bracket, split at commas as usual. So such an argument cannot
  itself begin with a block. If what follows the name begins with `(`, that
  is the parentheses of the call: `while (a) b { }` is not a call with the
  argument `(a) b`.
- A block parameter with no word before it must have its block.
- One with a word may be left out, and then has nothing in it:
  `if c { t }` and `if c { t } else { e }` are both calls of the `if` above.
- For the last parameter, if it has a word, a call of a macro may stand
  where the block would: `if a { x } else if b { y } else { z }`. That call
  is the argument, whole.

### Expanding

1. Each parameter token in the body (`$p1`) is replaced by the tokens of
   the matching argument. This is done token by token: an
   argument can never join with its neighbours to form a new token, and
   nothing inside a string is replaced.
2. The result is read again from its start, so macro calls in it, including
   ones that came from arguments, are expanded in turn.

A parameter written with `...` can be used in a body in three ways:

- **As `$rest...` and a block,** the block's tokens are read once for each
  argument, with `$rest` inside the block standing for that one argument:

      macro sum(first, rest...) { $first $rest...{ $rest plus } }

      sum(1, 2, 3)     becomes     1 2 plus 3 plus
      sum(1)           becomes     1

- **As `$rest` alone,** it is its arguments one after another, with nothing
  between them. (The commas that were between them in the call are not
  tokens of anything.)

- **As `$rest` being the whole of an argument of a call,** each of its
  arguments is an argument of that call. This is how they are passed on:

      macro log(level, rest...) { write($level, $rest) }

      log(1, 2, 3)     calls     write(1, 2, 3)
      log(1)           calls     write(1)

  Only when the argument is `$rest` and nothing else: in `f(x $rest)` there
  is one argument, in which `$rest` is its arguments one after another.

Arguments are not expanded before they are substituted. An argument a body
never mentions is never read, and one it mentions twice is read twice.

A macro that calls itself, directly or through others, would never finish.
The depth is limited: what is being read (a file, bodies, arguments) and
the arguments of the calls being expanded are kept on a stack of 256 KiB,
some thousands of calls deep, and when it is full that is an error.

### What is left

Once nothing more expands, the tokens that remain are handed to the fam
core, one at a time, in order:

| Token | Becomes |
|---|---|
| identifier | the fam word of that name. It must be defined, and so at most 8 bytes long; and it cannot be one that reads as a hex number in capitals (`ADD`, `BEEF`), which the fam core takes for the number. |
| number without a suffix | that value, on the compile-time stack, exactly as a hex literal in low-level fam. It must fit in 32 bits. |
| `{` and `}` | nothing: they only group |
| `;` | nothing: it only separates |
| anything else | an error, at that token |

So a macro body, in the end, is made of fam words. The words themselves,
anything written as hex, stay in `.fam1` files and are used here by name:

    macro add(a, b) { $a $b plus }     // `plus` is a word defined in a .fam1 file

Whether a name is defined is looked at when the fam core comes to it, not
before: by then it has compiled everything the file has before the name.

Numbers with a suffix, characters, strings and the pass-through
punctuators mean nothing to the fam core, so they are errors if they are
still there at the end. They exist to be consumed by macros, which needs
more than substitution can do; see **Option (d)**.

## 3. Errors

The fam core underneath reports `? src XXXXXXXX` and no more. That is not
enough here. The macro core reports the first error it finds, in full, and
stops; it does not try to carry on and find others.

    tmp/x.fam:2:11: error: expected ')' to close the '(' at 2:4

- The form is `file:line:column: error: message`, one line, and nothing
  else is written. The exit code is 1 and no output binary is made.
- Line and column count from 1. A column is a byte: a tab is one column.
- The position is that of the first byte of the token that is wrong, in the
  file where that token is written. So for a mistake inside a macro's body
  it is a place in the body, and for one in an argument it is a place in
  the call. (Saying both, as clang does with "in expansion of macro", and
  showing the source line with a caret under it, come later.)
- The macro core writes the message itself. For that it has to know the
  names of the files and where each begins in what it is given, so
  `tools/famc` will mark the start of every file in the input.

The messages. `X` stands for the token or name concerned:

| When | Message |
|---|---|
| a byte that starts no token | `unexpected character 'X'` |
| a string or character with no closing quote on its line | `unterminated string`, `unterminated character` |
| a `/*` with no matching `*/` | `unterminated comment` |
| an escape that is not one of those listed | `unknown escape '\X'` |
| `\x` without two hex digits after it | `expected two hex digits after '\x'` |
| `0x` or `0b` with no digit after it | `expected hex digits after '0x'`, `expected binary digits after '0b'` |
| a digit from 2 to 9 in a binary number | `invalid digit 'X' in a binary number` |
| a `$` with no name after it | `expected a name after '$'` |
| a character literal that is not one byte | `a character literal is one byte` |
| a closing bracket with no opening one | `unmatched 'X'` |
| the text ends, or a bracket of another kind closes, before a bracket is closed | `expected 'X' to close the 'X' at LINE:COLUMN` |
| `macro` not followed by a name | `expected a name after 'macro'` |
| no `(` after the name in a definition | `expected '(' after the macro's name` |
| a parameter list that is not names with commas between | `expected a parameter's name`, `expected ',' or ')'` |
| `...` anywhere but after the last parameter | `only the last parameter can have '...'` |
| two parameters with one name | `parameter 'X' is named twice` |
| no `{` after the parameter list | `expected '{' to begin the macro's body` |
| a name that is already a macro | `macro 'X' is already defined` |
| a macro's name with no `(` after it | `expected '(' after macro 'X'` |
| too few or too many arguments | `wrong number of arguments for macro 'X': expected N, got M` (`expected at least N` for one with `...`) |
| `$X` in a body where the macro has no parameter `X`, or outside any body | `'$X' is not a parameter of this macro`, `'$X' is only allowed in a macro's body` |
| `$X...` in a body with no block after it, or for a parameter without `...` | `expected '{' after '$X...'`, `'$X' is not a parameter with '...'` |
| a block parameter not written `{name}` | `expected a parameter's name after '{'`, `expected '}' after the block parameter's name` |
| an ordinary parameter after a block parameter | `a parameter after a block parameter must be a block parameter too` |
| a block parameter in a macro with `...` | `a macro with a '...' parameter cannot have block parameters` |
| a call without its block, or without parentheses and with no `{` | `expected '{' after the arguments of macro 'X'` |
| after the word of a block parameter, neither a block nor (for the last parameter) a macro's call | `expected '{' after 'X'` |
| expansion nested too deeply | `macro expansion is too deep (in macro 'X')` |
| `use` not followed by a path | `expected a path after 'use': file::name or file::*` |
| a path of one name | `a use statement names a file and something in it: file::name or file::*` |
| something else where `::` or `;` should be | `expected '::' or ';' in a use statement` |
| `use file::name;` where `name` is neither a macro nor a fam word | `'X' is not defined` |
| a name left at the end that is not a fam word | `'X' is not defined` |
| a number left at the end that is too large | `X does not fit in 32 bits` |
| any other token left at the end | `'X' has no meaning here` |

Errors from the fam core itself, in `.fam1` files, stay as they are: `? src XXXXXXXX`, with `tools/famc` adding the file and line.

## 4. Options to try

These are the places where I would rather try both with a working core than
decide on paper.

- **(a) Runaway expansion** is limited by depth, as above. A macro calling
  itself is only useful once a macro can choose when to stop, which is (d).
- **(d) Macros that look at their arguments.** Substitution alone cannot
  tell `7i8` from `7u64`, count arguments, or choose between two
  expansions. The library will need some compile-time conditionals for
  that. What form they take is the first design question after the core
  works.
- **(f) Infix,** rewriting `a + b` to `add(a, b)`. Also wanted, also later;
  the punctuators are already tokens so that nothing in section 1 has to
  change for it.
