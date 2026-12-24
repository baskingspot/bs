# abihunt: hunter for C ABI bugs

`tools/abihunt/hunt.py` calls C functions of random signatures from bs's code
and bs's functions from C, and checks every value on both sides. The C side is
compiled by Zig 0.17.1's Clang, the reference where upstream differs from it.

```sh
zig build
python3 tools/abihunt/hunt.py                          # Debug, 5 programs of 100 signatures
python3 tools/abihunt/hunt.py --mode ReleaseFast --cpu x86_64_v3
python3 tools/abihunt/hunt.py --cc win                 # also var (variadic) and none (preserve_none)
python3 tools/abihunt/hunt.py --target aarch64-linux-musl   # under qemu-aarch64
python3 tools/abihunt/hunt.py --seed 3 --count 1 --only 17  # one signature
```

Values are integers of every size, pointers, `_Bool`, floats, `i128`, vectors,
and structs and unions, nested, with arrays, packed, and with fields aligned to
16. `--without vector,f16` leaves features out. The programs stay in
`tools/abihunt/.work`.

A report says who read a wrong value: `C reads a wrong argument 2` when bs
passed it, `bs reads …` when C did. Signatures bs refuses are left out and
counted by their error.

## Before calling a result a bug

Run the same seed with `--bs clang`, which has Clang on both sides. It
disagrees with itself in a few places:

- A variadic call with a named vector of over 64 bools, on x86_64.
- A variadic `@Vector(1, u128)` with AVX.

A struct's 16-bit float is a `__fp16` in C, not a `_Float16`, which a Zig `f16`
field does not match on x86_64 (docs/slop/driver.md, "C vectors").

Zig promotes a variadic `f16` to `f64` and Clang does not, so the hunter
passes none.

std refuses `@cVaStart` on aarch64-linux, so there `--cc var` only calls C.

## macOS

Build here and run on a Mac, then read the output back:

```sh
python3 tools/abihunt/hunt.py --target aarch64-macos --no-run --count 4
# on the Mac, for each seed: .work/aarch64-macos-baseline-Debug-c-SEED/t > SEED.txt
python3 tools/abihunt/hunt.py --target aarch64-macos --read DIR --count 4
```
