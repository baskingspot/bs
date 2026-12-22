//! The native backend passes the active StackTrace in R15. Keep the same
//! dynamic scope without reserving a register across LLVM-generated calls.
const std = @import("std");
const ir = @import("ir");
const Writer = std.Io.Writer;

pub fn declarations(w: *Writer, threaded: bool) !void {
    // The freestanding single-threaded drivers don't install an FS base.
    try w.writeAll("@\"bs2:trace\" = private ");
    if (threaded) try w.writeAll("thread_local(localexec) ");
    try w.writeAll(
        \\global ptr null, align 8
        \\declare ptr @llvm.returnaddress(i32 immarg)
        \\define private void @"bs2:trace:push"(ptr %trace) noinline {
        \\  %index = load i64, ptr %trace
        \\  %next = add i64 %index, 1
        \\  store i64 %next, ptr %trace
        \\  %len.ptr = getelementptr i8, ptr %trace, i64 16
        \\  %len = load i64, ptr %len.ptr
        \\  %fits = icmp ult i64 %index, %len
        \\  br i1 %fits, label %record, label %done
        \\record:
        \\  %data.ptr = getelementptr i8, ptr %trace, i64 8
        \\  %data = load ptr, ptr %data.ptr
        \\  %slot = getelementptr i64, ptr %data, i64 %index
        \\  %pc = call ptr @llvm.returnaddress(i32 0)
        \\  store ptr %pc, ptr %slot
        \\  br label %done
        \\done:
        \\  ret void
        \\}
        \\
    );
}

pub fn enter(f: ir.Function, w: *Writer) !void {
    switch (f.trace orelse return) {
        .inherited => try w.writeAll("  %trace = load ptr, ptr @\"bs2:trace\"\n"),
        .owner => try w.writeAll(
            \\  %trace.previous = load ptr, ptr @"bs2:trace"
            \\  %trace = alloca { i64, ptr, i64, [32 x i64] }, align 8
            \\  %trace.data = getelementptr i8, ptr %trace, i64 24
            \\  %trace.ptr = getelementptr i8, ptr %trace, i64 8
            \\  %trace.len = getelementptr i8, ptr %trace, i64 16
            \\  store i64 0, ptr %trace
            \\  store ptr %trace.data, ptr %trace.ptr
            \\  store i64 32, ptr %trace.len
            \\  store ptr %trace, ptr @"bs2:trace"
            \\
        ),
    }
}

pub fn leave(f: ir.Function, w: *Writer) !void {
    if (f.trace == .owner) try w.writeAll("  store ptr %trace.previous, ptr @\"bs2:trace\"\n");
}

pub fn emit(f: ir.Function, i: usize, w: *Writer) !void {
    switch (f.values[i].kind) {
        .error_trace => try w.print("  %v{d} = ptrtoint ptr %trace to i64\n", .{i}),
        .trace_save => try w.print("  %v{d} = load i64, ptr %trace\n", .{i}),
        .trace_restore => |ref| try w.print("  store i64 %v{d}, ptr %trace\n  %v{d} = add i64 0, 0\n", .{ ref, i }),
        // A non-tail call gives the helper the PC immediately after this site.
        .trace_push => |ref| try w.print(
            \\  %failed{0d} = icmp ne i{1d} %v{2d}, 0
            \\  br i1 %failed{0d}, label %push{0d}, label %resume{0d}
            \\push{0d}:
            \\  notail call void @"bs2:trace:push"(ptr %trace)
            \\  br label %resume{0d}
            \\resume{0d}:
            \\  %v{0d} = add i64 0, 0
            \\
        , .{ i, @backingInt(f.values[ref].width), ref }),
        .return_address => try w.print("  %pc{0d} = call ptr @llvm.returnaddress(i32 0)\n  %v{0d} = ptrtoint ptr %pc{0d} to i64\n", .{i}),
        .client_request => |r| try w.print(
            \\  %v{d} = call i64 asm sideeffect "rolq $$3, %rdi; rolq $$13, %rdi; rolq $$61, %rdi; rolq $$51, %rdi; xchgq %rbx, %rbx", "={{rdx}},0,{{rax}},~{{memory}},~{{flags}}"(i64 %v{d}, i64 %v{d})
            \\
        , .{ i, r.default, r.ptr }),
        else => unreachable,
    }
}
