#!/bin/sh
# shellcheck disable=SC2086 # $args and $cmd are argument lists, split on purpose
# shellcheck disable=SC2016 # $ in the sed and grep patterns is x86 assembly, not the shell's
# `zig build test`: an executable with C sources, or with objects and libc,
# through the cache (src/bs2/compile_tests/edits.zig has objects without
# libc). The objects are link-only inputs: each build, edited in a scratch
# copy, must give the bytes of a build without the cache, and edit builds
# check themselves against full builds (BS_CACHE_VERIFY, BS_CACHE_CHECK).
# C sources' objects are link inputs the same way.
#   $1 bs  $2 upstream zig  $3 test/link_input  $4 scratch directory
#   $5 the part to check, each its own build step, so that they run at once:
#      c-sources, lc-objects, shared, shared-objects
#   $6 a global cache holding std's ZIR, which the empty one starts from
set -eu
unset ZIG_LOCAL_CACHE_DIR ZIG_GLOBAL_CACHE_DIR BS_CACHE BS_CACHE_VERIFY BS_CACHE_CHECK
rm -rf "$4"
mkdir -p "$4"
bs=$(realpath "$1") zig=$2 src=$(realpath "$3") work=$(realpath "$4") part=$5
mkdir -p "$work/global/bs"
cp -r "$6/bs/zir" "$work/global/bs"
cd "$work"
cp "$src"/libc.c "$src"/libc_main.zig "$src"/copy.c "$src"/asm_main.zig "$src"/asm.h "$src"/asm_cpp.S "$src"/asm_plain.s .
export BS_ZIG="$zig"

fail() {
    echo "bs link input cache check failed: $1" >&2
    [ -f log ] && cat log >&2
    exit 1
}

# $1 what the build must say (BS_CACHE_TIMING), $2 what the program
# prints; the build's log stays in cached.log. The build without the cache
# runs once per set of inputs: a build that changed none compares with the
# last one's bytes.
build() {
    BS_CACHE_TIMING=1 BS_CACHE_CHECK=1 BS_CACHE_VERIFY=1 "$bs" $args --cache-dir local --global-cache-dir global -femit-bin=main >log 2>&1 || fail "$1"
    cp log cached.log
    grep -qF -- "$1" log || fail "expected '$1'"
    full=full-$( (echo "$args"; cat ./*.zig ./*.c ./*.h ./*.S ./*.s ./*.o ./*.a ./*.so 2>/dev/null) | sha256sum | cut -c1-16)
    [ -f "$full" ] || BS_CACHE=off "$bs" $args --global-cache-dir global -femit-bin="$full" >log 2>&1 || fail "$1: without the cache"
    cmp -s main "$full" || fail "$1: the output differs from a build without the cache"
    ./main >out 2>&1 || fail "$1: the program failed"
    grep -qF -- "$2" out || fail "$1: the program printed '$(cat out)'"
}

# Whether the last build was a lazy edit build, which links from the
# manifest: not after its objects changed, which may need what the last
# build did not generate.
lazy() {
    grep -qF "from the manifest" cached.log || fail "$1: expected a lazy edit build"
}
eager() {
    ! grep -qF "from the manifest" cached.log || fail "$1: expected an eager edit build"
}

case $part in
c-sources)
# C sources: their records' objects are the link inputs. An edited source
# keeps its object's path, so the build must not take the old object for
# the last build's while Clang compiles the new one.
args="build-exe libc_main.zig libc.c -lc"
# A cold first build: the global cache has no donor yet.
build "cache: recorded" "x=21 twice=42"
build "not relinking" "x=21 twice=42"
sed -i 's/x=%d/X=%d/' libc.c
# Only the C changed: once Clang is done, its object relinks with the
# last build's atoms.
build "1 link inputs changed and nothing else; relinked" "X=21 twice=42"
build "not relinking" "X=21 twice=42"
# Touched, not changed: the record hits, and the link is the last one.
touch libc.c
build "not relinking" "X=21 twice=42"
# The C edit's relink bound the extern slots again without recording
# them: the next edit build replays eagerly, which records them, rather
# than fail a lazy link first; the one after it is lazy.
sed -i 's/return 2 \* x/return 3 * x/' libc_main.zig
build "replaying eagerly: the last relink bound the extern slots" "X=21 twice=63"
eager "a Zig edit after a C edit's relink"
if grep -qF "UndefinedSymbol" cached.log; then fail "a Zig edit after a C edit's relink tried a lazy link"; fi
sed -i 's/return 3 \* x/return 2 * x/' libc_main.zig
build "inputs changed, first $work/libc_main.zig" "X=21 twice=42"
lazy "a second Zig edit after a C edit's relink"

# Assembly: `.S` records its include from the depfile; `.s` has none, so
# its record holds the source alone, and an edit to either compiles again
# and relinks.
args="build-exe asm_main.zig asm_cpp.S asm_plain.s"
build "cache: recorded" "42 42"
build "not relinking" "42 42"
sed -i 's/imul %rsi, %rax/imul %rsi, %rax\n\tadd $1, %rax/' asm_plain.s
build "1 link inputs changed and nothing else; relinked" "42 43"
sed -i 's/ASM_ADD 40/ASM_ADD 50/' asm.h
build "1 link inputs changed and nothing else; relinked" "52 43"

# A C edit relinks from the manifest, with the Zig code's extern slots
# bound again as a full build binds them: a data, a thread-local and a
# function extern that move within their sections. It builds when a slot
# moves to or from what is not an object's (a C fmod before compiler_rt's),
# when the C needs more or fewer compiler_rt functions or imports than the
# last build's (a full build would generate or drop them), or when a
# declaration's data names C's data without a slot.
cat >crelink.c <<'C'
int c_pad = 1;
int c_y = 7;
__thread int c_tls = 5;
long c_fn(long x) { return x + 1; }
C
cat >crelink.zig <<'ZIG'
const std = @import("std");
extern var c_y: c_int;
extern threadlocal var c_tls: c_int;
extern fn c_fn(c_long) c_long;
extern fn fmod(f64, f64) f64;
pub fn main() void {
    std.debug.print("y={d} tls={d} fn={d} fmod={d}\n", .{ c_y, c_tls, c_fn(2), fmod(7, 3) });
}
ZIG
args="build-exe -lc crelink.zig crelink.c"
build "" "y=7 tls=5 fn=3 fmod=1"
sed -i 's/x + 1/x + 2/' crelink.c
build "1 link inputs changed and nothing else; relinked" "y=7 tls=5 fn=4 fmod=1"
sed -i 's/^int c_y/int c_w = 3;\nint c_y/; s/^__thread int c_tls/__thread int c_tls0 = 1;\n__thread int c_tls/' crelink.c
build "1 link inputs changed and nothing else; relinked" "y=7 tls=5 fn=4 fmod=1"
echo 'double fmod(double a, double b) { (void)a; (void)b; return 42; }' >>crelink.c
build "not relinking: a changed object binds an extern" "y=7 tls=5 fn=4 fmod=42"
sed -i 's/x + 2/(long)((__float128)x * 2) - x + 1/' crelink.c
build "not relinking: the changed objects need other" "y=7 tls=5 fn=3 fmod=42"
sed -i 's/(long)((__float128)x \* 2) - x + 1/x + 2/' crelink.c
build "not relinking: the changed objects need other" "y=7 tls=5 fn=4 fmod=42"
sed -i '1i #include <stdio.h>\n#include <stdlib.h>' crelink.c
echo 'void c_env(void) { puts(getenv("HOME") ? "home" : "none"); }' >>crelink.c
build "not relinking: the changed objects need other" "y=7 tls=5 fn=4 fmod=42"
sed -i 's/x + 2/x + 3/' crelink.c
build "1 link inputs changed and nothing else; relinked" "y=7 tls=5 fn=5 fmod=42"
sed -i '/c_env/d' crelink.c
build "not relinking: the changed objects need other" "y=7 tls=5 fn=5 fmod=42"
sed -i 's/x + 3/(long)((__float128)x * 2) - x + 1/' crelink.c
build "" "y=7 tls=5 fn=3 fmod=42"
sed -i 's/^pub fn main/var y_ptr: *c_int = \&c_y;\npub fn main/; s/c_y, c_tls/y_ptr.*, c_tls/' crelink.zig
build "" "y=7 tls=5 fn=3 fmod=42"
sed -i 's/- x + 1/- x + 2/' crelink.c
build "not relinking: UndefinedSymbol" "y=7 tls=5 fn=4 fmod=42"

# -lc alone: a lazy edit links from the manifest by number, and binds a
# function's constant's glibc addresses as the slots.
cat >lc.zig <<'ZIG'
const std = @import("std");
extern fn strlen([*:0]const u8) usize;
extern fn abs(c_int) c_int;
pub fn main() void {
    var i: usize = 0;
    _ = &i;
    const fns = [_]*const fn (c_int) callconv(.c) c_int{&abs};
    std.debug.print("lc {d} {d}\n", .{ fns[i](-3), strlen("four") });
}
ZIG
args="build-exe -lc lc.zig"
rm -rf local
build "" "lc 3 4"
rm main
build "no input changed; relinked" "lc 3 4"
sed -i 's/fns\[i\](-3)/fns[i](-5)/' lc.zig
build "inputs changed, first $work/lc.zig" "lc 5 4"
lazy "-lc: a function's constant changed"

# A library of C only: an unchanged build keeps the archive and takes the
# objects from the batch summary, and a header edit after it still
# compiles again and writes the archive. The wait makes the files older
# than the racy window, so that the first build writes the summary: a
# ctime cannot be set back.
printf '#define LIBV 1\n' >libv.h
printf '#include "libv.h"\nint libv_a(void) { return LIBV; }\n' >libv_a.c
printf '#include "libv.h"\nint libv_b(void) { return LIBV + 1; }\n' >libv_b.c
sleep 2.1
clib() { BS_CACHE_TIMING=1 "$bs" build-lib libv_a.c libv_b.c --cache-dir local --global-cache-dir global -femit-bin=libv.a >log 2>&1 || fail "C library: $1"; }
clib "first build"
first=$(stat -c %i libv.a)
clib "no change"
[ "$(stat -c %i libv.a)" = "$first" ] || fail "C library: an unchanged build wrote the archive"
grep -qF "cache: 2 C objects from the batch summary" log || fail "C library: an unchanged build did not use the batch summary"
sed -i 's/LIBV 1/LIBV 7/' libv.h
clib "header edit"
objdump -d libv.a | grep -A4 '<libv_a>:' | grep -qF '$0x7' || fail "C library: the header edit is not in the archive"
rm libv.a
clib "archive deleted"
[ -f libv.a ] || fail "C library: a deleted archive was not written"
;;

lc-objects)
# -lc with objects: a C object's glibc imports, its reference to a Zig
# export, and the executable's copies of glibc data that GCC's -fPIE reads
# PC-relative.
args="build-exe -lc -target x86_64-linux-gnu libc_main.zig libc.o copy.o"
lc_objects() {
    "$zig" cc -fPIC -c libc.c -o libc.o
    gcc -fPIE -c copy.c -o copy.o
}
if command -v gcc >/dev/null; then
    lc_objects
    build "no manifest" "x=21 twice=42"
    rm main
    build "no input changed; relinked" "x=21 twice=42"
    # Lazy, though std.start's `@export(&main, ...)` depends on `main`.
    sed -i 's/c_fmt(21)/c_fmt(22)/' libc_main.zig
    build "inputs changed, first $work/libc_main.zig" "x=22 twice=44"
    lazy "-lc: the Zig code changed"
    sed -i 's/x=%d/X=%d/' libc.c
    lc_objects
    # Only the object changed: it relinks with the last build's atoms.
    build "1 link inputs changed and nothing else; relinked" "X=22 twice=44"
fi
;;

shared | shared-objects)
# Shared libraries: link-only inputs too, after the objects. A relink
# parses them again for the dynamic tables; a changed one replays eagerly.
cp "$src"/shared.c "$src"/shared.map "$src"/shared_main.zig "$src"/shared_user.c .
so() {
    "$zig" cc -shared -fPIC shared.c -Wl,--version-script=shared.map -Wl,-soname,libshared.so -o libshared.so
}
cat >so_main.zig <<'ZIG'
const std = @import("std");
extern fn shared_get() c_int;
extern fn shared_twice(x: c_int) c_int;
pub fn main() void {
    std.debug.print("{d} {d}\n", .{ shared_get(), shared_twice(21) });
}
ZIG
so
;;
*)
    fail "unknown part '$part'"
    ;;
esac

case $part in
shared)
# Without objects: the numbered relink.
args="build-exe -lc -lshared -L. so_main.zig"
build "no manifest" "42 42"
build "not relinking" "42 42"
rm main
build "no input changed; relinked" "42 42"
sed -i 's/shared_twice(21)/shared_twice(22)/' so_main.zig
build "inputs changed, first $work/so_main.zig" "42 44"
lazy ".so: the Zig code changed"
sed -i 's/shared_twice(22)/shared_twice(23)/' so_main.zig
BS_CACHE_TIMING=1 "$bs" $args --cache-dir local --global-cache-dir global -femit-bin=main >cached.log 2>&1 || fail ".so: an edit without verifying"
lazy ".so: an edit without verifying"
mv main edited
BS_CACHE_TIMING=1 "$bs" $args --cache-dir local --global-cache-dir global -femit-bin=main >log 2>&1 || fail ".so: a relink from the log"
grep -qF "no input changed; relinked" log || fail ".so: expected a relink from the log"
cmp -s main edited || fail ".so: the relink from the log differs from the edit build's output"
# The same symbols, other code.
sed -i 's/return 2 \* x/return x + x/' shared.c
so
build "inputs changed, first $work/libshared.so" "42 46"
eager ".so: the library changed"
# A library that no longer defines a name the Zig code imports.
sed -i 's/^int shared_twice.*$//; s/global: shared_twice;//' shared.c shared.map
so
if BS_CACHE_TIMING=1 BS_CACHE_CHECK=1 "$bs" $args --cache-dir local --global-cache-dir global -femit-bin=main >log 2>&1; then
    fail ".so: a dropped symbol linked"
fi
grep -qF "shared_twice" log || fail ".so: the error does not name the dropped symbol"
! grep -qiE "panic|unreachable" log || fail ".so: a dropped symbol crashed bs"
# A library of 1 MiB or more, older than the racy window, is recorded by
# its stat, unread: touching it is a change, and so is a new library.
cp "$src"/shared.c "$src"/shared.map .
echo 'char shared_pad[1 << 21] = {1};' >pad.c
big() {
    "$zig" cc -shared -fPIC shared.c pad.c -Wl,--version-script=shared.map -Wl,-soname,libshared.so -o libshared.so
    sleep 2.1 # Older than the racy window.
}
big
build "inputs changed, first $work/libshared.so" "42 46"
build "not relinking" "42 46"
touch libshared.so
sleep 2.1
build "inputs changed, first $work/libshared.so" "42 46"
eager ".so by its stat: the library was touched"
sed -i 's/^int shared_twice.*$//; s/global: shared_twice;//' shared.c shared.map
big
if BS_CACHE_TIMING=1 BS_CACHE_CHECK=1 "$bs" $args --cache-dir local --global-cache-dir global -femit-bin=main >log 2>&1; then
    fail ".so by its stat: a dropped symbol linked"
fi
grep -qF "shared_twice" log || fail ".so by its stat: the error does not name the dropped symbol"
;;

shared-objects)
# With objects: the keyed relink, whose C object reads the library's data
# PC-relative (GCC's -fPIE), so the executable copies it.
if command -v gcc >/dev/null; then
    gcc -fPIE -c shared_user.c -o shared_user.o
    args="build-exe -lc -lshared -L. shared_main.zig shared_user.o"
    build "no manifest" "42 143 42 143"
    rm main
    build "no input changed; relinked" "42 143 42 143"
    sed -i 's/shared_twice(21)/shared_twice(22)/' shared_main.zig
    build "inputs changed, first $work/shared_main.zig" "42 143 44 143"
    lazy ".so with objects: the Zig code changed"
    sed -i 's/return 2 \* x/return x + x/' shared.c
    so
    build "inputs changed, first $work/libshared.so" "42 143 44 143"
    eager ".so with objects: the library changed"
fi
;;
esac
