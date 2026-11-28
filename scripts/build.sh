#!/bin/sh

# to the repository's root, from wherever this is run
case $0 in */*) cd "${0%/*}/.." ;; *) cd .. ;; esac || exit 1

# use rv32i with zicsr
: "${CPU:=rv32,zicsr=true,m=false,a=false,f=false,d=false,c=false,\
zawrs=false,zfa=false,zfh=false,zfhmin=false,zcb=false,\
zcd=false,zcf=false,zcmp=false,zcmt=false,zifencei=false}"
: "${MEM:=128M}"

# fresh OUT IN... -- is OUT there, not empty, and newer than every IN?
fresh() {
        f_out=$1; shift
        for f_in; do [ "$f_in" -nt "$f_out" ] && return 1; done
        return 0
}

# compile OUT PROGRAM IN... -- make OUT by running PROGRAM over the INs.
# Skipped if OUT is fresh.
compile() {
        out=$1; program=$2; shift 2
        if fresh "$out" "$program" "$@"; then return 0; fi
        echo "Building $* → $out" >&2
        # A program that fails exits with 1, its message where its output
        # goes.  Show it, empty OUT so it is not taken for fresh, and stop.
        if ! run "$program" "$out" "$@"; then
                echo "build.sh: $out: error:" >&2
                cat "$out" >&2
                : > "$out"
                exit 1
        fi
}

# verify A B -- stop the build unless the files A and B are identical.
# bin/same, a fam program, compares them: it exits with 1 if they differ and
# writes nothing.  A note in bin/<A's name>.same says the check was made;
# then it is made again only when A, B or bin/same changes.
verify() {
        note=bin/${1##*/}.same
        if fresh "$note" bin/same "$1" "$2"; then return 0; fi
        echo "Verifying $1 = $2" >&2
        if ! run bin/same "$note" "$1" "$2"; then
                echo "ERROR: Build failed! Root of trust was tampered with?" >&2
                : > "$note"
                exit 1
        fi
        echo "$1 and $2 are identical" > "$note"
}

# the core, a minimal macro compiler, built by the seed from its hex
compile bin/fam   fam0.seed src/fam.fam0
cmp bin/fam0      fam0.seed
