# AGENTS.md

## Commands

- `bs build test` runs the tests and compiles the program. `bs build test -- --filter=NAME` runs some of them.
- `bs build run` runs the program.
- `bs lint` checks style and common mistakes. `bs lint --fix` fixes some of them.
- `bs fmt build.zig src` fixes the layout.

Work is done when `bs build test`, `bs lint` and `bs fmt --check build.zig src` pass.

## Design

- Put the logic in `src/root.zig` and the files it imports. Keep `src/main.zig` thin.
- Give logic what it needs as arguments: a reader, a time, random bytes. Pass `io` only to code that must do I/O.
- Test a parser, a codec or a data structure with `testingx.check`, against a property or a simpler version, as `src/root.zig` does.
- When you fix a bug, first add a test that fails.

Before you write Zig, read the skills in `.agents/skills/`: `zig-017` for the current language and std, `design-for-verification` for structure and tests.
