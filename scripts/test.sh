#!/bin/sh
# scripts/test.sh -- run the tests.  It needs what scripts/build.sh builds.
#
# test/tokens/NAME.fam    a file for the macro core to read
# test/tokens/NAME.expect what `tools/famc --tokens` is to write for it, on
#                         its standard output and standard error together,
#                         and then a line `exit N` with its exit code
#
# test/macro/NAME.fam     a file of the macro language
# test/macro/NAME.expect  what `tools/famc --expand` is to write for it:
#                         what it becomes, or what is wrong with it
#                         (test/macro/lib has files for them to name)
#
# test/run/NAME.fam1      a program, of either kind: compiled with
# test/run/NAME.fam       tools/famc (which finds test/run/lib too) and run
#                         on the default machine
# test/run/NAME.expect    what compiling and running it is to write, and
#                         then a line `exit N` with the exit code
#
#   scripts/test.sh --accept    write the .expect files from what is
#                               written now (look at the diff after)
#   scripts/test.sh [--accept] tokens|macro|run ...
#                               only the tests of those directories
#
# If the assembler is there, it also checks that every .fam0 and .fam1 that
# is made from a .S is what its .S gives.

# to the repository's root, from wherever this is run
case $0 in */*) cd "${0%/*}/.." ;; *) cd .. ;; esac || exit 1
[ -s bin/fam ] || { echo "test.sh: there is no bin/fam: run scripts/build.sh" >&2; exit 1; }

accept=
[ "${1-}" = --accept ] && { accept=1; shift; }
only=" $* "
# want DIR -- are the tests of test/DIR to be run?
want() { [ "$only" = "  " ] || case $only in *" $1 "*) true ;; *) false ;; esac; }
passed=0 failed=0

want tokens && for t_file in test/tokens/*.fam; do
        t_expect=${t_file%.fam}.expect
        t_out=$(tools/famc --tokens "$t_file" 2>&1; echo "exit $?")
        if [ -n "$accept" ]; then
                printf '%s\n' "$t_out" > "$t_expect"
        elif [ -f "$t_expect" ] && [ "$t_out" = "$(cat "$t_expect")" ]; then
                passed=$((passed + 1))
        else
                failed=$((failed + 1))
                echo "FAILED: $t_file" >&2
                printf '%s\n' "$t_out" | diff "$t_expect" - >&2
        fi
done
want macro && for t_file in test/macro/*.fam; do
        t_expect=${t_file%.fam}.expect
        t_out=$(tools/famc -L test/macro/lib --expand "$t_file" 2>&1; echo "exit $?")
        if [ -n "$accept" ]; then
                printf '%s\n' "$t_out" > "$t_expect"
        elif [ -f "$t_expect" ] && [ "$t_out" = "$(cat "$t_expect")" ]; then
                passed=$((passed + 1))
        else
                failed=$((failed + 1))
                echo "FAILED: $t_file" >&2
                printf '%s\n' "$t_out" | diff "$t_expect" - >&2
        fi
done

want run && for t_file in test/run/*.fam1 test/run/*.fam; do
        t_expect=${t_file%.fam1}; t_expect=${t_expect%.fam}.expect
        t_out=$(
                tools/famc -L test/run/lib -o tmp/test.bin "$t_file" 2>&1
                t_status=$?
                if [ $t_status -eq 0 ]; then
                        MEM=128M timeout 60 tools/q32 tmp/test.bin < /dev/null 2>&1
                        t_status=$?
                fi
                echo "exit $t_status"
        )
        if [ -n "$accept" ]; then
                printf '%s\n' "$t_out" > "$t_expect"
        elif [ -f "$t_expect" ] && [ "$t_out" = "$(cat "$t_expect")" ]; then
                passed=$((passed + 1))
        else
                failed=$((failed + 1))
                echo "FAILED: $t_file" >&2
                printf '%s\n' "$t_out" | diff "$t_expect" - >&2
        fi
done
rm -f tmp/test.bin
if [ -n "$accept" ]; then
        echo "wrote the .expect files"
        exit 0
fi

if [ "$only" = "  " ] && command -v riscv64-unknown-elf-as > /dev/null && command -v python3 > /dev/null; then
        for t_tool in tools/s2fam0.py tools/s2fam1.py; do
                if python3 "$t_tool" --check > /dev/null; then
                        passed=$((passed + 1))
                else
                        failed=$((failed + 1))
                        echo "FAILED: $t_tool --check" >&2
                        python3 "$t_tool" --check >&2
                fi
        done
fi

echo "$passed passed, $failed failed"
[ "$failed" -eq 0 ]
