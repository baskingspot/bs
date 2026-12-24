#!/bin/sh
# `zig build test-compile`: BS_CACHE_VERIFY=1 under `--listen=-`, as a
# build step runs it. The verifying child must not read the build runner's
# messages or write into the answers to them. Then an update of a source that
# changes while bs compiles it, which must still get one answer.
#   $1 bs  $2 scratch directory
set -eu
trap '' PIPE
unset ZIG_LOCAL_CACHE_DIR ZIG_GLOBAL_CACHE_DIR BS_CACHE BS_CACHE_VERIFY BS_CACHE_CHECK
bs=$(realpath "$1")
rm -rf "$2"
mkdir -p "$2"
cd "$2"

fail() {
    echo "bs --listen verify check failed: $1" >&2
    cat log >&2
    exit 1
}

for value in 1 2; do
    echo "export fn f() u8 { return $value; }" >a.zig
    # The runner sends `update`, then keeps the pipe open until it has its answer.
    mkfifo in
    BS_CACHE_VERIFY=1 BS_CACHE_CHECK=1 timeout 20 "$bs" build-obj a.zig --listen=- --cache-dir c <in >out 2>log &
    exec 3>in
    printf '\001\000\000\000\000\000\000\000' >&3
    until grep -q "0 differ" log || ! kill -0 $! 2>/dev/null || [ $value = 1 ]; do sleep 0.05; done
    printf '\000\000\000\000\000\000\000\000' >&3 || true
    exec 3>&-
    wait $! || fail "build $value: exit $?"
    rm in
    [ $value = 1 ] || grep -q "nodes compared with the edit build's, 0 differ" log || fail "build $value was not verified"
    [ "$(grep -ao "0\.17\.1" out | wc -l)" = 1 ] || fail "build $value: another compiler answered"
done

# bs has read a.zig when it opens b.zig, and reads it again to show the error.
rm -f in && mkfifo in b.zig
echo 'const b = @import("b.zig"); export fn f() u8 { return b.missing; }' >a.zig
timeout 20 "$bs" build-obj a.zig --listen=- --cache-dir c <in >out 2>log &
exec 3>in
printf '\001\000\000\000\000\000\000\000\000\000\000\000\000\000\000\000' >&3
exec 4>b.zig
rm b.zig
echo 'pub const present = 7;' >b.zig
echo 'const b = @import("b.zig"); export fn f() u8 { return b.present; }' >a.zig
cat b.zig >&4
exec 4>&-
wait $! || fail "a source changed: exit $?"
exec 3>&-
[ "$(grep -ao "0\.17\.1" out | wc -l)" = 1 ] || fail "a source changed: the answer starts twice"
grep -aq "b\.zig" out || fail "a source changed: no inputs in the answer"
! grep -aq "missing" out || fail "a source changed: the answer is about the old one"
