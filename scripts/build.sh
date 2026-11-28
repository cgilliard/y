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
	[ -z "$BUILD_ALL" ] && [ -s "$1" ] || return 1
        f_out=$1; shift
        for f_in; do [ "$f_in" -nt "$f_out" ] && return 1; done
        return 0
}

# run PROGRAM OUT IN... -- run PROGRAM under QEMU with the INs, one after
# another, as what it reads from the serial port; what it writes is OUT.
# $input, if set, is more for QEMU's command line, for this run only.
# Its exit status is the program's.  bin/build.in is where the input is put
# together; it is left there.
run() {
        r_program=$1; r_out=$2; shift 2
        # the input ends with 4 0x04;
        [ -s bin/end.bin ] || printf '\004\004\004\004' > bin/end.bin
        cat "$@" bin/end.bin > bin/build.in
        qemu-system-riscv32 \
                -machine virt -m "$MEM" -cpu "$CPU" \
                -display none -bios none \
                -chardev file,id=ser0,path="$r_out",input-path=bin/build.in \
                -serial chardev:ser0 $input \
                -device loader,file="$r_program",addr=0x80000000
        r_status=$?; input=
        return $r_status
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

compile bin/fam0	fam0.seed	src/fam0.fam0
cmp	bin/fam0	fam0.seed || exit 1;
compile bin/fam		bin/fam0	src/fam.fam0
