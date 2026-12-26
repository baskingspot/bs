// aarch64 inline assembly rejects the operands that upstream's assembler
// (LLVM) rejects instead of encoding another instruction: sp for zr and zr
// for sp, registers of the wrong or of mixed widths, immediates out of range,
// operands too many and parts of operands missing, and C's `%w[a]` for `%[a:w]`.
export fn go() callconv(.naked) void {
    asm volatile ("svc #0x10000");
    asm volatile ("dmb ish, #1");
    asm volatile ("br w1");
    asm volatile ("cbz sp, 1f; 1:");
    asm volatile ("mov sp, xzr");
    asm volatile ("mov xzr, #0xff00ff00ff00ff");
    asm volatile ("add sp, xzr, #16");
    asm volatile ("add x1, sp, x5, lsl");
    asm volatile ("add x1, x2, #0x1001");
    asm volatile ("add x1, w2, #1");
    asm volatile ("and sp, w2, #1");
    asm volatile ("orr w1, w2, #0x1ffffffff");
    asm volatile ("lsl x1, x2, w3");
    asm volatile ("lsr x1, sp, #3");
    asm volatile ("sxtw w2, w2");
    asm volatile ("uxtb w2, x2");
    asm volatile ("ldr x2, [x3]!");
    asm volatile ("ldr x1, [x2, , #8]");
    asm volatile ("add x1, x2, x3,");
    asm volatile ("ldr x1, [x2, #8]x!");
    asm volatile ("add x1, x2, #x3");
    asm volatile ("add x1, x02, x3");
    asm volatile ("mov w1, %w[a]"
        :
        : [a] "i" (1),
    );
}

pub fn main() void {}

// error
// args: -target aarch64-linux
// bs-only: upstream assembles inline assembly only when it emits code, which -fno-emit-bin skips; then LLVM rejects the same lines
// asm_operands_aarch64.zig:6:19: error[unsupported]: bs codegen (aarch64): inline assembly: the immediate of 'svc' is 0 to 65535: 'svc #0x10000'
//   | asm volatile ("svc #0x10000");
// asm_operands_aarch64.zig:7:19: error[unsupported]: bs codegen (aarch64): bs does not support this inline assembly instruction yet: 'dmb ish, #1'
//   | asm volatile ("dmb ish, #1");
// asm_operands_aarch64.zig:8:19: error[unsupported]: bs codegen (aarch64): bs does not support this inline assembly instruction yet: 'br w1'
//   | asm volatile ("br w1");
// asm_operands_aarch64.zig:9:19: error[unsupported]: bs codegen (aarch64): inline assembly: sp is not a valid operand there (register 31 is zr in that position): 'cbz sp, 1f'
//   | asm volatile ("cbz sp, 1f; 1:");
// asm_operands_aarch64.zig:10:19: error[unsupported]: bs codegen (aarch64): inline assembly: zr is not a valid operand there (register 31 is sp in that position): 'mov sp, xzr'
//   | asm volatile ("mov sp, xzr");
// asm_operands_aarch64.zig:11:19: error[unsupported]: bs codegen (aarch64): inline assembly: zr is not a valid operand there (register 31 is sp in that position): 'mov xzr, #0xff00ff00ff00ff'
//   | asm volatile ("mov xzr, #0xff00ff00ff00ff");
// asm_operands_aarch64.zig:12:19: error[unsupported]: bs codegen (aarch64): inline assembly: zr is not a valid operand there (register 31 is sp in that position): 'add sp, xzr, #16'
//   | asm volatile ("add sp, xzr, #16");
// asm_operands_aarch64.zig:13:19: error[unsupported]: bs codegen (aarch64): inline assembly: with sp, a register shifts by 'lsl' 0 to 4 only: 'add x1, sp, x5, lsl'
//   | asm volatile ("add x1, sp, x5, lsl");
// asm_operands_aarch64.zig:14:19: error[unsupported]: bs codegen (aarch64): inline assembly: an add or sub immediate is 0 to 4095, or a multiple of 4096 up to 0xfff000: 'add x1, x2, #0x1001'
//   | asm volatile ("add x1, x2, #0x1001");
// asm_operands_aarch64.zig:15:19: error[unsupported]: bs codegen (aarch64): bs does not support this inline assembly instruction yet: 'add x1, w2, #1'
//   | asm volatile ("add x1, w2, #1");
// asm_operands_aarch64.zig:16:19: error[unsupported]: bs codegen (aarch64): bs does not support this inline assembly instruction yet: 'and sp, w2, #1'
//   | asm volatile ("and sp, w2, #1");
// asm_operands_aarch64.zig:17:19: error[unsupported]: bs codegen (aarch64): bs does not support this inline assembly instruction yet: 'orr w1, w2, #0x1ffffffff'
//   | asm volatile ("orr w1, w2, #0x1ffffffff");
// asm_operands_aarch64.zig:18:19: error[unsupported]: bs codegen (aarch64): bs does not support this inline assembly instruction yet: 'lsl x1, x2, w3'
//   | asm volatile ("lsl x1, x2, w3");
// asm_operands_aarch64.zig:19:19: error[unsupported]: bs codegen (aarch64): inline assembly: sp is not a valid operand there (register 31 is zr in that position): 'lsr x1, sp, #3'
//   | asm volatile ("lsr x1, sp, #3");
// asm_operands_aarch64.zig:20:19: error[unsupported]: bs codegen (aarch64): bs does not support this inline assembly instruction yet: 'sxtw w2, w2'
//   | asm volatile ("sxtw w2, w2");
// asm_operands_aarch64.zig:21:19: error[unsupported]: bs codegen (aarch64): bs does not support this inline assembly instruction yet: 'uxtb w2, x2'
//   | asm volatile ("uxtb w2, x2");
// asm_operands_aarch64.zig:22:19: error[unsupported]: bs codegen (aarch64): inline assembly: '!' writes back an address with an offset: 'ldr x2, [x3]!'
//   | asm volatile ("ldr x2, [x3]!");
// asm_operands_aarch64.zig:23:19: error[unsupported]: bs codegen (aarch64): inline assembly: an operand is missing at a comma: 'ldr x1, [x2, , #8]'
//   | asm volatile ("ldr x1, [x2, , #8]");
// asm_operands_aarch64.zig:24:19: error[unsupported]: bs codegen (aarch64): inline assembly: an operand is missing at a comma: 'add x1, x2, x3,'
//   | asm volatile ("add x1, x2, x3,");
// asm_operands_aarch64.zig:25:19: error[unsupported]: bs codegen (aarch64): bad asm memory operand: 'ldr x1, [x2, #8]x!'
//   | asm volatile ("ldr x1, [x2, #8]x!");
// asm_operands_aarch64.zig:26:19: error[unsupported]: bs codegen (aarch64): bad asm immediate: 'add x1, x2, #x3'
//   | asm volatile ("add x1, x2, #x3");
// asm_operands_aarch64.zig:27:19: error[unsupported]: bs codegen (aarch64): bs does not support this inline assembly instruction yet: 'add x1, x02, x3'
//   | asm volatile ("add x1, x02, x3");
// asm_operands_aarch64.zig:28:19: error[unsupported]: bs codegen (aarch64): bad asm operand '%w[a]'
//   | asm volatile ("mov w1, %w[a]"
// 23 errors
