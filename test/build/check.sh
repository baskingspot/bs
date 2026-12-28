#!/bin/sh
# `zig build test-build`: `bs build` on a copy of test/build/hello, for what
# needs upstream's build runner at the other end of the protocol. What bs
# answers it is in src/compile_tests/driver.zig.
#   $1 bs  $2 test/build/hello  $3 scratch directory
set -eu
unset ZIG_LOCAL_CACHE_DIR ZIG_LIB_DIR
bs=$(realpath "$1") work=$3
rm -rf "$work"
mkdir -p "$work"
cp -r "$2" "$work/hello"
work=$(realpath "$work")
cd "$work/hello"
# The build runner that runs this is the same program as the one bs would
# compile (`zig build test-tools` has it do so).
case $(readlink "/proc/$PPID/exe") in
*/maker) BS_BUILD_RUNNER=$(readlink "/proc/$PPID/exe") && export BS_BUILD_RUNNER ;;
esac
sed -i 's/^pub fn build(.*/&\n    std.debug.print("configured\\n", .{});/' build.zig

fail() {
    echo "bs build check failed: $1" >&2
    [ -f "$work/log" ] && cat "$work/log" >&2
    exit 1
}
expect() { grep -qF -- "$1" "$work/log" || fail "expected '$1'"; }
refuse() { if grep -qF -- "$1" "$work/log"; then fail "unexpected '$1'"; fi; }
build() { "$bs" build "$@" >"$work/log" 2>&1 || fail "bs build $*"; }

# The configurer, the static library, which asks for LLVM and so goes to
# upstream zig, the others, the install.
build --summary all
expect "configured"
expect "answer (-fllvm)"
refuse "hello ("
[ "$(./zig-out/bin/hello x 2>&1)" = "hello 1" ] || fail "zig-out/bin/hello prints 'hello 1'"
nm -D zig-out/lib/libshared.so | grep -q hello_generated || fail "libshared.so exports hello_generated"
build --summary all
refuse "configured"
expect "compile lib shared debug native cached"

# What a build script gets from `b.graph.zig_exe`.
"$bs" libc | grep -q '^include_dir=' || fail "bs libc names include_dir"
printf 'LIBRARY k.dll\nEXPORTS\nf\n' > k.def
"$bs" dlltool -m i386:x86-64 -d k.def -l k.lib && [ -s k.lib ] || fail "bs dlltool writes an import library"
"$bs" fetch . | grep -q '^hello-' || fail "bs fetch prints the package's hash"
"$bs" build-exe --show-builtin | grep -q "^pub const output_mode: std.lang.OutputMode = .Exe;" || fail "--show-builtin prints builtin"

# An edit, then the run and test steps: the test runner speaks the build
# runner's protocol.
sed -i 's/"hello"/"howdy"/' src/greet.zig src/main.zig
printf '\nexport fn hello_more() u32 {\n    return 1;\n}\n' >>src/lib.zig
build install run test --summary all
expect "howdy 2"
expect "compile lib shared debug native success"
expect "run test 4 pass (4 total)"
nm -D zig-out/lib/libshared.so | grep -q hello_more || fail "libshared.so exports hello_more"

# Another bs ran here last: this one names itself in the file that the
# runner keys its steps on, as driver.zig checks of a compile's inputs.
id=$(cat .zig-cache/bs/compiler)
echo another >.zig-cache/bs/compiler
build
[ "$(cat .zig-cache/bs/compiler)" = "$id" ] || fail "bs names itself after another bs ran"

# The runner rebuilds the tests with -ffuzz, and upstream's fuzzer takes the
# counters and calls the test until it panics. Whether they count is
# driver.zig's: coverage would find a crash that is harder to reach, but only
# after 1M runs.
build test --fuzz=100K --seed=1
expect "panic: planted crash"

# A compile error travels as upstream's text, without bs's code and notes.
sed -i 's/std.debug.print/std.io.print/' src/main.zig
if BS_FALLBACK=off "$bs" build >"$work/log" 2>&1; then fail "bs build succeeded with std.io"; fi
expect "error: root source file struct 'std' has no member named 'io'"
refuse "[no-member]"
refuse "note: hint"

# `bs doc` reads build.zig's modules; editors run `bs env` and `bs ast-check`.
"$bs" doc greet.pick >"$work/log" 2>&1 || fail "bs doc greet.pick"
expect "Signature: pub fn pick(n: usize) []const u8"
if "$bs" doc greet.pik >"$work/log" 2>&1; then fail "bs doc greet.pik succeeded"; fi
expect "note: did you mean 'greet.pick'?"
"$bs" env | grep -q '\.lib_dir = ' || fail "bs env prints .lib_dir"
if echo 'fn f() void { const y = 1; }' | "$bs" ast-check --color off >"$work/log" 2>&1; then fail "bs ast-check accepts an unused constant"; fi
expect "<stdin>:1:21: error: unused local constant"
if "$bs" build-exe src/main.zig -femit-bin=nowhere/hello >"$work/log" 2>&1; then fail "bs build-exe writes to a directory that does not exist"; fi
expect 'error: unable to open output directory "nowhere": FileNotFound'
if ZIG_LIB_DIR=/nowhere "$bs" build >"$work/log" 2>&1; then fail "bs build takes a lib directory that does not exist"; fi
expect "error: no zig lib directory at '/nowhere', which ZIG_LIB_DIR names"

# `bs lint` is ziglint, with the project's .ziglint.zon.
mkdir "$work/lint"
echo 'pub fn Bad() void {}' >"$work/lint/a.zig"
if (cd "$work/lint" && "$bs" lint) >"$work/log" 2>&1; then fail "bs lint accepts a misnamed function"; fi
expect "a.zig:1: function 'Bad' should be camelCase"
echo '.{ .rules = .{ .Z001 = .{ .enabled = false } } }' >"$work/lint/.ziglint.zon"
(cd "$work/lint" && "$bs" lint) >"$work/log" 2>&1 || fail "bs lint reads .ziglint.zon"

# `bs new` writes a project that passes what its AGENTS.md asks for. Its tests
# fetch testingx.
(cd "$work" && "$bs" new my-app) >"$work/log" 2>&1 || fail "bs new my-app"
(cd "$work/my-app" && "$bs" build test && "$bs" lint && "$bs" fmt --check build.zig src) >"$work/log" 2>&1 || fail "a new project passes its checks"
expect "2 passed, 0 failed"
[ "$(cd "$work/my-app" && printf 'a b\n' | "$bs" build run 2>"$work/log")" = 2 ] || fail "a new project counts words"
[ -f "$work/my-app/.agents/skills/zig-017/references/style.md" ] || fail "bs new writes the skills"
if (cd "$work" && "$bs" new my-app) >"$work/log" 2>&1; then fail "bs new writes into a directory that exists"; fi
expect "error: 'my-app' already exists"

# C's init entries run before Zig's, also in a build that compiles only the C
# source again.
cat >"$work/init.zig" <<'EOF'
extern var order: c_int;
fn zig() callconv(.c) void {
    order = order * 10 + 2;
}
const hook: *const fn () callconv(.c) void linksection(".init_array") = &zig;
comptime {
    _ = &hook;
}
pub fn main() u8 {
    return @intCast(order);
}
EOF
echo 'int order; __attribute__((constructor)) static void c(void) { order = order * 10 + 1; }' >"$work/init.c"
for _ in full edit; do
    "$bs" build-exe "$work/init.zig" "$work/init.c" -femit-bin="$work/init" >"$work/log" 2>&1 || fail "bs build-exe init.zig init.c"
    code=0
    "$work/init" || code=$?
    [ "$code" = 12 ] || fail "Zig's init entry runs before C's"
    echo 'int added;' >>"$work/init.c"
done

# A signal that ends `bs build` ends the runner too, here a script in its
# place, and bs by that signal.
cat >"$work/runner" <<'EOF'
#!/bin/sh
echo $$ >"$PIDFILE"
exec sleep 60
EOF
chmod +x "$work/runner"
PIDFILE=$work/pid BS_BUILD_RUNNER=$work/runner "$bs" build &
until [ -s "$work/pid" ]; do sleep 0.01; done
kill -TERM $!
code=0
wait $! || code=$?
[ "$code" = 143 ] || fail "bs build ends by SIGTERM, not with $code"
if kill "$(cat "$work/pid")" 2>/dev/null; then fail "the build runner outlives bs build"; fi

# `b.addObjCopy` runs `objcopy --listen=-`, which upstream zig answers.
cat >"$work/zig" <<'EOF'
#!/bin/sh
if [ "$1" = version ]; then echo 0.17.1; else echo "zig $*"; fi
EOF
chmod +x "$work/zig"
[ "$(BS_ZIG=$work/zig "$bs" objcopy a b --listen=-)" = "zig objcopy a b --listen=-" ] || fail "bs objcopy runs upstream zig"
