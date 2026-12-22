//! One asm block per naked body: no prologue or spills, even across a stack switch.
const std = @import("std");
const Naked = @import("ir").Naked;

const q = [_][]const u8{ "rax", "rcx", "rdx", "rbx", "rsp", "rbp", "rsi", "rdi", "r8", "r9", "r10", "r11", "r12", "r13", "r14", "r15" };
const l = [_][]const u8{ "eax", "ecx", "edx", "ebx", "esp", "ebp", "esi", "edi", "r8d", "r9d", "r10d", "r11d", "r12d", "r13d", "r14d", "r15d" };

pub fn emit(name: []const u8, ops: []const Naked, w: *std.Io.Writer) !void {
    try w.print("define internal void @\"{s}\"() naked noinline uwtable {{\n  call void asm sideeffect \"", .{name});
    for (ops, 0..) |inst, i| {
        const op = inst.op;
        switch (op) {
            .movl => |m| try w.print("movl $${d}, %{s}", .{ m.value, l[m.dst] }),
            .andq, .subq => |m| try w.print("{s} $${d}, %{s}", .{ @tagName(op), m.value, q[m.dst] }),
            .movl_reg, .xorl => |p| try w.print("{s} %{s}, %{s}", .{ if (op == .xorl) "xorl" else "movl", l[p.src], l[p.dst] }),
            .movq, .testq => |p| try w.print("{s} %{s}, %{s}", .{ @tagName(op), q[p.src], q[p.dst] }),
            .loadq => |m| try w.print("movq {d}(%{s}), %{s}", .{ m.address.displacement, q[m.address.base], q[m.reg] }),
            .storeq => |m| try w.print("movq %{s}, {d}(%{s})", .{ q[m.reg], m.address.displacement, q[m.address.base] }),
            .lea_rip => |r| try w.print("leaq 0(%rip), %{s}", .{q[r]}),
            .popq => |r| try w.print("popq %{s}", .{q[r]}),
            .callq => |r| try w.print("callq *%{s}", .{q[r]}),
            .undefined_rip => try w.writeAll(".cfi_undefined %rip"),
            .label => try w.print("{d}:", .{i}),
            .jz => |target| try w.print("jz {d}f", .{target}),
            .syscall, .ret, .ud2 => try w.writeAll(@tagName(op)),
        }
        try w.writeAll("\\0A");
    }
    try w.writeAll("\", \"~{memory}\"()\n  unreachable\n}\n");
}
