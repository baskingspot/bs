//! aarch64-macos code generation: lowers a function's typed IR, in the
//! block order the shared SSA layer chooses (`Ssa.build`, `Ssa.place`), to
//! machine code and an `Atom`.
//!
//! `Ssa.plan` decides which values are not emitted, which conditions their
//! branch computes, and which overflow results write their fields
//! directly. Scalars in general-purpose registers (`inGpr`), including
//! promoted variables, get one of the callee-saved x19-x28 from linear
//! scan (`Ssa.allocate`), and slices, optional slices, error unions with
//! an 8-byte payload, and 128-bit integers (`inPair`, `int128.zig`) two of
//! them; f32 and f64 (`inFloat`)
//! one of d8-d15, whose low halves calls preserve, or of v20-v29; and
//! vectors of up to 16 bytes (`inVec`) one of v20-v29. Calls clobber v20-v29, so a value lives
//! in one only when no instruction that may call (`callFree`) lies in its
//! interval. The rest, and those the allocator leaves out, live in stack
//! slots shared by lifetime (`Ssa.liveness`). Each instruction loads its
//! operands into scratch registers, computes, and writes its result, to
//! its register only after reading every operand (results through
//! `resultMem` are moved there once the instruction's code is done). No
//! lowering uses an allocated register as scratch, so no value is
//! spilled around a call. A value that meets an inline assembly statement
//! takes none of the registers the statement names (`asmRegs`).
//!
//! Frame (every non-naked function keeps a frame record, so compact
//! unwind's frame mode and std's frame-pointer walk cover it):
//!
//!     fp + 16 ...   incoming stack arguments
//!     fp + 8        saved lr
//!     fp            saved fp
//!     fp - 16 ...   the used pairs of x19-x28: x19 at fp - 8, x20 at
//!                   fp - 16, then the next used pair (compact unwind's
//!                   frame mode, `saved`)
//!     ...           value slots, growing up from sp + out_args_size
//!     sp            outgoing stack arguments
//!
//! Slots are addressed from sp, whose offset is fixed after the prologue,
//! so loads and stores use the scaled 12-bit offset forms.
//!
//! Registers: x9-x14 are scratch within one instruction's lowering; x16 and
//! x17 legalize addresses (and x16 holds indirect call targets); x8 is the
//! result pointer. x15 is the error return trace pointer, which an `.auto`
//! function keeps there throughout and returns with (`trace_x15`).
//! A scalar in a register is extended to 64 bits as its type's load extends
//! it.

const std = @import("std");
const assert = std.debug.assert;
const Io = std.Io;
const Allocator = std.mem.Allocator;

const Emit = @import("../../Emit.zig");
const Frontend = @import("../../Frontend.zig");
const InternPool = @import("../../InternPool.zig");
const Index = InternPool.Index;
const Ir = @import("../../Ir.zig");
const Inst = Ir.Inst;
const Ref = Inst.Ref;
const IrPrint = @import("../../Ir/print.zig");
const Atom = @import("../../link/Atom.zig");
const SymbolKey = Atom.SymbolKey;
const Type = @import("../../type.zig");
const asm_src = @import("../asm_src.zig");
const common = @import("../common.zig");
const asmAlternative = common.asmAlternative;
const asmTemplateNames = common.asmTemplateNames;
const beginInline = common.beginInline;
const ColdStart = common.ColdStart;
const emitBlocks = common.emitBlocks;
const endInline = common.endInline;
const keepSymbols = common.keepSymbols;
const libmName = common.libmName;
const OpenInline = common.OpenInline;
const ptrToZeroBit = common.ptrToZeroBit;
const regConstraint = common.regConstraint;
const rtFloatAbbrev = common.rtFloatAbbrev;
const elide = @import("../elide.zig");
const Ssa = @import("../Ssa.zig");
const switch_br = @import("../switch_br.zig");
const shared_vector = @import("../vector.zig");
const view = @import("../view.zig");
const asm_insn = @import("asm_insn.zig");
const Arrangement = asm_insn.Arrangement;
const ParsedReg = asm_insn.GpReg;
const Modifier = asm_insn.Modifier;
const AsmOperand = asm_insn.Operand;
const VKind = asm_insn.VKind;
const asm_sve = @import("asm_sve.zig");
const Encoder = @import("Encoder.zig");
const Cond = Encoder.Cond;
const Float = Encoder.Float;
const Reg = Encoder.Reg;
const Size = Encoder.Size;
const VReg = Encoder.VReg;
const int128 = @import("int128.zig");
const vector = @import("vector.zig");

pub const allocAlignment = common.allocAlignment;
pub const intBits = common.intBits;

const CodeGen = @This();

emit: *Emit,
gpa: Allocator,
ip: *InternPool,
ir: *const Ir,
e: Encoder,
fn_ty: InternPool.FuncType,
homes: []Home,
/// Per value: for a `slice_ptr` or `slice_len` read from its slice's
/// registers (`lengthenIntervals`), the slice; else `no_base`. Indexed as
/// `Ssa.allocate`'s `fold`.
pair_base: []u32,
ssa: *const Ssa,
/// Each SSA block's label, by block index.
labels: []Encoder.Label,
/// Bytes of value slots, above the outgoing argument area.
slots_size: u32,
/// Bytes of the outgoing argument area at sp, a multiple of 16, fixed
/// before emission (`outgoingArgsSize`).
out_args_size: u32,
/// The slot holding the result pointer, for results returned in memory.
ret_ptr_slot: ?Mem = null,
/// The `alloc` whose memory is the result's (`elide.resultAlloc`).
rvo_alloc: ?Inst.Index = null,
/// From `elide.initializers`: per `*const` alloc, the value whose memory
/// it is if that is in place, or `elide.no_copy`; and the values and
/// blocks whose slots are not shared for that or for `slot_alias`.
copy_of: std.AutoHashMapUnmanaged(u32, u32),
copy_private: std.AutoHashMapUnmanaged(u32, void),
/// From `elide.blockResults`: values whose slot is that of the block their
/// `br` exits; and allocs that share one frame region with the call that
/// initializes them and its block.
slot_alias: std.AutoHashMapUnmanaged(u32, u32),
payload_region: std.AutoHashMapUnmanaged(u32, [2]u32),
/// From `elide.planDeferred`: values built in the memory of the store that
/// is their only user, with the store's pointer, by value. `Ref.none` is
/// this function's result memory (an aggregate that a `ret` returns).
in_place: std.AutoHashMapUnmanaged(u32, Ref),
/// The slot holding the error return trace pointer. In an `.auto`
/// function (`trace_x15`), x15 saved around what may write it; in another,
/// the trace from `set_err_return_trace`, or null when it has none, and
/// its `.auto` calls pass null.
trace_slot: ?Mem = null,
/// An `.auto` function of a build that traces errors, where the error
/// return trace pointer stays in x15 throughout: its `.auto` callees
/// return with x15 as they got it, and it saves x15 around anything else
/// that may write it (a call of another convention, compiler_rt, inline
/// assembly that names x15 or calls; `saveTrace`), so it returns with x15
/// as it got it too.
trace_x15: bool,
/// `Ssa.liveness` ran, so value slots are shared by lifetime.
live: bool,
/// From `planScratch`: per register of `scratch_regs` and position (as
/// `Ssa.clobbers`), how many values and terminators before it that are no
/// clobber point may write that register (`scratchUse`).
scratch_counts: [scratch_regs.len]std.ArrayList(u32),
/// From `planScratch`: per value (by position in `Ssa.values`) and per
/// block's terminator, the registers `scratchUse` said it may write, as
/// `Encoder.written` holds them, which `checkWrites` checks against.
scratch_values: std.ArrayList(u32),
scratch_terms: std.ArrayList(u32),
/// Per position, how many clobber points lie at or before it
/// (`clobber_counts`), and the position itself (`always_counts`), for
/// `allocateRegs`' restrictions.
clobber_counts: std.ArrayList(u32),
always_counts: std.ArrayList(u32),
/// `argsPlain`, for `scratchUse`.
plain_args: bool,
/// The values `Ssa.allocate` may keep in a register that does not survive
/// the clobber points they cross, saved and restored around each one.
/// None yet.
split: std.bit_set.Dynamic,
/// The condition under which the last overflow operation whose bit its
/// block's branch reads from the flags (`fate == .fused`) overflowed.
ovf_cc: Cond,
/// Emitting the cold blocks, after the others.
in_cold: bool,
/// The block being emitted.
block: Ssa.Block.Index,
/// Per cold block, in `Ssa.order`, the debug state where it would have
/// been emitted in place (as in the x86_64 backend).
cold_starts: std.ArrayList(ColdStart),
cold_open: std.ArrayList(OpenInline),
/// The pairs of x19-x28 the prologue saves, as `Atom.Unwind.saved` holds
/// them: x19/x20 0x1 through x27/x28 0x10.
saved: u16,
/// Scratch slots for register values an instruction needs in memory,
/// reused by each instruction from `tmp_next` on (`tempSlot`).
tmp_slots: std.ArrayList(Mem),
tmp_next: u32,
/// Some value lives in v20-v29 (`allocateRegs`).
vregs: bool,
/// As `tmp_slots`, of 16 bytes (`tempSlot16`).
tmp16_slots: std.ArrayList(Mem),
tmp16_next: u32,
/// Results in a register written to a scratch slot (`resultMem`), moved
/// to the register when the instruction's code is done (`flushResults`).
pending: std.ArrayList(Pending),
/// Loads whose users read them in place (`view.plan`, `elide`): such a load's home
/// is the memory it points to (`Home.slot`) when its pointer is an
/// address or in a register, and else a copy, as any other load's.
views: std.DynamicBitSetUnmanaged,
/// Inline assembly marked the return address undefined (`.cfi_undefined
/// lr`): this is the outermost frame.
outermost_frame: bool,
/// Assembling container-level assembly (`GlobalAsm`): where errors go.
global_asm: ?GlobalAsm.Src = null,
/// Assembling inline assembly: the template's line being assembled, from
/// 0, where errors go (`asm_src.find`).
asm_line: ?u32 = null,
/// An inline assembly statement failed and reported its error; the
/// others still report theirs, then the function fails.
asm_failed: bool,
/// In a variadic C function: the stack bytes the named parameters use.
va_stack: u32,
/// Named labels this function's own inline assembly defines (not code
/// the backend inlined), which other functions' assembly may branch to,
/// as all of a module's assembly is one file to LLVM's assembler.
asm_defs: std.ArrayList(AsmDef),
/// Some inline assembly branches to a label it does not define, which is
/// a relocation (`Encoder.labelToSym`), appended out of order.
asm_extern_labels: bool,
/// Debug info, as in the x86_64 backend.
dbg_line: u32,
dbg_column: u32,
dbg_inlines: std.ArrayList(Atom.Debug.Inline),
dbg_inline_names: std.ArrayList(u8),
dbg_inline_callees: std.ArrayList(SymbolKey),
/// The modules of `Atom.Debug.inline_units` (`Emit.inlineUnit`).
dbg_inline_units: std.ArrayList(Frontend.Module.Index),
dbg_files: std.ArrayList(u32),
dbg_open: std.ArrayList(OpenInline),
/// Panic calls in code the backend inlined, which call a chain of stubs
/// emitted after the blocks instead of the handler (`panicThroughStubs`),
/// with the inlined calls open at each (`stub_open`), and the stubs'
/// bytes so far (as in the x86_64 backend).
stub_chains: std.ArrayList(StubChain),
stub_open: std.ArrayList(OpenInline),
stub_bytes: u32,

/// A panic call through stubs: the stubs' first label, the handler, the
/// inlined calls open at the call (`stub_open[open_start..][0..open_len]`),
/// and the row of the check, relative to the innermost.
const StubChain = struct { label: Encoder.Label, target: SymbolKey, open_start: u32, open_len: u32, line: u32, column: u32 };

const Pending = struct { inst: Inst.Index, mem: Mem };

pub const Error = common.Error;

/// A memory location: a register (sp, fp, or a scratch register holding a
/// pointer) or a symbol's address, plus an offset.
pub const Mem = struct {
    base: Base,
    off: i32,

    const Base = union(enum) { reg: Reg, sym: SymbolKey };

    pub fn at(r: Reg, off: i32) Mem {
        return .{ .base = .{ .reg = r }, .off = off };
    }

    pub fn sym(key: SymbolKey, off: i32) Mem {
        return .{ .base = .{ .sym = key }, .off = off };
    }

    /// The offset from sp of a slot.
    fn baseOff(m: Mem) i32 {
        assert(m.base == .reg);
        assert(m.base.reg == .sp);
        return m.off;
    }

    pub fn plus(m: Mem, d: u64) Mem {
        var r = m;
        r.off += @intCast(d);
        return r;
    }
};

/// Where an instruction's value lives.
const Home = union(enum) {
    none,
    /// The value is stored here; for a load its users read in place
    /// (`views`), the memory it points to.
    slot: Mem,
    /// The value is this address (an `alloc`).
    frame_addr: Mem,
    /// The value is in this register; for an `alloc`, a promoted
    /// variable (`Ssa.plan`), the variable's value is.
    reg: Reg,
    /// The value is in this register: an f32 or f64 in one of d8-d15 or
    /// v20-v29, or a vector (`inVec`) in one of v20-v29.
    vreg: VReg,
    /// The memory this many bytes into the function's own result, through
    /// the pointer the caller passed, read through x8: a call whose result
    /// a `ret` returns (`elide.planRetCalls`) writes it there, and its
    /// users read it there, as do those of a load of `rvo_alloc`. Such values are larger than 16 bytes, which the lowerings
    /// that use x8 as scratch (`atomicRmw16`) never read.
    result: u32,
    /// A 16-byte value (`inPair`) whose eightbytes are in these registers;
    /// for an `alloc`, a promoted variable's. Code that reads it from
    /// memory gets a copy (`valMem`).
    regs: Regs,
};

pub const Regs = struct { lo: Reg, hi: Reg };

/// Where an operand's value can be read.
pub const Loc = union(enum) {
    none,
    /// The value is stored in memory.
    mem: Mem,
    /// The value is in this register (x19-x28).
    reg: Reg,
    /// The f32, f64 or vector is in this register (d8-d15, v20-v29).
    vreg: VReg,
    /// The 16-byte value is in these registers (x19-x28).
    regs: Regs,
    /// The value is the address of this memory.
    addr: Mem,
    /// A scalar constant, already extended to 64 bits.
    imm: u64,
    /// The code of an error, resolved at link time.
    err: InternPool.String,
};

/// A value as an operand: its type and where it can be read.
const Val = struct { ty: Index, loc: Loc };

pub fn generate(emit: *Emit, ir: *const Ir) Error!void {
    const ip = &emit.zcu.ip;
    const func = ip.keyPayload(.func, ir.func);
    const gpa = emit.gpa;
    try emit.ssa.build(gpa, ir);
    // No coverage points: options.zig refuses -ffuzz for aarch64.
    try emit.ssa.place(gpa, ir, ip, false);
    var cg: CodeGen = .{
        .emit = emit,
        .gpa = gpa,
        .ip = ip,
        .ir = ir,
        .e = .init(gpa),
        .fn_ty = ip.keyPayload(.func_type, func.ty),
        .homes = try gpa.alloc(Home, ir.instructions.len),
        .pair_base = try gpa.alloc(u32, ir.instructions.len),
        .ssa = &emit.ssa,
        .labels = try gpa.alloc(Encoder.Label, emit.ssa.blocks.items.len),
        .slots_size = 0,
        .out_args_size = 0,
        .copy_of = .empty,
        .copy_private = .empty,
        .slot_alias = .empty,
        .payload_region = .empty,
        .in_place = .empty,
        .saved = 0,
        .scratch_counts = @splat(.empty),
        .scratch_values = .empty,
        .scratch_terms = .empty,
        .live = false,
        .stub_chains = .empty,
        .stub_open = .empty,
        .stub_bytes = 0,
        .in_cold = false,
        .cold_starts = .empty,
        .cold_open = .empty,
        .plain_args = false,
        .asm_failed = false,
        .split = .{},
        .ovf_cc = .vs,
        .outermost_frame = false,
        .dbg_line = 0,
        .dbg_column = 0,
        .dbg_inlines = .empty,
        .dbg_inline_names = .empty,
        .dbg_inline_callees = .empty,
        .dbg_inline_units = .empty,
        .dbg_files = .empty,
        .dbg_open = .empty,
        .trace_x15 = false,
        .clobber_counts = .empty,
        .always_counts = .empty,
        .block = .none,
        .tmp_slots = .empty,
        .tmp_next = 0,
        .vregs = false,
        .tmp16_slots = .empty,
        .tmp16_next = 0,
        .pending = .empty,
        .views = .{},
        .va_stack = 0,
        .asm_defs = .empty,
        .asm_extern_labels = false,
    };
    defer {
        cg.e.deinit();
        gpa.free(cg.homes);
        gpa.free(cg.pair_base);
        gpa.free(cg.labels);
        cg.dbg_inlines.deinit(gpa);
        cg.dbg_inline_names.deinit(gpa);
        cg.dbg_inline_callees.deinit(gpa);
        cg.dbg_inline_units.deinit(gpa);
        cg.dbg_files.deinit(gpa);
        cg.dbg_open.deinit(gpa);
        cg.asm_defs.deinit(gpa);
        cg.cold_starts.deinit(gpa);
        cg.cold_open.deinit(gpa);
        cg.tmp_slots.deinit(gpa);
        cg.tmp16_slots.deinit(gpa);
        cg.pending.deinit(gpa);
        cg.copy_of.deinit(gpa);
        cg.copy_private.deinit(gpa);
        cg.slot_alias.deinit(gpa);
        cg.payload_region.deinit(gpa);
        cg.in_place.deinit(gpa);
        cg.views.deinit(gpa);
        cg.stub_chains.deinit(gpa);
        cg.stub_open.deinit(gpa);
        for (&cg.scratch_counts) |*c| c.deinit(gpa);
        cg.scratch_values.deinit(gpa);
        cg.scratch_terms.deinit(gpa);
        cg.clobber_counts.deinit(gpa);
        cg.always_counts.deinit(gpa);
        cg.split.deinit(gpa);
    }
    @memset(cg.homes, .none);
    @memset(cg.pair_base, no_base);
    const naked = cg.fn_ty.cc == .naked;
    const f = &emit.ssa;
    try f.live.resize(gpa, ir.instructions.len);
    @memset(f.live.items(.reg), Ssa.no_reg);
    if (!naked) {
        // preserve_none passes arguments in x20-x28, where values live, and
        // its callee clobbers them all, so such functions get no registers.
        if (cg.fn_ty.cc == .aarch64_preserve_none or cg.callsPreserveNone()) f.no_regs = true;
        // A value in memory is read and written through x9-x11 and
        // x16-x17, so `returnError` keeps every register its callers'
        // values may hold (`callFree`).
        if (ir.func == emit.zcu.returnError()) f.no_regs = true;
        if (!f.no_regs) try cg.planCopies();
        // `clobbers` marks the values that want a register.
        try f.liveness(gpa, ir, &cg);
        try f.plan(gpa, ir, ip, &cg);
        f.bypassUnread(ir);
        cg.live = true;
        if (!f.no_regs) {
            var views: std.ArrayList(u32) = .empty;
            defer views.deinit(gpa);
            try view.plan(f, gpa, ir, ip, &cg, &views);
            if (views.items.len != 0) {
                try cg.views.resize(gpa, ir.instructions.len, false);
                for (views.items) |l| cg.views.set(l);
            }
            try cg.planDeferred();
            try cg.planScratch();
            try cg.allocateRegs();
            try elide.planRetCalls(&cg);
        }
    } else @memset(f.live.items(.fate), .normal);

    // The prologue belongs to the declaration's line.
    try cg.e.line(0, 0);
    var frame_at: u32 = 0;
    var body: Encoder.Label = undefined;
    if (!naked) {
        cg.out_args_size = try cg.outgoingArgsSize();
        try cg.e.stp(.dword, .fp, .lr, .{ .base = .sp, .offset = .{ .pre = -16 } });
        try cg.e.mov(.x, .fp, .sp);
        for (0..5) |k| if (cg.saved >> @intCast(k) & 1 != 0) {
            try cg.e.stp(.dword, pairReg(k, 1), pairReg(k, 0), .{ .base = .sp, .offset = .{ .pre = -16 } });
        };
        for (0..4) |k| if (cg.saved >> @intCast(8 + k) & 1 != 0) {
            try cg.e.stpFp(.f64, float_regs[2 * k + 1], float_regs[2 * k], .{ .base = .sp, .offset = .{ .pre = -16 } });
        };
        // Two instructions that allocate the frame, written once its size
        // is known (`allocFrame`).
        frame_at = @intCast(cg.e.code.items.len);
        try cg.e.nop();
        try cg.e.nop();
        body = try cg.e.newLabel();
        cg.e.bind(body);
        try cg.setupParams();
    }
    try cg.emitBlocks();
    if (cg.asm_failed) return error.CodegenFail;
    const stubs_at: u32 = @intCast(cg.e.code.items.len);
    try cg.emitStubs();
    const probes_at = if (!naked) try cg.allocFrame(frame_at, body) else null;
    cg.e.finish() catch |err| switch (err) {
        error.BranchOutOfRange => return cg.fail("function too large for its branches", .{}),
        error.AlignedCodeMoved => return cg.fail(asm_aligned_code_moved, .{}),
        error.OutOfMemory => return error.OutOfMemory,
    };
    // The stubs, then the probes, end the code (`Atom.Unwind.epilogue`).
    var unwind: Atom.Unwind = .{ .kind = .frame_pointer, .saved = cg.saved };
    if (cg.stub_chains.items.len != 0) {
        const size = cg.e.code.items.len;
        unwind.epilogue = @intCast(size - cg.e.finalOffset(stubs_at));
        if (probes_at) |at| unwind.probes = @intCast(size - cg.e.finalOffset(at));
    }
    for (cg.dbg_inlines.items) |*in| {
        in.low = cg.e.finalOffset(in.low);
        in.high = cg.e.finalOffset(in.high);
    }

    if (cg.asm_extern_labels) cg.e.refs.sort();
    const key = try emit.funcKey(ir.func);
    for (cg.asm_defs.items) |d| try emit.defineAsmLabel(d.name, key, cg.e.labels.items[@backingInt(d.label)], d.flags);
    if (emit.linkSection(func.owner_nav)) |section| try emit.placeInSection(key, section);

    emit.codegen_stats.functions += 1;
    emit.codegen_stats.ir_insts += ir.instructions.len;
    emit.codegen_stats.code_bytes += cg.e.code.items.len;
    emit.codegen_stats.frame_bytes += cg.slots_size + cg.out_args_size;

    const arena = emit.allocator();
    const nav = ip.getNav(func.owner_nav);
    const file = emit.zcu.file(nav.file);
    var files: std.ArrayList(u8) = .empty;
    for (cg.dbg_files.items) |fname| {
        try files.appendSlice(arena, emit.zcu.file(fname).display_path);
        try files.append(arena, 0);
    }
    const debug: Atom.Debug = .{
        .file = file.display_path,
        .name = try emit.funcDebugName(ir.func),
        .base_line = file.zir.getDeclaration(nav.zir_inst).src_line,
        .lines = try arena.dupe(u8, cg.e.lines.bytes.items),
        .unit = try emit.unitPath(file.module),
        .inline_units = try emit.inlineUnits(cg.dbg_inline_units.items),
        .files = files.items,
        .inlines = try arena.dupe(Atom.Debug.Inline, cg.dbg_inlines.items),
        .inline_names = try arena.dupe(u8, cg.dbg_inline_names.items),
        .inline_callees = try arena.dupe(SymbolKey, cg.dbg_inline_callees.items),
        .patches = try arena.dupe(u32, cg.e.lines.patches.items),
    };
    try emit.addFunction(.{
        .key = key,
        // Names can change until analysis ends (`Emit.nameAtoms`).
        .name = Emit.name_later,
        .section = .text,
        // Inline assembly's `.p2align` pads from the start of the code.
        .alignment = std.mem.Alignment.fromByteUnits(@max(4, nav.alignment)).max(cg.e.alignment),
        .bytes = try arena.dupe(u8, cg.e.code.items),
        .zero_fill = 0,
        .targets = try arena.dupe(SymbolKey, cg.e.refs.targets.keys()),
        .relocs = try arena.dupe(Atom.Reloc, cg.e.refs.relocs.items),
        .unwind = if (cg.outermost_frame) .outermost else if (naked) .none else unwind,
    }, debug);
}

/// Writes the frame allocation at `frame_at`: `sub sp` of the frame size.
/// On macOS, a frame over 4 KiB probes its pages first, as clang does, out of line:
/// the prologue branches to `mov x9, #size; blr ___chkstk_darwin; sub sp`
/// after the body, which branches back to `body`. A frame of 2^24 bytes or
/// more takes the same out-of-line path, since its `sub sp` needs the size
/// in x17. Returns where that code starts, if there is any.
fn allocFrame(cg: *CodeGen, frame_at: u32, body: Encoder.Label) Error!?u32 {
    const frame = std.mem.alignForward(u32, cg.out_args_size + cg.slots_size, 16);
    // Upstream's LLVM backend probes the stack only on x86 off Darwin
    // (`supportsStackProbing`), so aarch64-linux frames are not probed.
    const probe = frame > 4096 and cg.ip.target != .aarch64_linux;
    if (!probe and frame < 1 << 24) {
        var tmp: Encoder = .init(cg.gpa);
        defer tmp.deinit();
        try subSp(&tmp, frame);
        @memcpy(cg.e.code.items[frame_at..][0..tmp.code.items.len], tmp.code.items);
        return null;
    }
    const at: u32 = @intCast(cg.e.code.items.len);
    const stub = try cg.e.newLabel();
    cg.e.bind(stub);
    try cg.e.line(0, 0);
    if (probe) {
        try cg.e.movImm(.x, .x9, frame);
        try cg.callExtern("__chkstk_darwin");
    }
    try subSp(&cg.e, frame);
    try cg.e.b(.{ .label = body });
    try cg.e.branchFrom(frame_at, stub);
    return at;
}

/// `sub sp, sp, #size`: at most two immediate instructions below 2^24, else
/// the size moved into x17 (free in a prologue) and subtracted.
fn subSp(e: *Encoder, size: u32) !void {
    if (size >= 1 << 24) {
        try e.movImm(.x, .x17, size);
        return e.addSub(.sub, .x, .sp, .sp, .r(.x17));
    }
    if (size >> 12 != 0) try e.addSub(.sub, .x, .sp, .sp, .{ .imm = size & 0xfff000 });
    if (size & 0xfff != 0) try e.addSub(.sub, .x, .sp, .sp, .{ .imm = size & 0xfff });
}

pub fn fail(cg: *CodeGen, comptime fmt: []const u8, args: anytype) Error {
    if (cg.global_asm) |src| {
        try cg.emit.addError(src.file, src.span, fmt, args);
        return error.CodegenFail;
    }
    if (cg.asm_line) |line| if (try asm_src.find(cg.emit.zcu, cg.ir.func, if (cg.dbg_open.last()) |o| cg.dbg_inlines.items[o.index] else null, cg.dbg_files.items, cg.dbg_line, cg.dbg_column, line)) |at| {
        try cg.emit.addError(at.file, at.span, "bs codegen (aarch64): " ++ fmt, args);
        return error.CodegenFail;
    };
    const ip = cg.ip;
    const nav = ip.getNav(ip.keyPayload(.func, cg.ir.func).owner_nav);
    const tree = try cg.emit.zcu.fe.tree(@fromBackingInt(nav.file));
    const decl = cg.emit.zcu.file(nav.file).zir.getDeclaration(nav.zir_inst);
    try cg.emit.addError(nav.file, tree.nodeToSpan(decl.src_node), "bs codegen (aarch64): " ++ fmt, args);
    return error.CodegenFail;
}

// ---------------------------------------------------------------------------
// Frame and homes

fn allocSlot(cg: *CodeGen, size: u64, alignment: u64) Error!Mem {
    if (alignment > 16) return cg.fail("stack values aligned to more than 16 bytes", .{});
    const off = std.mem.alignForward(u32, cg.slots_size, @intCast(@max(alignment, 1)));
    // Offsets from sp are 32 bits.
    const end = cg.out_args_size + off +| size;
    if (end > std.math.maxInt(i32)) return cg.fail("a function with more than 2 GiB of locals", .{});
    cg.slots_size = @intCast(end - cg.out_args_size);
    return .at(.sp, @intCast(cg.out_args_size + off));
}

/// An 8-byte scratch slot for the current instruction, which the next
/// instruction reuses.
fn tempSlot(cg: *CodeGen) Error!Mem {
    if (cg.tmp_next == cg.tmp_slots.items.len) try cg.tmp_slots.append(cg.gpa, try cg.allocSlot(8, 8));
    cg.tmp_next += 1;
    return cg.tmp_slots.items[cg.tmp_next - 1];
}

/// As `tempSlot`, 16 bytes for a vector register's value.
fn tempSlot16(cg: *CodeGen) Error!Mem {
    if (cg.tmp16_next == cg.tmp16_slots.items.len) try cg.tmp16_slots.append(cg.gpa, try cg.allocSlot(16, 16));
    cg.tmp16_next += 1;
    return cg.tmp16_slots.items[cg.tmp16_next - 1];
}

/// Moves the results `resultMem` put in scratch slots to their registers,
/// and frees the scratch slots for the next instruction.
fn flushResults(cg: *CodeGen) Error!void {
    for (cg.pending.items) |p| switch (cg.homes[@backingInt(p.inst)]) {
        .reg => |r| try cg.loadMem(r, p.mem, cg.ir.typeOfIndex(p.inst, cg.ip)),
        .vreg => |v| {
            const ty = cg.ir.typeOfIndex(p.inst, cg.ip);
            if (cg.inVec(ty)) {
                try vector.loadMem(cg, v, p.mem, @intCast(Type.abiSize(cg.ip, ty)));
            } else try cg.loadFp(v, memVal(ty, p.mem));
        },
        .regs => |d| try cg.loadRegsMem(d, p.mem),
        else => unreachable,
    };
    cg.pending.clearRetainingCapacity();
    cg.tmp_next = 0;
    cg.tmp16_next = 0;
}

/// The frame memory of the value `*const` alloc `a` is initialized with
/// (`copy_of`), if the value has its own and is in place.
fn initializerMem(cg: *CodeGen, a: u32) ?Mem {
    if (cg.copy_of.count() == 0) return null;
    const v = cg.copy_of.get(a) orelse return null;
    if (v == elide.no_copy or cg.homes[v] != .slot or cg.ssa.live.items(.fwd)[v] != Ssa.no_tie) return null;
    const m = cg.homes[v].slot;
    return switch (m.base) {
        .reg => |r| if (r == .sp or r == .x29) m else null,
        .sym => null,
    };
}

fn slotFor(cg: *CodeGen, inst: Inst.Index, ty: Index) Error!Home {
    if (!Type.hasRuntimeBits(cg.ip, ty)) {
        cg.homes[@backingInt(inst)] = .none;
        return .none;
    }
    // Part of an alloc's frame region (`payload_region`), set when the
    // alloc was emitted.
    if (cg.payload_region.count() != 0 and cg.homes[@backingInt(inst)] == .slot) {
        var it = cg.payload_region.valueIterator();
        while (it.next()) |r| {
            if (r[0] == @backingInt(inst) or r[1] == @backingInt(inst)) return cg.homes[@backingInt(inst)];
        }
    }
    // The result of the block it exits, once that has its slot.
    if (cg.slot_alias.count() != 0) if (cg.slot_alias.get(@backingInt(inst))) |blk| if (cg.homes[blk] == .slot) {
        cg.homes[@backingInt(inst)] = cg.homes[blk];
        return cg.homes[blk];
    };
    // Values are only copied from and to, never addressed as a `*T`, so 16
    // bytes of alignment suffice (as in the x86_64 backend).
    const size = Type.abiSize(cg.ip, ty);
    const alignment = @min(Type.abiAlignment(cg.ip, ty), 16);
    // Values are emitted in layout order, so a slot whose value's interval
    // has ended can be shared; cold blocks' values get their own.
    const private = cg.copy_private.count() != 0 and cg.copy_private.contains(@backingInt(inst));
    const class = if (cg.live and !cg.in_cold and !private) Ssa.slotClass(size, alignment) else null;
    const home: Home = .{ .slot = if (class) |c| blk: {
        const f = &cg.emit.ssa;
        const off = try f.takeSlot(cg.gpa, inst, c) orelse (try cg.allocSlot(c.size, c.alignment)).baseOff();
        try f.holdSlot(cg.gpa, inst, off, c);
        break :blk .at(.sp, off);
    } else try cg.allocSlot(size, alignment) };
    cg.homes[@backingInt(inst)] = home;
    return home;
}

pub fn fate(cg: *const CodeGen, inst: Inst.Index) Ssa.Fate {
    return cg.ssa.live.items(.fate)[@backingInt(inst)];
}

// ---------------------------------------------------------------------------
// Registers

/// The registers the allocator hands out: the callee-saved x19-x28, which
/// no lowering uses as scratch and every call preserves, then x12-x15
/// (`scratch_regs`), which hold values whose intervals contain no
/// lowering that may write them and no call.
const alloc_regs = [_]Reg{ .x19, .x20, .x21, .x22, .x23, .x24, .x25, .x26, .x27, .x28, .x14, .x13, .x12, .x15 };
/// How many of `alloc_regs` calls preserve: x19-x28.
const saved_regs = 10;

/// The floating-point registers the allocator hands out, after
/// `alloc_regs`: d8-d15, whose low 64 bits every call preserves, enough
/// for the f32 and f64 values that have them.
const float_regs = [_]VReg{ .v8, .v9, .v10, .v11, .v12, .v13, .v14, .v15 };

/// Register `half` (0 the lower-numbered) of saved pair `k` (x19/x20 is 0).
fn pairReg(k: usize, half: u1) Reg {
    return @fromBackingInt(@intCast(19 + 2 * k + half));
}

/// The registers the allocator hands out after `float_regs`, to vectors
/// (`inVec`) and to floats that cross no call: v20-v29, which no lowering
/// uses as scratch (vector.zig's are v0-v7, v16-v19, v30 and v31) but
/// every call clobbers.
const vreg_first = 20;
const vreg_count = 10;

/// Gives the values `clobbers` marked their registers (`Ssa.allocate`)
/// and records the pairs the prologue saves: x19/x20 through x27/x28 in
/// bits 0-4 and d8/d9 through d14/d15 in bits 8-11 of `saved`, compact
/// unwind's frame-mode bits. A value that meets an inline assembly
/// statement (an operand, its result, or one live across it) takes none
/// of the registers an assembly statement names (`asmRegs`), and the
/// prologue saves the callee-saved ones for the caller, as LLVM does: a
/// call to JIT code that breaks the ABI relies on an empty statement that
/// clobbers them.
fn allocateRegs(cg: *CodeGen) Error!void {
    const f = &cg.emit.ssa;
    const live = f.live.slice();
    const reg = live.items(.reg);
    const fates = live.items(.fate);
    @memset(live.items(.hint), .{ Ssa.no_reg, Ssa.no_reg });
    // x19-x28 and d8-d15 survive the clobber points, the instructions
    // that may call (`callFree`); x12-x15 and v20-v29 do not, so a value
    // in one never crosses a clobber point unless it is split, and a
    // vector that crosses one stays in memory (`Ssa.want_vec`).
    try cg.split.resize(cg.gpa, cg.ir.instructions.len, false);
    cg.split.unsetAll();
    const survive = alloc_regs.len + float_regs.len;
    const n = survive + vreg_count;
    const survives: u32 = (1 << saved_regs) - 1 | ((1 << float_regs.len) - 1) << alloc_regs.len;
    var counts: std.ArrayList(u32) = .empty;
    defer counts.deinit(cg.gpa);
    var restrictions: [scratch_regs.len + 3]Ssa.Restriction = undefined;
    var n_restrictions: usize = 0;
    var asm_regs: u32 = 0;
    if (try f.asmCounts(cg.gpa, cg.ir, &counts)) |c| {
        asm_regs = cg.asmRegs();
        restrictions[0] = .{ .regs = asm_regs, .counts = c };
        n_restrictions = 1;
    }
    // The lowerings that write each scratch register; a clobber point
    // writes them all, which matters to the values it reads or computes:
    // the ones that cross it either survive it or are saved around it
    // (`split`).
    for (scratch_regs, &cg.scratch_counts) |r, *c| {
        restrictions[n_restrictions] = .{ .regs = allocBit(r), .counts = c.items };
        n_restrictions += 1;
    }
    const cl = f.clobbers.items;
    try cg.clobber_counts.resize(cg.gpa, cl.len);
    for (cg.clobber_counts.items, cl) |*c, x| c.* = x[0] + x[1];
    restrictions[n_restrictions] = .{ .regs = allocBit(.x12) | allocBit(.x13) | allocBit(.x14) | allocBit(.x15), .counts = cg.clobber_counts.items, .endpoints_only = true };
    n_restrictions += 1;
    // x15 holds the error return trace throughout (`trace_x15`).
    if (traceInX15(cg)) {
        try cg.always_counts.resize(cg.gpa, cl.len);
        for (cg.always_counts.items, 0..) |*c, q| c.* = @intCast(q);
        restrictions[n_restrictions] = .{ .regs = allocBit(.x15), .counts = cg.always_counts.items };
        n_restrictions += 1;
    }
    try int128.plan(cg);
    const used = f.allocate(alloc_regs.len, float_regs.len + vreg_count, survives, cg.pair_base, &cg.split, restrictions[0..n_restrictions]) | asm_regs;
    for (0..5) |k| if (used >> @intCast(2 * k) & 3 != 0) {
        cg.saved |= @as(u16, 1) << @intCast(k);
    };
    for (0..4) |k| if (used >> @intCast(alloc_regs.len + 2 * k) & 3 != 0) {
        cg.saved |= @as(u16, 0x100) << @intCast(k);
    };
    for (f.values.items(.inst)) |inst| {
        const i = @backingInt(inst);
        if (fates[i] != .normal or reg[i] >= n) continue;
        cg.homes[i] = if (live.items(.reg2)[i] != Ssa.no_reg)
            .{ .regs = .{ .lo = alloc_regs[reg[i]], .hi = alloc_regs[live.items(.reg2)[i]] } }
        else if (reg[i] < alloc_regs.len)
            .{ .reg = alloc_regs[reg[i]] }
        else if (reg[i] < survive)
            .{ .vreg = float_regs[reg[i] - alloc_regs.len] }
        else
            .{ .vreg = @fromBackingInt(@intCast(vreg_first + reg[i] - survive)) };
        if (reg[i] >= survive) cg.vregs = true;
    }
}

/// The registers lowerings write as scratch that may hold values whose
/// intervals contain no value or terminator that may write them
/// (`scratchUse`). x9-x11 hold every lowering's operands and x16-x17 its
/// addresses, so they hold no values.
const scratch_regs = [_]Reg{ .x12, .x13, .x14, .x15 };
const scratch_mask: u32 = 1 << 12 | 1 << 13 | 1 << 14 | 1 << 15;

/// Register `r`'s bit as `Ssa.allocate` numbers `alloc_regs`.
fn allocBit(r: Reg) u32 {
    return @as(u32, 1) << @intCast(std.mem.findScalar(Reg, &alloc_regs, r).?);
}

/// `trace_x15`, before `setupParams` sets it, by the same rule.
fn traceInX15(cg: *CodeGen) bool {
    return cg.fn_ty.cc == .auto and cg.emit.zcu.fe.any_error_tracing;
}

/// x19-x28, which the prologue saves and the epilogue restores.
const callee_saved_mask: u32 = 0x3ff << 19;
/// The registers whose writes `checkWrites` checks: those values may get.
const checked_mask: u32 = scratch_mask | callee_saved_mask;

/// The registers of `scratch_regs` value `inst`'s lowering may write,
/// decided before allocation, so that no value that lives across it, or
/// that it reads last or computes, lives in them. `checkWrites` fails a
/// function whose lowering writes one this did not list.
fn scratchUse(cg: *CodeGen, inst: Inst.Index) u32 {
    const ir = cg.ir;
    const tag = ir.instructions.items(.tag)[@backingInt(inst)];
    const x12: u32 = 1 << 12;
    // The wide-integer lowerings loop through x12-x14.
    const Wide = struct {
        cg: *CodeGen,
        found: *bool,
        const Self = @This();
        pub fn use(c: Self, r: Ref) void {
            const t = c.cg.typeOf(r);
            if (t != .none and c.cg.isWideInt(t)) c.found.* = true;
        }
    };
    var wide = false;
    Ssa.forEachOperand(ir, inst, Wide{ .cg = cg, .found = &wide });
    const ty = ir.typeOfIndex(inst, cg.ip);
    if (wide or (ty != .none and cg.isWideInt(ty))) return scratch_mask;
    return switch (tag) {
        .arg => if (cg.plain_args) 0 else scratch_mask,
        .alloc, .block, .loop, .dbg_stmt, .dbg_inline_begin, .dbg_inline_end => 0,
        .struct_field_ptr, .struct_field_val, .slice_ptr, .slice_len, .slice, .ptr_add, .ptr_elem_ptr, .slice_elem_ptr => 0,
        .add_wrap, .sub_wrap, .mul_wrap, .bit_and, .bit_or, .xor, .shl, .shr, .not => 0,
        .cmp_lt, .cmp_lte, .cmp_eq, .cmp_gte, .cmp_gt, .cmp_neq, .is_non_null, .is_non_err => 0,
        .intcast, .trunc, .bitcast, .int_from_bool, .int_from_ptr, .ptr_from_int => 0,
        .optional_payload, .optional_payload_ptr, .wrap_optional, .unwrap_errunion_payload, .unwrap_errunion_err, .wrap_errunion_payload, .wrap_errunion_err, .get_union_tag => 0,
        // A pointer in memory is loaded into x11 (`ptrMem`); copies go
        // through x9, x10, x16 and x17 (`copyMem`).
        .load, .store => 0,
        // The element's address is computed into x12 (`elemAddrTo`).
        .slice_elem_val => x12,
        // Functions without the trace in x15 load it there for it
        // (`call`).
        .call => if (ir.instructions.items(.data)[@backingInt(inst)].pl_op.operand.toInterned() == cg.emit.zcu.returnError())
            @as(u32, if (cg.traceInX15()) 0 else 1 << 15)
        else
            scratch_mask,
        else => scratch_mask,
    };
}

/// `scratchUse` for block `block`'s terminator: none for jumps and
/// branches, which write a block result only to its slot, except for the
/// compare a branch lowers when it is fused, or for a switch on a scalar,
/// which compares in x9-x11 and x16-x17.
fn termScratch(cg: *CodeGen, block: Ssa.Block.Index) u32 {
    const term = cg.ssa.blocks.items[@backingInt(block)].term;
    return switch (term.tag) {
        .fallthrough, .noreturn, .unreach, .jump => 0,
        // A compare fused into the branch is lowered here (`condFlags`).
        .branch => if (Ssa.branchCond(cg.ir, term).toIndex()) |c| (if (cg.fate(c) == .fused) cg.scratchUse(c) else 0) else 0,
        .switch_br => if (cg.isWideInt(cg.typeOf(cg.ir.instructions.items(.data)[@backingInt(term.inst)].pl_op.operand))) scratch_mask else 0,
        // Loading a result of an odd size into x0 or x1 (`loadBytes`); a
        // result in memory is copied through x9, x10, x16 and x17 to the
        // result pointer, in x11.
        .ret => ret: {
            const size = Type.abiSize(cg.ip, cg.fn_ty.return_type);
            const last = if (size > 8) size - 8 else size;
            break :ret if (size <= 16 and last != 0 and !std.math.isPowerOfTwo(last)) 1 << 13 else 0;
        },
    };
}

/// `scratch_counts`, `scratch_values` and `scratch_terms`, after
/// `Ssa.plan`, whose fates `scratchUse` reads. A clobber point writes
/// every caller-saved register; its counts are not here.
fn planScratch(cg: *CodeGen) Error!void {
    const f = cg.ssa;
    cg.plain_args = try cg.argsPlain();
    var cls: [scratch_regs.len][]u32 = undefined;
    for (&cg.scratch_counts, &cls) |*c, *cl| {
        try c.resize(cg.gpa, f.clobbers.items.len);
        cl.* = c.items;
        cl.*[0] = 0;
        cl.*[1] = 0;
    }
    try cg.scratch_values.resize(cg.gpa, f.values.len);
    try cg.scratch_terms.resize(cg.gpa, f.blocks.items.len);
    @memset(cg.scratch_terms.items, 0);
    var counts: [scratch_regs.len]u32 = @splat(0);
    for (f.layout.items) |block| {
        const b = f.blocks.items[@backingInt(block)];
        for (b.start..b.start + b.len) |i| {
            const inst = f.values.items(.inst)[i];
            const clobber = !std.meta.eql(f.clobbers.items[2 * i + 2], f.clobbers.items[2 * i + 1]);
            const m = if (f.live.items(.fate)[@backingInt(inst)] == .dead or clobber) 0 else cg.scratchUse(inst);
            cg.scratch_values.items[i] = m;
            for (scratch_regs, &counts, cls) |r, *n, cl| {
                if (m & regBit(r) != 0) n.* += 1;
                cl[2 * i + 2] = n.*;
                cl[2 * i + 3] = n.*;
            }
        }
        const m = cg.termScratch(block);
        cg.scratch_terms.items[@backingInt(block)] = m;
        for (scratch_regs, &counts, cls) |r, *n, cl| {
            if (m & regBit(r) != 0) n.* += 1;
            cl[2 * (b.start + b.len) + 1] = n.*;
            cl[2 * (b.start + b.len) + 2] = n.*;
        }
    }
}

/// Whether `setupParams` moves every argument home without `scratch_regs`:
/// none arrives through a pointer (x12) or is stored in pieces (x13).
fn argsPlain(cg: *CodeGen) Error!bool {
    const ir = cg.ir;
    var n: usize = 0;
    for (ir.mainBody()) |inst| {
        if (ir.instructions.items(.tag)[@backingInt(inst)] != .arg) break;
        n += 1;
    }
    const tys = try cg.gpa.alloc(Index, n);
    defer cg.gpa.free(tys);
    const locs = try cg.gpa.alloc(ArgLoc, n);
    defer cg.gpa.free(locs);
    for (ir.mainBody()[0..n], tys) |inst, *ty| ty.* = ir.instructions.items(.data)[@backingInt(inst)].arg.ty;
    if (isC(cg.fn_ty.cc)) {
        _ = cg.cArgs(cg.fn_ty.cc, tys, null, locs);
    } else _ = cg.autoArgs(tys, locs);
    for (tys, locs) |ty, l| {
        const size = Type.abiSize(cg.ip, ty);
        switch (l) {
            .none, .fpr, .stack => {},
            .gpr => if (size > 8 or !std.math.isPowerOfTwo(size)) return false,
            .gpr_pair => if (!std.math.isPowerOfTwo(size - 8)) return false,
            else => return false,
        }
    }
    return true;
}

/// The general-purpose registers home `h` occupies, as `Encoder.written`
/// holds them.
fn homeRegs(h: Home) u32 {
    return switch (h) {
        .reg => |r| regBit(r),
        .regs => |p| regBit(p.lo) | regBit(p.hi),
        else => 0,
    };
}

fn regBit(r: Reg) u32 {
    return if (@backingInt(r) <= 30) @as(u32, 1) << @intCast(@backingInt(r)) else 0;
}

/// The registers value `inst` writes as its own (`checkWrites`): its
/// result's, an overflow pair's fields', and the promoted variable a
/// store writes. Inline assembly may write any: the values that meet it
/// keep out of the registers it names (`asmRegs`) and of `scratch_regs`
/// (a clobber point).
fn ownRegs(cg: *CodeGen, inst: Inst.Index) u32 {
    const i = @backingInt(inst);
    var m = homeRegs(cg.homes[i]);
    const ir = cg.ir;
    switch (ir.instructions.items(.tag)[i]) {
        .assembly => m |= checked_mask,
        // A tail call restores x19-x28 before it branches.
        .call => if (ir.extraData(Ir.Call, ir.instructions.items(.data)[i].pl_op.payload).data.flags.always_tail) {
            m |= callee_saved_mask;
        },
        .store => if (ir.instructions.items(.data)[i].bin_op.lhs.toIndex()) |a| {
            m |= homeRegs(cg.homes[@backingInt(a)]);
        },
        else => {},
    }
    if (cg.fate(inst) == .pair) for (cg.ssa.pairs.get(i).?) |fld| {
        if (fld != Ssa.no_tie) m |= homeRegs(cg.homes[fld]);
    };
    return m;
}

/// Fails unless the registers the encoder saw written since it cleared
/// `written` are ones value `inst` (or a terminator, for null) may write:
/// `planned` (`scratchUse`), every caller-saved one at a clobber point,
/// and its own (`ownRegs`).
fn checkWrites(cg: *CodeGen, inst: ?Inst.Index, planned: u32, clobber: bool, own: u32) Error!void {
    var allowed = planned | own;
    if (clobber) allowed |= Encoder.caller_saved;
    // Its callers keep values in every other register across a call of it
    // (`callFree`, `call`).
    if (cg.ir.func == cg.emit.zcu.returnError()) allowed = 0;
    const bad = cg.e.written & checked_mask & ~allowed;
    if (bad == 0) return;
    const r: Reg = @fromBackingInt(@intCast(@ctz(bad)));
    if (inst) |x| return cg.fail("internal error: '{t}' writes {t}, which may hold a value", .{ cg.ir.instructions.items(.tag)[@backingInt(x)], r });
    return cg.fail("internal error: a terminator writes {t}, which may hold a value", .{r});
}

/// The allocator's registers (as `allocateRegs` numbers them) that an
/// inline assembly statement in the function names: in its template, as
/// an operand's `{xN}`, or as a clobber; and v20-v29, then v8-v15, when a
/// statement has so many SIMD operands that `asmVReg` may give one of
/// them out after the scratch registers.
fn asmRegs(cg: *CodeGen) u32 {
    const ir = cg.ir;
    const ip = cg.ip;
    var mask: u32 = 0;
    for (cg.emit.ssa.values.items(.inst)) |inst| {
        if (ir.instructions.items(.tag)[@backingInt(inst)] != .assembly) continue;
        const extra = ir.extraData(Ir.Asm, ir.instructions.items(.data)[@backingInt(inst)].ty_pl.payload);
        const source = ip.stringSlice(extra.data.source);
        for (alloc_regs, 0..) |r, k| {
            if (mentionsReg(source, @backingInt(r)) or extra.data.gpr_clobbers >> @intCast(@backingInt(r)) & 1 != 0) mask |= @as(u32, 1) << @intCast(k);
        }
        const named_v = cg.asmNamedVRegs(extra.data, extra.end);
        for (float_regs, 0..) |v, k| {
            if (named_v >> @intCast(@backingInt(v)) & 1 != 0) mask |= @as(u32, 1) << @intCast(alloc_regs.len + k);
        }
        const vreg_bits: u32 = ((@as(u32, 1) << vreg_count) - 1) << (alloc_regs.len + float_regs.len);
        var scratch_free: u32 = 0;
        for (asm_scratch_vregs) |r| scratch_free += @intFromBool(named_v >> r & 1 == 0);
        for (0..vreg_count) |k| {
            const r: u5 = @intCast(vreg_first + k);
            if (named_v >> r & 1 != 0) mask |= @as(u32, 1) << @intCast(alloc_regs.len + float_regs.len + k);
        }
        var vec_ops: u32 = 0;
        var i = extra.end;
        for (0..extra.data.outputs_len + extra.data.inputs_len) |_| {
            const op = ir.extraData(Ir.Asm.Operand, i).data;
            i += 3;
            const c = asmAlternative(std.mem.trimStart(u8, ip.stringSlice(op.constraint), "=+&"));
            if (vecConstraint(c) != null) vec_ops += 1;
            const r = parseReg(regConstraint(c) orelse continue) orelse continue;
            if (std.mem.findScalar(Reg, &alloc_regs, r.reg)) |k| mask |= @as(u32, 1) << @intCast(k);
        }
        // `asmVReg` gives out the scratch registers first, then v20-v29.
        if (vec_ops > scratch_free) mask |= vreg_bits;
        if (vec_ops + @popCount(named_v) > 24) mask |= ((@as(u32, 1) << float_regs.len) - 1) << alloc_regs.len;
    }
    return mask;
}

/// The SIMD registers an inline assembly statement names, a bit each: in
/// its template, as a clobber, or as the `{v3}` of an operand, which start
/// at `ops`. `w` and `x` operands get others.
fn asmNamedVRegs(cg: *CodeGen, extra: Ir.Asm, ops: usize) u32 {
    const source = cg.ip.stringSlice(extra.source);
    var named: u32 = extra.vec_clobbers;
    for (0..32) |r| {
        if (mentionsVReg(source, @intCast(r))) named |= @as(u32, 1) << @intCast(r);
    }
    for (0..extra.outputs_len + extra.inputs_len) |k| {
        const op = cg.ir.extraData(Ir.Asm.Operand, @intCast(ops + 3 * k)).data;
        const c = asmAlternative(std.mem.trimStart(u8, cg.ip.stringSlice(op.constraint), "=+&"));
        if (vecRegConstraint(c)) |v| named |= @as(u32, 1) << @intCast(@backingInt(v));
    }
    return named;
}

// `Ssa.liveness` and `Ssa.plan` hooks.

/// Whether value `inst`'s lowering may write a register a value holds:
/// one that may call (`callFree`), which clobbers v20-v29; nothing
/// clobbers x19-x28 or d8-d15. Also marks the values that want a
/// register: scalars in general-purpose registers, f32 and f64 in
/// floating-point ones, and vectors in v20-v29 (`inVec`), other than
/// allocs (`Ssa.plan` promotes variables) and block results.
pub fn clobbers(cg: *CodeGen, inst: Inst.Index) bool {
    if (cg.emit.ssa.no_regs) return false;
    const live = cg.emit.ssa.live.slice();
    switch (cg.ir.instructions.items(.tag)[@backingInt(inst)]) {
        .alloc, .block => return false,
        // Read from the slice's registers if it gets them, taking none of
        // its own (`lengthenIntervals`).
        .slice_ptr, .slice_len => {
            const b = cg.ir.instructions.items(.data)[@backingInt(inst)].ty_op.operand.toIndex();
            if (b != null and live.items(.reg)[@backingInt(b.?)] == Ssa.want_pair) {
                cg.pair_base[@backingInt(inst)] = @backingInt(b.?);
                return false;
            }
        },
        else => {},
    }
    const ty = cg.ir.typeOfIndex(inst, cg.ip);
    if (cg.inGpr(ty) or cg.inFloat(ty)) {
        live.items(.reg)[@backingInt(inst)] = if (cg.inGpr(ty)) Ssa.want_reg else Ssa.want_float;
        live.items(.tie)[@backingInt(inst)] = cg.tiedOperand(inst);
    } else if (cg.inVec(ty)) {
        live.items(.reg)[@backingInt(inst)] = Ssa.want_vec;
        live.items(.tie)[@backingInt(inst)] = cg.wrapperOperand(inst);
    } else if (cg.inPair(ty) and cg.pairResult(inst)) {
        live.items(.reg)[@backingInt(inst)] = Ssa.want_pair;
        live.items(.tie)[@backingInt(inst)] = int128.tiedOperand(cg, inst);
    }
    return !cg.callFree(inst);
}

/// Whether value `inst`, of a type `inPair`, is computed by code that can
/// leave it in two registers: a load or a copy of 16 bytes, a `slice`, an
/// optional's or error union's wrapping or unwrapping, an argument, an
/// `.auto` call's result (x0 and x1), or an operation on 128-bit integers
/// that `int128.gen` computes. Other values of those types stay in
/// memory, where their lowerings write them.
fn pairResult(cg: *CodeGen, inst: Inst.Index) bool {
    const data = cg.ir.instructions.items(.data)[@backingInt(inst)];
    return switch (cg.ir.instructions.items(.tag)[@backingInt(inst)]) {
        .load, .slice, .slice_elem_val, .struct_field_val, .bitcast => true,
        .optional_payload, .wrap_optional, .unwrap_errunion_payload, .wrap_errunion_payload, .wrap_errunion_err => true,
        .arg => !isC(cg.fn_ty.cc),
        .call => !isC(cg.calleeType(data.pl_op.operand).cc),
        else => int128.lowers(cg, inst) == .pair,
    };
}

/// Whether `inst`'s lowering certainly makes no call (`bl`, `blr`), so
/// values in v20-v29 survive it. Instructions not known to be call-free
/// count as calls; `genBlock` asserts that the others call nothing.
fn callFree(cg: *CodeGen, inst: Inst.Index) bool {
    const ir = cg.ir;
    const data = ir.instructions.items(.data)[@backingInt(inst)];
    if (vector.lowers(cg, inst)) return true;
    if (int128.lowers(cg, inst) != null or int128.isOverflow(cg, inst)) return true;
    return switch (ir.instructions.items(.tag)[@backingInt(inst)]) {
        .arg, .alloc, .block, .loop, .repeat, .br, .cond_br, .switch_br, .dbg_stmt, .dbg_inline_begin, .dbg_inline_end => true,
        .load, .store, .struct_field_ptr, .struct_field_val, .ptr_elem_ptr, .slice_elem_ptr, .ptr_add => true,
        .slice_elem_val, .array_elem_val, .slice_ptr, .slice_len, .slice, .vector_store_elem => true,
        .is_non_null, .is_non_err, .optional_payload, .optional_payload_ptr, .optional_payload_ptr_set, .wrap_optional => true,
        .unwrap_errunion_payload, .unwrap_errunion_err, .unwrap_errunion_payload_ptr, .errunion_payload_ptr_set => true,
        .wrap_errunion_payload, .wrap_errunion_err, .aggregate_init, .union_init, .get_union_tag, .set_union_tag => true,
        .memcpy, .memmove, .memset => !cg.memCall(inst),
        .int_from_bool, .int_from_ptr, .ret_addr, .frame_addr => true,
        .save_err_return_trace_index, .err_return_trace, .set_err_return_trace => true,
        // Unless the template calls; a system call keeps v0-v31.
        .assembly => !asmCalls(cg.ip.stringSlice(ir.extraData(Ir.Asm, data.ty_pl.payload).data.source)),
        // `returnError` writes only x0-x11, x16, x17 and lr
        // (`checkWrites`), and no vector register.
        .call => data.pl_op.operand.toInterned() == cg.emit.zcu.returnError() or vector.intrinsic(cg, data.pl_op.operand) != null,
        // Integers in a register, and f32 and f64, have instructions.
        .add_wrap, .sub_wrap, .mul_wrap, .bit_and, .bit_or, .xor, .shl, .shr, .div_trunc, .div_floor, .div_ceil => cg.nativeScalar(cg.typeOf(data.bin_op.lhs)),
        // A float remainder calls fmod.
        .rem, .mod => cg.inGpr(cg.typeOf(data.bin_op.lhs)),
        .cmp_lt, .cmp_lte, .cmp_eq, .cmp_gte, .cmp_gt, .cmp_neq => cg.nativeScalar(cg.typeOf(data.bin_op.lhs)),
        .add_float, .sub_float, .mul_float, .div_float, .min_float, .max_float => cg.nativeScalar(cg.typeOf(data.bin_op.lhs)),
        .neg_float, .abs_float, .sqrt => cg.nativeScalar(cg.typeOf(data.un_op)),
        .add_with_overflow, .sub_with_overflow, .mul_with_overflow => cg.nativeScalar(cg.typeOf(ir.extraData(Ir.Bin, data.ty_pl.payload).data.lhs)),
        .not, .intcast, .trunc => cg.nativeScalar(data.ty_op.ty) and cg.nativeScalar(cg.typeOf(data.ty_op.operand)),
        // Bitcasts copy.
        .bitcast => true,
        .floor, .ceil, .round, .trunc_float => cg.fpType(cg.typeOf(data.un_op)) != null,
        .mul_add => cg.fpType(cg.typeOf(data.pl_op.operand)) != null,
        .float_cast => cvtType(Type.floatBits(cg.ip, data.ty_op.ty)) != null and cvtType(Type.floatBits(cg.ip, cg.typeOf(data.ty_op.operand))) != null,
        .float_from_int => cg.fpType(data.ty_op.ty) != null and Type.intInfo(cg.ip, cg.typeOf(data.ty_op.operand)).bits <= 64,
        .int_from_float => cg.fpType(cg.typeOf(data.ty_op.operand)) != null and Type.intInfo(cg.ip, data.ty_op.ty).bits <= 64,
        .clz, .ctz, .popcount, .byte_swap, .bit_reverse => cg.nativeScalar(cg.typeOf(data.ty_op.operand)),
        // Instructions or loops of them, without LSE too.
        .atomic_load, .atomic_store, .atomic_rmw, .cmpxchg => true,
        .ptr_from_int, .error_name, .cmp_lt_errors_len => true,
        else => false,
    };
}

/// Whether `ty`'s scalar operations lower to instructions (`callFree`):
/// integers in a general-purpose register, f32, and f64.
fn nativeScalar(cg: *CodeGen, ty: Index) bool {
    if (cg.isFloat(ty)) return Type.floatBits(cg.ip, ty) == 32 or Type.floatBits(cg.ip, ty) == 64;
    return cg.inGpr(ty);
}

/// As `inFloat`, for a vector only call-clobbered registers hold
/// (`Ssa.want_vec`): 16 bytes or fewer of lanes (`vector.Shape`), not
/// bool vectors, which are bits; or a struct that wraps one
/// (`shared_vector.wrappedField`).
pub fn inVec(cg: *CodeGen, ty: Index) bool {
    if (vector.inVreg(cg.ip, ty)) return true;
    const i = shared_vector.wrappedField(cg.ip, ty) orelse return false;
    return cg.inVec(cg.ip.structInfo(ty).field_types[i]);
}

/// The operand a struct that wraps a vector, or the vector it wraps, is a
/// copy of (`vector.copy`), whose register it may take (`Live.tie`).
fn wrapperOperand(cg: *CodeGen, inst: Inst.Index) u32 {
    const ir = cg.ir;
    const data = ir.instructions.items(.data)[@backingInt(inst)];
    const ref: Ref = switch (ir.instructions.items(.tag)[@backingInt(inst)]) {
        .struct_field_val => ref: {
            const op = ir.extraData(Ir.StructField, data.ty_pl.payload).data.operand;
            if (!cg.inVec(cg.typeOf(op))) return Ssa.no_tie;
            break :ref op;
        },
        .aggregate_init => ref: {
            const i = shared_vector.wrappedField(cg.ip, data.ty_pl.ty) orelse return Ssa.no_tie;
            break :ref ir.refSlice(ir.extraData(Ir.Aggregate, data.ty_pl.payload).end, i + 1)[i];
        },
        else => return Ssa.no_tie,
    };
    return if (ref.toIndex()) |i| @backingInt(i) else Ssa.no_tie;
}

/// The operand whose register value `inst` may take when the operand dies
/// there (`Live.tie`): the first of the lowerings that read every operand
/// before they write the result register, or write it once from all of
/// them (`binOp`, `condFlags`, loads, `elemAddrTo`, the float
/// instructions with native registers).
fn tiedOperand(cg: *CodeGen, inst: Inst.Index) u32 {
    const data = cg.ir.instructions.items(.data)[@backingInt(inst)];
    const ref: Ref = switch (cg.ir.instructions.items(.tag)[@backingInt(inst)]) {
        .add_wrap, .sub_wrap, .mul_wrap, .bit_and, .bit_or, .xor, .shl, .shr, .div_trunc, .div_floor, .div_ceil, .rem, .mod => data.bin_op.lhs,
        .cmp_lt, .cmp_lte, .cmp_eq, .cmp_gte, .cmp_gt, .cmp_neq => data.bin_op.lhs,
        .not, .load, .float_cast => data.ty_op.operand,
        .add_float, .sub_float, .mul_float, .div_float, .min_float, .max_float => data.bin_op.lhs,
        .neg_float, .abs_float, .sqrt => data.un_op,
        .ptr_elem_ptr, .ptr_add => cg.ir.extraData(Ir.Bin, data.ty_pl.payload).data.lhs,
        else => return Ssa.no_tie,
    };
    return if (ref.toIndex()) |i| @backingInt(i) else Ssa.no_tie;
}

pub fn termClobbers(_: *CodeGen, _: Ssa.Block.Index) bool {
    return false;
}

/// For `view.plan`: a load of `ty` in memory, which nothing else plans.
pub fn viewable(cg: *CodeGen, l: Inst.Index, ty: Index) bool {
    return cg.homes[@backingInt(l)] == .none and !cg.passInRegs(ty) and !cg.inPair(ty) and !cg.inVec(ty) and !cg.extendsWide(ty);
}

/// Whether `ty`'s values live in two general-purpose registers when they
/// get registers, and variables of it are promoted to two (`Ssa.plan`):
/// slices, optional slices, error unions with an 8-byte aligned payload
/// of 8 bytes (the error code in the low eightbyte, the payload in the
/// high one), and 128-bit integers (`int128.zig`); all 16 bytes, the low
/// eightbyte at offset 0.
pub fn inPair(cg: *CodeGen, ty: Index) bool {
    const ip = cg.ip;
    return switch (Type.class(ip, ty)) {
        .pointer => Type.isSlice(ip, ty),
        // Not an optional `[]allowzero T`, which has a flag after the slice.
        .optional => blk: {
            const child = Type.childType(ip, ty);
            break :blk Type.class(ip, child) == .pointer and Type.isSlice(ip, child) and Type.abiSize(ip, ty) == 16;
        },
        .error_union => blk: {
            const payload = ip.keyPayload(.error_union_type, ty).payload_type;
            break :blk Type.abiAlignment(ip, payload) == 8 and Type.abiSize(ip, payload) == 8;
        },
        .int => int128.is128(ip, ty),
        else => false,
    };
}

/// As `inPair`, for one floating-point register: f32 and f64.
pub fn inFloat(cg: *CodeGen, ty: Index) bool {
    if (Type.class(cg.ip, ty) != .float) return false;
    const bits = Type.floatBits(cg.ip, ty);
    return bits == 32 or bits == 64;
}

const no_base = std.math.maxInt(u32);

/// In `Ssa.plan`, after forwarding: each `slice_ptr` and `slice_len` of a
/// slice that wants two registers (`clobbers`) gets `want_fold`, and the
/// slice (or the value its load forwards) in `pair_base`, for
/// `Ssa.allocate`: it takes no register when the slice has two, and its
/// users read the slice's (`genInst`). The slice lives as long as it does.
pub fn lengthenIntervals(cg: *CodeGen) void {
    const f = cg.ssa;
    const live = f.live.slice();
    const def = live.items(.def);
    const end = live.items(.end);
    const crosses = live.items(.crosses);
    const fwd = live.items(.fwd);
    const cl = f.clobbers.items;
    for (f.values.items(.inst)) |inst| {
        const v = @backingInt(inst);
        if (cg.pair_base[v] == no_base) continue;
        if (live.items(.fate)[v] == .dead) {
            cg.pair_base[v] = no_base;
            continue;
        }
        var b = cg.pair_base[v];
        if (fwd[b] != Ssa.no_tie) b = fwd[b];
        end[b] = @max(end[b], end[v]);
        crosses[b] = crosses[b] or crosses[v] or cl[end[b]][0] != cl[def[b]][0];
        live.items(.reg)[v] = Ssa.want_fold;
        live.items(.tie)[v] = Ssa.no_tie;
        cg.pair_base[v] = b;
    }
}

/// Whether `ty`'s values fit a general-purpose register.
pub fn inGpr(cg: *CodeGen, ty: Index) bool {
    const ip = cg.ip;
    return switch (Type.class(ip, ty)) {
        .bool => true,
        .int => Type.intInfo(ip, ty).bits -% 1 < 64,
        .pointer => !Type.isSlice(ip, ty),
        .optional => Type.optionalReprIsPtr(ip, Type.childType(ip, ty)),
        .error_set, .@"enum" => cg.passInRegs(ty),
        else => false,
    };
}

/// Whether condition `inst` can be computed by the branch it decides.
pub fn fusable(cg: *CodeGen, inst: Inst.Index) bool {
    const data = cg.ir.instructions.items(.data)[@backingInt(inst)];
    return switch (cg.ir.instructions.items(.tag)[@backingInt(inst)]) {
        .cmp_lt, .cmp_lte, .cmp_eq, .cmp_gte, .cmp_gt, .cmp_neq => blk: {
            const ty = cg.typeOf(data.bin_op.lhs);
            break :blk !cg.isFloat(ty) and ((!cg.isWideInt(ty) and cg.passInRegs(ty)) or int128.is128(cg.ip, ty));
        },
        .is_non_err, .is_non_null, .cmp_lt_errors_len => true,
        .reduce => vector.fusable(cg, inst),
        else => false,
    };
}

/// Whether an overflow operation on integers of `bits` bits leaves its
/// overflow in one condition of the flags (`overflowOp`): adds and subs,
/// a compare of the truncated result, or of a 64-bit product's high half.
pub fn ovfFlagsOnly(_: *CodeGen, tag: Inst.Tag, bits: u16) bool {
    return tag != .mul_with_overflow or bits <= 32 or bits == 64;
}

/// The memory of a result slot. For a value in a register, a scratch slot
/// that `flushResults` moves to the register when the instruction's code
/// is done, after it read its operands.
pub fn resultMem(cg: *CodeGen, inst: Inst.Index, ty: Index) Error!?Mem {
    if (cg.in_place.count() != 0) if (cg.in_place.get(@backingInt(inst))) |ptr| {
        // An address in memory goes through a register that no copy into
        // it uses (`copyTo`).
        const base: Reg = if (cg.ir.instructions.items(.tag)[@backingInt(inst)] == .unwrap_errunion_payload) .x11 else .x13;
        if (ptr == .none) {
            try cg.loadMem(base, cg.ret_ptr_slot.?, .usize_type);
            return .at(base, 0);
        }
        switch (try cg.locOf(ptr)) {
            .addr => |m| return m,
            .reg => |r| return .at(r, 0),
            else => {
                try cg.load(base, ptr);
                return .at(base, 0);
            },
        }
    };
    if (cg.homes[@backingInt(inst)] == .reg or cg.homes[@backingInt(inst)] == .vreg or cg.homes[@backingInt(inst)] == .regs) {
        if (!Type.hasRuntimeBits(cg.ip, ty)) return null;
        const m = if (cg.homes[@backingInt(inst)] == .reg) try cg.tempSlot() else try cg.tempSlot16();
        try cg.pending.append(cg.gpa, .{ .inst = inst, .mem = m });
        return m;
    }
    return switch (try cg.slotFor(inst, ty)) {
        .slot => |m| m,
        else => null,
    };
}

pub fn passInRegs(cg: *CodeGen, ty: Index) bool {
    const size = Type.abiSize(cg.ip, ty);
    return size == 1 or size == 2 or size == 4 or size == 8;
}

fn callsPreserveNone(cg: *CodeGen) bool {
    const ir = cg.ir;
    for (cg.ssa.values.items(.inst)) |inst| {
        if (ir.instructions.items(.tag)[@backingInt(inst)] != .call) continue;
        const callee = ir.instructions.items(.data)[@backingInt(inst)].pl_op.operand;
        if (cg.calleeType(callee).cc == .aarch64_preserve_none) return true;
    }
    return false;
}

/// The size of the outgoing argument area: the most any call's stack
/// arguments need.
fn outgoingArgsSize(cg: *CodeGen) Error!u32 {
    const ir = cg.ir;
    var max: u32 = 0;
    var tys: std.ArrayList(Index) = .empty;
    defer tys.deinit(cg.gpa);
    for (cg.ssa.values.items(.inst)) |inst| {
        if (ir.instructions.items(.tag)[@backingInt(inst)] != .call) continue;
        const data = ir.instructions.items(.data)[@backingInt(inst)];
        const extra = ir.extraData(Ir.Call, data.pl_op.payload);
        const args = ir.refSlice(extra.end, extra.data.args_len);
        const callee_ty = cg.calleeType(data.pl_op.operand);
        try tys.resize(cg.gpa, args.len);
        for (args, tys.items) |a, *t| t.* = cg.typeOf(a);
        max = @max(max, if (isC(callee_ty.cc)) cg.cArgs(callee_ty.cc, tys.items, if (callee_ty.is_var_args) callee_ty.param_types.len else null, null) else cg.autoArgs(tys.items, null));
    }
    return std.mem.alignForward(u32, max, 16);
}

/// Copy elision decided before liveness (`elide`).
fn planCopies(cg: *CodeGen) Error!void {
    elide.resultAlloc(cg);
    try elide.initializers(cg);
    try elide.blockResults(cg);
}

/// Before allocation, after `view.plan`: the loads read in place and the
/// aggregates and calls built in place (`elide.planDeferred`).
fn planDeferred(cg: *CodeGen) Error!void {
    if (cg.views.bit_length == 0) try cg.views.resize(cg.gpa, cg.ir.instructions.len, false);
    const pred = try cg.gpa.alloc(u32, cg.ssa.blocks.items.len);
    defer cg.gpa.free(pred);
    try elide.planDeferred(cg, pred);
}

// `elide` hooks.

/// The result's memory is read through the pointer the caller passed.
pub fn readResult(cg: *CodeGen, l: Inst.Index, _: bool) void {
    cg.homes[@backingInt(l)] = .{ .result = 0 };
}

pub fn readInPlace(cg: *CodeGen, l: Inst.Index) void {
    cg.views.set(@backingInt(l));
}

pub fn placed(cg: *CodeGen, inst: Inst.Index) bool {
    return cg.homes[@backingInt(inst)] != .none or cg.views.isSet(@backingInt(inst));
}

pub fn loadsInPlace(cg: *CodeGen, ty: Index) bool {
    return !cg.passInRegs(ty) and !cg.inPair(ty) and !cg.inVec(ty) and !cg.extendsWide(ty) and !cg.paddedVector(ty);
}

/// Whether `ty` is a vector larger than its elements. A load or store
/// through a pointer leaves the padding alone, as LLVM's do: the pointer
/// may be to an array of the elements, with something else after it.
pub fn paddedVector(cg: *CodeGen, ty: Index) bool {
    return cg.ip.keyTag(ty) == .vector_type and Type.laneBytes(cg.ip, ty) != Type.abiSize(cg.ip, ty);
}

pub fn keptPointer(cg: *CodeGen, p: u32) ?u32 {
    const reg = cg.ssa.live.items(.reg)[p];
    // A variable `Ssa.plan` may keep in registers has no memory to read,
    // and a slice's pointer read from the slice's registers is not a value
    // of its own.
    if (reg == Ssa.want_fold or (cg.ir.instructions.items(.tag)[p] == .alloc and Ssa.wants(reg))) return null;
    return p;
}

pub fn deferOperands(_: *CodeGen, _: Inst.Index, _: []const Inst.Index) void {}

pub fn convertsInPlace(_: *CodeGen, _: Inst.Index) bool {
    return false;
}

pub fn aliased(_: *CodeGen, _: u32) bool {
    return false;
}

/// The calling convention of call `data`'s callee.
pub fn calleeCc(cg: *CodeGen, data: Inst.Data) InternPool.CallingConvention {
    return cg.calleeType(data.pl_op.operand).cc;
}

fn calleeType(cg: *CodeGen, callee: Ref) InternPool.FuncType {
    const ip = cg.ip;
    const ty = cg.typeOf(callee);
    return ip.keyPayload(.func_type, if (Type.class(ip, ty) == .pointer) Type.ptrInfo(ip, ty).child else ty);
}

// ---------------------------------------------------------------- `.auto`

/// How `.auto` passes a value: in one or two general registers (x0-x7,
/// the value's bytes; one register holds a value of 1, 2, 4, or 8 bytes
/// extended like a load), in a vector register (v0-v7: floats of 16, 32,
/// and 64 bits, and vectors of 2 to 16 bytes, `autoVec`), or in memory
/// (arguments in the outgoing area, in 8-byte aligned slots; results
/// through the pointer in x8).
pub const AutoClass = enum { none, gpr, gpr_pair, fpr, memory };

pub fn autoClass(cg: *CodeGen, ty: Index) AutoClass {
    const ip = cg.ip;
    if (Type.class(ip, ty) == .float) return switch (Type.floatBits(ip, ty)) {
        16, 32, 64 => .fpr,
        else => .memory,
    };
    if (cg.autoVec(ty)) return .fpr;
    const size = Type.abiSize(ip, ty);
    return if (size == 0) .none else if (size <= 8) .gpr else if (size <= 16) .gpr_pair else .memory;
}

/// Whether `.auto` passes `ty` in a vector register as its bytes: a
/// vector of 2 bytes or more that the vector registers hold, or a struct
/// that wraps one, as `crypto.aes` wraps its blocks (`inVec`).
fn autoVec(cg: *CodeGen, ty: Index) bool {
    return Type.abiSize(cg.ip, ty) >= 2 and cg.inVec(ty);
}

const ArgLoc = union(enum) {
    none,
    gpr: u8,
    gpr_pair: u8,
    fpr: u8,
    /// C: a homogeneous float aggregate's members in v`first`... (`Hfa`).
    fpr_run: struct { first: u8, n: u8, size: u8 },
    /// C: a vector's `n` bools (`CClass.bool_split`), in x`gp` to x7, then
    /// in stack slots of `slot` bytes from `stack`.
    bool_split: BoolSplit,
    stack: u32,
    /// C: a copy of the value, passed by its address in a register or on
    /// the stack.
    gpr_indirect: u8,
    stack_indirect: u32,
};

const BoolSplit = struct {
    n: u8,
    gp: u8,
    slot: u8,
    stack: u32,

    fn inRegs(b: BoolSplit) u8 {
        return @min(b.n, 8 - b.gp);
    }
};

/// Where `.auto` passes each argument; returns the stack bytes used.
/// `locs` may be null to only count.
fn autoArgs(cg: *CodeGen, tys: []const Index, locs: ?[]ArgLoc) u32 {
    var gp: u8 = 0;
    var fp: u8 = 0;
    var stack: u32 = 0;
    for (tys, 0..) |ty, i| {
        var l: ArgLoc = switch (cg.autoClass(ty)) {
            .none => .none,
            .gpr => if (gp < 8) blk: {
                gp += 1;
                break :blk .{ .gpr = gp - 1 };
            } else .{ .stack = 0 },
            .gpr_pair => if (gp < 7) blk: {
                gp += 2;
                break :blk .{ .gpr_pair = gp - 2 };
            } else .{ .stack = 0 },
            .fpr => if (fp < 8) blk: {
                fp += 1;
                break :blk .{ .fpr = fp - 1 };
            } else .{ .stack = 0 },
            .memory => .{ .stack = 0 },
        };
        if (l == .stack) {
            l = .{ .stack = stack };
            stack += @intCast(std.mem.alignForward(u64, Type.abiSize(cg.ip, ty), 8));
        }
        if (locs) |ls| ls[i] = l;
    }
    return stack;
}

// ---------------------------------------------------------------- C (AAPCS64: Apple's, and Linux's)

/// How the C convention passes a value: integers, pointers, and
/// aggregates of at most 8 bytes in a general register; of at most 16 in
/// two; f16, f32, and f64 in a vector register; larger aggregates by the
/// address of a copy (and results through x8). f128 is Linux's `long
/// double`, in a q register there; on Apple's, where C does not have it,
/// it goes as 16 bytes in two general registers, and so does f80 on both.
/// A homogeneous floating-point aggregate (`cHfa`) goes in consecutive
/// vector registers, one member each (`fpr_run`). As Clang, not upstream,
/// has it, a vector of at most 4 bytes goes in a general register, one of
/// at most 16 in a vector register, and a larger one by the address of a
/// copy.
/// A vector of 64 or 128 bools is passed as that many bools, each as an
/// argument of its own (`bool_split`), as LLVM lowers `<N x i1>`. Clang
/// makes an integer or a vector of the bits of others.
/// Results only, some small vectors: each element in a lane of v0 that is
/// wider than it (`lanes`), or in a general register of its own (`gpr_run`).
const CClass = enum { none, int, int_pair, fpr, fpr_run, bool_split, lanes, gpr_run, indirect };

fn cClass(cg: *CodeGen, ty: Index) CClass {
    const ip = cg.ip;
    const size = Type.abiSize(ip, ty);
    // `hasRuntimeBits` says yes to a vector of no elements.
    if (!Type.hasRuntimeBits(ip, ty) or size == 0) return .none;
    switch (Type.class(ip, ty)) {
        .float => return switch (Type.floatBits(ip, ty)) {
            16, 32, 64 => .fpr,
            128 => if (ip.target == .aarch64_linux) .fpr else .int_pair,
            // No C type here (`long double` is a double): compiler_rt's
            // soft-float ABI takes these as 16-byte structs
            // (`compilerRtFloatAbi`).
            else => .int_pair,
        },
        .vector => {
            const v = ip.keyPayload(.vector_type, ty);
            if (v.child == .bool_type) {
                if (v.len == 64 or v.len == 128) return .bool_split;
            }
            return if (size > 16) .indirect else if (size > 4) .fpr else .int;
        },
        .@"struct", .@"union" => if (cg.cHfa(ty) != null) return .fpr_run,
        else => {},
    }
    return if (size <= 8) .int else if (size <= 16) .int_pair else .indirect;
}

/// `cClass` for a result. Clang leaves a vector of up to 16 bytes to LLVM,
/// which returns a 128-bit integer as one outside a vector, and widens the
/// elements of a small one to fill v0, or splits it.
fn cRetClass(cg: *CodeGen, ty: Index) CClass {
    const v = cg.ip.keyAs(.vector_type, ty) orelse return cg.cClass(ty);
    if (v.len == 0) return .none;
    if (v.child == .bool_type) return switch (v.len) {
        1 => .int,
        2, 4, 8, 16 => .lanes,
        3, 5, 6, 7 => .gpr_run,
        else => .indirect,
    };
    const elem = Type.abiSize(cg.ip, v.child);
    if (elem * v.len > 16) return .indirect;
    if (Type.isInt(cg.ip, v.child)) {
        if (elem == 16) return .int_pair;
        if (elem * v.len == 3) return .gpr_run;
        if (elem * v.len <= 4 and v.len > 1) return .lanes;
    }
    return .fpr;
}

/// The bytes of each lane of a `.lanes` result: of v0's 16 for 16 elements,
/// of its low 8 for fewer.
fn cLaneBytes(cg: *CodeGen, ty: Index) u8 {
    return @intCast(@max(1, 8 / cg.ip.keyPayload(.vector_type, ty).len));
}

/// Returns the elements of the vector of type `ty` at `m` as `cRetClass`
/// says, `.lanes` or `.gpr_run`.
fn loadElems(cg: *CodeGen, m: Mem, ty: Index) Error!void {
    const v = cg.ip.keyPayload(.vector_type, ty);
    const lanes = cg.cRetClass(ty) == .lanes;
    const temp = if (lanes) try cg.allocSlot(16, 16) else undefined;
    for (0..v.len) |i| {
        const reg: Reg = if (lanes) .x9 else argReg(@intCast(i));
        if (v.child == .bool_type) {
            try cg.extractBool(reg, m, @intCast(i));
        } else {
            const size = Type.abiSize(cg.ip, v.child);
            try cg.loadBytes(reg, m.plus(size * i), size);
        }
        if (lanes) try cg.storeReg(temp.plus(cg.cLaneBytes(ty) * i), .x9, cg.cLaneBytes(ty));
    }
    if (lanes) try cg.e.ldrQ(.v0, try cg.access(temp, 16, .x16));
}

/// Stores the elements of a result that `loadElems` returned to `dst`.
fn storeElems(cg: *CodeGen, dst: Mem, ty: Index) Error!void {
    const v = cg.ip.keyPayload(.vector_type, ty);
    const lanes = cg.cRetClass(ty) == .lanes;
    const temp = if (lanes) try cg.allocSlot(16, 16) else undefined;
    if (lanes) try cg.e.strQ(.v0, try cg.access(temp, 16, .x16));
    const is_bool = v.child == .bool_type;
    if (is_bool) try cg.e.movImm(.x, .x9, 0);
    for (0..v.len) |i| {
        const reg: Reg = if (lanes) .x10 else argReg(@intCast(i));
        const size = if (is_bool) 1 else Type.abiSize(cg.ip, v.child);
        if (lanes) try cg.loadBytes(reg, temp.plus(cg.cLaneBytes(ty) * i), size);
        if (is_bool) {
            try cg.e.logic(.@"and", .w, .x10, reg, .{ .imm = 1 });
            try cg.e.logic(.orr, .w, .x9, .x9, .{ .reg = .{ .reg = .x10, .amount = @intCast(i) } });
        } else try cg.storeReg(dst.plus(size * i), reg, size);
    }
    if (is_bool) try cg.storeReg(dst, .x9, Type.abiSize(cg.ip, ty));
}

/// A homogeneous floating-point aggregate: `n` (1 to 4) floats of `size`
/// bytes each, laid out back to back.
const Hfa = struct { n: u8, size: u8 };

/// `ty` as a homogeneous floating-point aggregate, or null: a non-packed
/// struct or union of floats of one width (f16, f32, f64, f128), nested
/// structs, unions, and arrays of them included, each struct field at the
/// offset the members before it fill, at most 4 members, and no padding.
/// Upstream has no arrays here; Clang and AAPCS64 do. As in Clang, a member
/// that is a struct of nothing does not count, but one that is an array of no
/// elements rules the aggregate out.
fn cHfa(cg: *CodeGen, ty: Index) ?Hfa {
    const ip = cg.ip;
    switch (Type.class(ip, ty)) {
        .float => return switch (Type.floatBits(ip, ty)) {
            16, 32, 64, 128 => |bits| .{ .n = 1, .size = @intCast(bits / 8) },
            else => null,
        },
        .array => {
            const h = cg.cHfa(Type.childType(ip, ty)) orelse return null;
            const n = Type.abiSize(ip, ty) / Type.abiSize(ip, Type.childType(ip, ty)) * h.n;
            return if (n <= 4) .{ .n = @intCast(n), .size = h.size } else null;
        },
        .@"struct", .@"union" => {},
        else => return null,
    }
    if (Type.isPacked(ip, ty)) return null;
    const is_union = Type.class(ip, ty) == .@"union";
    const info = ip.structInfo(ty);
    var r: Hfa = .{ .n = 0, .size = 0 };
    for (info.field_types, 0..) |ft, i| {
        if (!Type.hasRuntimeBits(ip, ft)) {
            var elem = ft;
            while (ip.keyAs(.array_type, elem)) |a| : (elem = a.child) if (a.len == 0) return null;
            continue;
        }
        if (!is_union and Type.fieldOffset(ip, ty, i) != @as(u64, r.size) * r.n) return null;
        const f = cg.cHfa(ft) orelse return null;
        if (r.n == 0) r.size = f.size;
        if (r.size != f.size) return null;
        if (is_union) {
            r.n = @max(r.n, f.n);
        } else {
            if (f.n > 4 - r.n) return null;
            r.n += f.n;
        }
    }
    if (Type.abiSize(ip, ty) != @as(u64, r.size) * r.n) return null;
    return r;
}

/// Where the C convention passes each argument; returns the stack bytes
/// used. Arguments from index `var_from` on are variadic, which Apple
/// passes on the stack in 8-byte slots. Apple packs other stack arguments
/// at their natural alignment (aggregates at 8, but those of floats at one
/// float's), and starts a 16-byte aligned integer at any register. Linux
/// passes variadic arguments as named ones, and each stack argument in its
/// own slot of a multiple of 8 bytes, aligned to 8 or to 16 for 16-byte
/// aligned values.
/// `locs` may be null.
fn cArgs(cg: *CodeGen, cc: InternPool.CallingConvention, tys: []const Index, var_from: ?usize, locs: ?[]ArgLoc) u32 {
    const ip = cg.ip;
    const linux = ip.target == .aarch64_linux;
    const n_gpr = cGprs(cc).len;
    var gp: u8 = 0;
    var fp: u8 = 0;
    var stack: u32 = 0;
    for (tys, 0..) |ty, i| {
        const class = cg.cClass(ty);
        const size: u32 = @intCast(Type.abiSize(ip, ty));
        const alignment: u32 = @intCast(Type.abiAlignment(ip, ty));
        var l: ArgLoc = .none;
        if (linux) {
            // By reference, the slot holds an address, whatever the value's own
            // alignment.
            const slot = std.mem.alignForward(u32, stack, if (class == .indirect) 8 else @max(8, @min(alignment, 16)));
            switch (class) {
                .none => {},
                .lanes, .gpr_run => unreachable, // results only
                .int, .indirect => if (gp < n_gpr) {
                    l = if (class == .int) .{ .gpr = cGprs(cc)[gp] } else .{ .gpr_indirect = cGprs(cc)[gp] };
                    gp += 1;
                } else {
                    l = if (class == .int) .{ .stack = slot } else .{ .stack_indirect = slot };
                    stack = slot + if (class == .int) std.mem.alignForward(u32, size, 8) else 8;
                },
                .int_pair => {
                    if (alignment == 16 and Type.class(ip, ty) != .float) gp = std.mem.alignForward(u8, gp, 2);
                    if (gp + 2 <= 8) {
                        l = .{ .gpr_pair = gp };
                        gp += 2;
                    } else {
                        gp = 8;
                        l = .{ .stack = slot };
                        stack = slot + 16;
                    }
                },
                .fpr => if (fp < 8) {
                    l = .{ .fpr = fp };
                    fp += 1;
                } else {
                    l = .{ .stack = slot };
                    stack = slot + std.mem.alignForward(u32, size, 8);
                },
                .fpr_run => {
                    const h = cg.cHfa(ty).?;
                    if (fp + h.n <= 8) {
                        l = .{ .fpr_run = .{ .first = fp, .n = h.n, .size = h.size } };
                        fp += h.n;
                    } else {
                        fp = 8;
                        l = .{ .stack = slot };
                        stack = slot + std.mem.alignForward(u32, size, 8);
                    }
                },
                .bool_split => {
                    const b: BoolSplit = .{ .n = @intCast(ip.keyPayload(.vector_type, ty).len), .gp = gp, .slot = 8, .stack = std.mem.alignForward(u32, stack, 8) };
                    l = .{ .bool_split = b };
                    gp += b.inRegs();
                    if (b.n > b.inRegs()) stack = b.stack + 8 * @as(u32, b.n - b.inRegs());
                },
            }
        } else if (var_from != null and i >= var_from.?) {
            if (class != .none) {
                const slot_size: u32 = if (class == .indirect) 8 else size;
                stack = std.mem.alignForward(u32, stack, if (class == .indirect) 8 else @max(8, @min(alignment, 16)));
                l = if (class == .indirect) .{ .stack_indirect = stack } else .{ .stack = stack };
                stack += std.mem.alignForward(u32, slot_size, 8);
            }
        } else switch (class) {
            .none => {},
            .lanes, .gpr_run => unreachable, // results only
            .int => if (gp < n_gpr) {
                l = .{ .gpr = cGprs(cc)[gp] };
                gp += 1;
            } else {
                // Clang makes a u32 of a small vector here.
                const a = switch (Type.class(ip, ty)) {
                    .vector => 4,
                    .@"struct", .@"union", .array, .tuple => if (Type.isPacked(ip, ty)) alignment else 8,
                    else => alignment,
                };
                stack = std.mem.alignForward(u32, stack, a);
                l = .{ .stack = stack };
                stack += if (Type.class(ip, ty) == .vector) 4 else if (a == 8) std.mem.alignForward(u32, size, 8) else size;
            },
            .int_pair => {
                // A float's struct (`cClass`) is 8-byte aligned.
                const aligned = alignment == 16 and Type.class(ip, ty) != .float;
                if (gp + 2 <= 8) {
                    l = .{ .gpr_pair = gp };
                    gp += 2;
                } else {
                    gp = 8;
                    stack = std.mem.alignForward(u32, stack, if (aligned) 16 else 8);
                    l = .{ .stack = stack };
                    stack += 16;
                }
            },
            .fpr => if (fp < 8) {
                l = .{ .fpr = fp };
                fp += 1;
            } else {
                stack = std.mem.alignForward(u32, stack, alignment);
                l = .{ .stack = stack };
                stack += size;
            },
            // Darwin's stack bools take 4 bytes each, as Clang passes them.
            .bool_split => {
                const b: BoolSplit = .{ .n = @intCast(ip.keyPayload(.vector_type, ty).len), .gp = gp, .slot = 4, .stack = std.mem.alignForward(u32, stack, 4) };
                l = .{ .bool_split = b };
                gp += b.inRegs();
                stack = b.stack + 4 * @as(u32, b.n - b.inRegs());
            },
            .fpr_run => {
                const h = cg.cHfa(ty).?;
                if (fp + h.n <= 8) {
                    l = .{ .fpr_run = .{ .first = fp, .n = h.n, .size = h.size } };
                    fp += h.n;
                } else {
                    fp = 8;
                    stack = std.mem.alignForward(u32, stack, h.size);
                    l = .{ .stack = stack };
                    stack += size;
                }
            },
            .indirect => if (gp < n_gpr) {
                l = .{ .gpr_indirect = cGprs(cc)[gp] };
                gp += 1;
            } else {
                stack = std.mem.alignForward(u32, stack, 8);
                l = .{ .stack_indirect = stack };
                stack += 8;
            },
        }
        if (locs) |ls| ls[i] = l;
    }
    return std.mem.alignForward(u32, stack, 8);
}

/// The C conventions: the target's, and `aarch64_preserve_none`.
fn isC(cc: InternPool.CallingConvention) bool {
    return cc == .c or cc == .aarch64_preserve_none;
}

/// The general registers convention `cc` passes integer arguments in, in
/// order. LLVM's preserve_none takes x9-x14 after x0-x7 too, which bs's
/// argument moves use as scratch registers, so bs passes at most 17
/// integers in registers with it (`cSupported`).
fn cGprs(cc: InternPool.CallingConvention) []const u8 {
    return if (cc == .aarch64_preserve_none) &.{ 20, 21, 22, 23, 24, 25, 26, 27, 28, 0, 1, 2, 3, 4, 5, 6, 7 } else &.{ 0, 1, 2, 3, 4, 5, 6, 7 };
}

/// Fails for what bs cannot pass or return yet as function type `f` asks:
/// with `aarch64_preserve_none`, values in two general registers or many
/// bools, more than 17 integers, variadic arguments, and results in memory,
/// whose address LLVM passes in x20, before the arguments.
fn cSupported(cg: *CodeGen, f: InternPool.FuncType) Error!void {
    if (f.cc != .aarch64_preserve_none) return;
    if (cg.cRetClass(f.return_type) == .indirect) return cg.fail("returning '{f}' with calling convention 'aarch64_preserve_none'", .{cg.fmtType(f.return_type)});
    if (f.is_var_args) return cg.fail("variadic functions with calling convention 'aarch64_preserve_none'", .{});
    var n: usize = 0;
    for (f.param_types) |ty| switch (cg.cClass(ty)) {
        .int, .indirect => n += 1,
        .int_pair, .bool_split => return cg.fail("passing '{f}' with calling convention 'aarch64_preserve_none'", .{cg.fmtType(ty)}),
        else => {},
    };
    if (n > 17) return cg.fail("more than 17 integer arguments with calling convention 'aarch64_preserve_none'", .{});
}

fn argReg(i: u8) Reg {
    return @fromBackingInt(@intCast(i));
}

fn argVReg(i: u8) VReg {
    return @fromBackingInt(@intCast(i));
}

/// The callee side: gives each `arg` a home, storing register arguments
/// to slots.
fn setupParams(cg: *CodeGen) Error!void {
    const ir = cg.ir;
    const tags = ir.instructions.items(.tag);
    const is_c = isC(cg.fn_ty.cc);
    // The error return trace pointer arrives in x15 and stays there. Only
    // `.auto` functions get one from their caller, as upstream's do; Sema
    // sets up a trace of its own in the others, such as an inline
    // function called through a pointer, which bs calls like `.auto`.
    cg.trace_x15 = cg.fn_ty.cc == .auto and cg.emit.zcu.fe.any_error_tracing;
    const ret_ty = cg.fn_ty.return_type;
    if (if (is_c) cg.cRetClass(ret_ty) == .indirect else cg.autoClass(ret_ty) == .memory) {
        cg.ret_ptr_slot = try cg.allocSlot(8, 8);
        try cg.storeReg(cg.ret_ptr_slot.?, .x8, 8);
    }
    // `arg` instructions are at the start of the main body.
    var n: usize = 0;
    for (ir.mainBody()) |inst| {
        if (tags[@backingInt(inst)] != .arg) break;
        n += 1;
    }
    const args = ir.mainBody()[0..n];
    const tys = try cg.gpa.alloc(Index, n);
    defer cg.gpa.free(tys);
    const locs = try cg.gpa.alloc(ArgLoc, n);
    defer cg.gpa.free(locs);
    for (args, tys) |inst, *ty| ty.* = ir.instructions.items(.data)[@backingInt(inst)].arg.ty;
    if (is_c) {
        try cg.cSupported(cg.fn_ty);
        cg.va_stack = cg.cArgs(cg.fn_ty.cc, tys, null, locs);
    } else _ = cg.autoArgs(tys, locs);
    for (args, tys, locs) |inst, ty, l| {
        cg.e.written = 0;
        try cg.setupParam(inst, ty, l);
        if (cg.live and !cg.ssa.no_regs) try cg.checkWrites(inst, if (cg.fate(inst) == .dead) 0 else cg.scratchUse(inst), false, cg.ownRegs(inst));
    }
}

/// Moves argument `inst`, of type `ty`, from where it arrives (`l`) to its
/// home.
fn setupParam(cg: *CodeGen, inst: Inst.Index, ty: Index, l: ArgLoc) Error!void {
    const size = Type.abiSize(cg.ip, ty);
    // Only scalars of 1, 2, 4, or 8 bytes have registers.
    if (cg.homes[@backingInt(inst)] == .reg) switch (l) {
        .gpr => |r| return cg.setResult(inst, ty, argReg(r)),
        .stack => |off| return cg.loadKnown(cg.homes[@backingInt(inst)].reg, .at(.fp, @intCast(16 + off)), ty),
        else => unreachable,
    };
    if (cg.homes[@backingInt(inst)] == .regs) {
        const d = cg.homes[@backingInt(inst)].regs;
        switch (l) {
            .gpr_pair => |r| {
                try cg.e.mov(.x, d.lo, argReg(r));
                try cg.e.mov(.x, d.hi, argReg(r + 1));
            },
            .stack => |off| try cg.loadRegsMem(d, .at(.fp, @intCast(16 + off))),
            else => unreachable,
        }
        return;
    }
    if (cg.homes[@backingInt(inst)] == .vreg and cg.inVec(ty)) {
        const v = cg.homes[@backingInt(inst)].vreg;
        switch (l) {
            .fpr => |a| {
                try vector.move(cg, v, argVReg(a));
                return;
            },
            .stack => |off| {
                try vector.loadMem(cg, v, .at(.fp, @intCast(16 + off)), @intCast(size));
                return;
            },
            // A 1-byte vector, in a general register.
            else => {},
        }
    } else if (cg.homes[@backingInt(inst)] == .vreg) {
        const v = cg.homes[@backingInt(inst)].vreg;
        switch (l) {
            .fpr => |a| try cg.loadFp(v, .{ .ty = ty, .loc = .{ .vreg = argVReg(a) } }),
            .gpr => |r| try cg.setResult(inst, ty, argReg(r)),
            .stack => |off| try cg.loadFp(v, memVal(ty, .at(.fp, @intCast(16 + off)))),
            else => unreachable,
        }
        return;
    }
    switch (l) {
        .none => {},
        .gpr => |r| try cg.storeBytes((try cg.resultMem(inst, ty)).?, argReg(r), size),
        .gpr_pair => |r| {
            const m = (try cg.resultMem(inst, ty)).?;
            try cg.storeReg(m, argReg(r), 8);
            try cg.storeBytes(m.plus(8), argReg(r + 1), size - 8);
        },
        .fpr => |v| try cg.storeFp((try cg.resultMem(inst, ty)).?, argVReg(v), size),
        .fpr_run => |run| try cg.storeFpRun((try cg.resultMem(inst, ty)).?, run.first, run.n, run.size),
        .bool_split => |b| try cg.gatherBools((try cg.resultMem(inst, ty)).?, b, size),
        .stack => |off| cg.homes[@backingInt(inst)] = .{ .slot = .at(.fp, @intCast(16 + off)) },
        .gpr_indirect => |r| {
            // The callee owns the caller's copy, but a slot keeps every
            // home sp- or fp-based.
            try cg.e.mov(.x, .x12, argReg(r));
            try cg.copyMem((try cg.resultMem(inst, ty)).?, .at(.x12, 0), size);
        },
        .stack_indirect => |off| {
            try cg.loadMem(.x12, .at(.fp, @intCast(16 + off)), .usize_type);
            try cg.copyMem((try cg.resultMem(inst, ty)).?, .at(.x12, 0), size);
        },
    }
}

// ---------------------------------------------------------------------------
// Operands

pub fn typeOf(cg: *CodeGen, ref: Ref) Index {
    return cg.ir.typeOf(ref, cg.ip);
}

pub fn locOf(cg: *CodeGen, ref: Ref) Error!Loc {
    if (ref.toIndex()) |inst| return switch (cg.homes[@backingInt(inst)]) {
        .none => .none,
        .slot => |m| .{ .mem = m },
        .frame_addr => |m| .{ .addr = m },
        .reg => |r| .{ .reg = r },
        .vreg => |v| .{ .vreg = v },
        .result => |off| blk: {
            try cg.loadMem(.x8, cg.ret_ptr_slot.?, .usize_type);
            break :blk .{ .mem = .at(.x8, @intCast(off)) };
        },
        .regs => |p| .{ .regs = p },
    };
    return cg.constLoc(ref.toInterned().?);
}

fn valOf(cg: *CodeGen, ref: Ref) Error!Val {
    return .{ .ty = cg.typeOf(ref), .loc = try cg.locOf(ref) };
}

fn memVal(ty: Index, m: Mem) Val {
    return .{ .ty = ty, .loc = .{ .mem = m } };
}

fn constLoc(cg: *CodeGen, val: Index) Error!Loc {
    const ip = cg.ip;
    const ty = ip.typeOf(val);
    if (!Type.hasRuntimeBits(ip, ty)) return .none;
    switch (ip.indexToKey(val)) {
        .undef => if (cg.passInRegs(ty)) {
            // The 0xaa bytes of its size, extended as a load extends them:
            // an integer or enum from its width (`loadMem`), so a register
            // holds no bits a switch's bounds exclude (`switch_br.bounds`).
            const bits: u6 = @intCast(switch (Type.class(ip, ty)) {
                .int, .@"enum" => Type.intInfo(ip, ty).bits,
                else => Type.abiSize(ip, ty) * 8,
            } % 64);
            const v: u64 = 0xaaaa_aaaa_aaaa_aaaa;
            if (bits == 0) return .{ .imm = v };
            if (cg.signed(ty)) return .{ .imm = @bitCast(@as(i64, @bitCast(v << @intCast(64 - @as(u7, bits)))) >> @intCast(64 - @as(u7, bits))) };
            return .{ .imm = v << @intCast(64 - @as(u7, bits)) >> @intCast(64 - @as(u7, bits)) };
        },
        .int => if (cg.passInRegs(ty)) return .{ .imm = intBits(ip, val) },
        .float => |f| if (cg.passInRegs(ty)) return .{ .imm = @truncate(f.bits()) },
        .simple_value => |s| switch (s) {
            .true => return .{ .imm = 1 },
            .false => return .{ .imm = 0 },
            else => {},
        },
        .err => |e| return .{ .err = e.name },
        .enum_tag => |e| if (cg.passInRegs(ty)) return .{ .imm = intBits(ip, e.int) },
        .ptr => |p| if (!Type.isSlice(ip, ty)) {
            if (p.base == .int) return .{ .imm = p.byte_offset };
            // The address of an extern function is in its link slot.
            if (p.base == .uav and ip.keyTag(p.base.uav.val) == .extern_func and p.byte_offset == 0) {
                const f = ip.keyPayload(.extern_func, p.base.uav.val);
                const name = ip.stringSlice(f.name);
                _ = try cg.emit.requestCompilerRtExport(name);
                return .{ .mem = .sym(try cg.emit.useExtern(name, f.is_weak), 0) };
            }
            if (ptrToZeroBit(ip, val)) return .{ .imm = 0xaaaaaaaaaaaaaaaa };
            const t = try Emit.ptrTarget(cg.emit, val);
            // The address of extern data, or into it, is in its link slot.
            if (t.ext) |n| {
                const name = ip.stringSlice(n);
                _ = try cg.emit.requestCompilerRtExport(name);
                return .{ .mem = .sym(try cg.emit.useExtern(try cg.emit.externSlotName(name, t.off), false), 0) };
            }
            return .{ .addr = .sym(t.key, @intCast(t.off)) };
        },
        .opt => |o| if (Type.optionalReprIsPtr(ip, Type.childType(ip, ty))) {
            if (o.val == .none) return .{ .imm = 0 };
            return cg.constLoc(o.val);
        },
        else => {},
    }
    return .{ .mem = .sym(try cg.emit.uavKey(val, 0), 0) };
}

pub fn signed(cg: *CodeGen, ty: Index) bool {
    return switch (Type.class(cg.ip, ty)) {
        .int, .@"enum" => Type.intInfo(cg.ip, ty).signedness == .signed,
        else => false,
    };
}

fn sizeOf(bytes: u64) Size {
    return switch (bytes) {
        1 => .byte,
        2 => .half,
        4 => .word,
        8 => .dword,
        else => unreachable,
    };
}

/// Whether `[base, #off]` encodes for an access of `bytes` bytes: the
/// unscaled signed 9-bit form or the scaled unsigned 12-bit one.
fn fitsOffset(off: i64, bytes: u32) bool {
    if (off >= -256 and off < 256) return true;
    return off >= 0 and @rem(off, bytes) == 0 and @divExact(off, bytes) < 4096;
}

/// `m` as the operand of an access of `bytes` bytes, computing its address
/// into `scratch` if no addressing form reaches it.
pub fn access(cg: *CodeGen, m: Mem, bytes: u32, scratch: Reg) Error!Encoder.Mem {
    switch (m.base) {
        .sym => |k| {
            try cg.e.loadAddr(scratch, k, m.off);
            return .at(scratch, 0);
        },
        .reg => |r| {
            if (fitsOffset(m.off, bytes)) return .at(r, m.off);
            try cg.addImm(scratch, r, m.off);
            return .at(scratch, 0);
        },
    }
}

/// `d = base + off`. Uses only `d`, and x17 for an offset of 2^24 or more
/// when `d` is `base`.
fn addImm(cg: *CodeGen, d: Reg, base: Reg, off: i64) Error!void {
    const op: Encoder.AddOp = if (off < 0) .sub else .add;
    const mag: u64 = @abs(off);
    if (mag >= 1 << 24) {
        const size: Reg = if (d == base) .x17 else d;
        assert(base != size);
        try cg.e.movImm(.x, size, mag);
        return cg.e.addSub(op, .x, d, base, .r(size));
    }
    if (mag == 0) {
        if (d != base) try cg.e.mov(.x, d, base);
        return;
    }
    var src = base;
    if (mag >> 12 != 0) {
        try cg.e.addSub(op, .x, d, src, .{ .imm = @intCast(mag & 0xfff000) });
        src = d;
    }
    if (mag & 0xfff != 0) try cg.e.addSub(op, .x, d, src, .{ .imm = @intCast(mag & 0xfff) });
}

/// `reg = &m`.
fn addrTo(cg: *CodeGen, reg: Reg, m: Mem) Error!void {
    switch (m.base) {
        .sym => |k| try cg.e.loadAddr(reg, k, m.off),
        .reg => |r| try cg.addImm(reg, r, m.off),
    }
}

pub fn load(cg: *CodeGen, reg: Reg, ref: Ref) Error!void {
    try cg.loadVal(reg, try cg.valOf(ref));
}

/// The register holding scalar `ref`: its own, or `scratch` loaded with it.
pub fn use(cg: *CodeGen, ref: Ref, scratch: Reg) Error!Reg {
    const v = try cg.valOf(ref);
    if (v.loc == .reg) return v.loc.reg;
    try cg.loadVal(scratch, v);
    return scratch;
}

/// The register value `inst` is computed in: its own, or `scratch` for
/// `setResult` to store.
pub fn resultReg(cg: *CodeGen, inst: Inst.Index, scratch: Reg) Reg {
    return switch (cg.homes[@backingInt(inst)]) {
        .reg => |r| r,
        else => scratch,
    };
}

/// Loads a value of at most 8 bytes into `reg`, extended to 64 bits by its
/// type. Uses only `reg`.
fn loadVal(cg: *CodeGen, reg: Reg, v: Val) Error!void {
    switch (v.loc) {
        .none => try cg.e.movImm(.x, reg, 0),
        .imm => |x| try cg.e.movImm(.x, reg, x),
        .addr => |m| try cg.addrTo(reg, m),
        .err => |name| try cg.e.movWideValue(.movz, .x, reg, try cg.emit.useError(name), 0),
        .mem => |m| try cg.loadKnown(reg, m, v.ty),
        .reg => |r| if (r != reg) try cg.e.mov(.x, reg, r),
        .vreg => |r| if (cg.inVec(v.ty))
            try cg.loadMem(reg, try cg.valMem(v), v.ty)
        else if (Type.abiSize(cg.ip, v.ty) == 8)
            try cg.e.fmovToGpr(.x, reg, .f64, r)
        else
            try cg.e.fmovToGpr(.w, reg, .f32, r),
        .regs => return cg.fail("loading a 16-byte value into a register", .{}),
    }
}

/// Loads a value of type `ty` from memory that may have been written as
/// another type. An integer whose width is not a whole number of bytes is
/// extended from its width: memory written as another type of its size (an
/// unsigned twin through a pointer cast, a packed union's other field, raw
/// bytes) may hold other bits above it, which the value does not include,
/// as upstream's LLVM loads.
fn loadMem(cg: *CodeGen, reg: Reg, m: Mem, ty: Index) Error!void {
    const size = Type.abiSize(cg.ip, ty);
    const c = Type.class(cg.ip, ty);
    const bits = if (c == .int or c == .@"enum") Type.intInfo(cg.ip, ty).bits else 0;
    if (bits == 0 or bits >= 64 or bits == size * 8) return cg.loadKnown(reg, m, ty);
    try cg.e.ldr(sizeOf(size), reg, try cg.access(m, @intCast(size), reg));
    try cg.e.bitfield(if (cg.signed(ty)) .sbfm else .ubfm, .x, reg, reg, 0, @intCast(bits - 1));
}

/// Loads a value of type `ty` from memory that a register of that type
/// wrote, extended (a value's slot or an argument slot), so a narrow
/// integer needs no extending from its width.
fn loadKnown(cg: *CodeGen, reg: Reg, m: Mem, ty: Index) Error!void {
    const size = Type.abiSize(cg.ip, ty);
    switch (size) {
        1, 2, 4, 8 => {
            const a = try cg.access(m, @intCast(size), reg);
            if (size < 8 and cg.signed(ty)) {
                try cg.e.ldrs(sizeOf(size), .x, reg, a);
            } else {
                try cg.e.ldr(sizeOf(size), reg, a);
            }
        },
        else => return cg.fail("loading a {d}-byte value into a register", .{size}),
    }
}

/// Stores the low `size` (1, 2, 4, or 8) bytes of `reg` to `m`. Uses x16.
pub fn storeReg(cg: *CodeGen, m: Mem, reg: Reg, size: u64) Error!void {
    if (size == 0) return;
    assert(reg != .x16);
    try cg.e.str(sizeOf(size), reg, try cg.access(m, @intCast(size), .x16));
}

/// Loads the `n` bytes (1 to 8) at `m` into `reg`, zero-extended. Uses x13
/// for sizes that take more than one load.
fn loadBytes(cg: *CodeGen, reg: Reg, m: Mem, n: u64) Error!void {
    switch (n) {
        1, 2, 4, 8 => return cg.e.ldr(sizeOf(n), reg, try cg.access(m, @intCast(n), reg)),
        else => {},
    }
    var off: u64 = 0;
    while (off < n) {
        const chunk: u64 = if (n - off >= 4) 4 else if (n - off >= 2) 2 else 1;
        const dst: Reg = if (off == 0) reg else .x13;
        try cg.e.ldr(sizeOf(chunk), dst, try cg.access(m.plus(off), @intCast(chunk), .x16));
        if (off != 0) try cg.e.logic(.orr, .x, reg, reg, .{ .reg = .{ .reg = .x13, .amount = @intCast(off * 8) } });
        off += chunk;
    }
}

/// Stores the low `n` bytes (1 to 8) of `reg` to `m`. Uses x13 and x16.
fn storeBytes(cg: *CodeGen, m: Mem, reg: Reg, n: u64) Error!void {
    switch (n) {
        0 => return,
        1, 2, 4, 8 => return cg.storeReg(m, reg, n),
        else => {},
    }
    try cg.e.mov(.x, .x13, reg);
    var off: u64 = 0;
    while (off < n) {
        const chunk: u64 = if (n - off >= 4) 4 else if (n - off >= 2) 2 else 1;
        try cg.storeReg(m.plus(off), .x13, chunk);
        off += chunk;
        if (off < n) try cg.e.shiftImm(.lsr, .x, .x13, .x13, @intCast(chunk * 8));
    }
}

/// `m` as the operand of a pair access of two 8-byte slots (ldp, stp),
/// computing its address into `scratch` if the pair form's offset does not
/// reach it.
fn pairAccess(cg: *CodeGen, m: Mem, scratch: Reg) Error!Encoder.Mem {
    switch (m.base) {
        .sym => |k| {
            try cg.e.loadAddr(scratch, k, m.off);
            return .at(scratch, 0);
        },
        .reg => |r| {
            if (m.off >= -512 and m.off < 512 and @rem(m.off, 8) == 0) return .at(r, m.off);
            try cg.addImm(scratch, r, m.off);
            return .at(scratch, 0);
        },
    }
}

/// Loads the 16 bytes at `m` into `d` (`Home.regs`). Uses only `d`.
fn loadRegsMem(cg: *CodeGen, d: Regs, m: Mem) Error!void {
    try cg.e.ldp(.dword, d.lo, d.hi, try cg.pairAccess(m, d.lo));
}

/// Stores the 16 bytes in `p` to `m`. Uses x16.
pub fn storeRegsMem(cg: *CodeGen, m: Mem, p: Regs) Error!void {
    try cg.e.stp(.dword, p.lo, p.hi, try cg.pairAccess(m, .x16));
}

/// The registers holding `ref` if it is a value in two (`Home.regs`).
pub fn pairOf(cg: *CodeGen, ref: Ref) ?Regs {
    const inst = ref.toIndex() orelse return null;
    return switch (cg.homes[@backingInt(inst)]) {
        .regs => |p| p,
        else => null,
    };
}

/// Loads 16-byte value `ref` (`inPair`) into `d`: a parallel move from
/// the registers holding it, or a pair load. Uses x9 for a swap.
fn loadRegs(cg: *CodeGen, d: Regs, ref: Ref) Error!void {
    if (ref.toInterned()) |c| if (int128.is128(cg.ip, cg.ip.typeOf(c))) return int128.loadConst(cg, d, c);
    const v = try cg.valOf(ref);
    // A 16-byte vector, bitcast.
    if (v.loc == .vreg) return vector.toPair(cg, d, v.loc.vreg);
    if (v.loc != .regs) return cg.loadRegsMem(d, try cg.valMem(v));
    const p = v.loc.regs;
    if (p.hi == d.lo) {
        if (p.lo == d.hi) {
            try cg.e.mov(.x, .x9, p.lo);
            try cg.e.mov(.x, d.lo, p.hi);
            return cg.e.mov(.x, d.hi, .x9);
        }
        try cg.e.mov(.x, d.hi, p.hi);
        if (p.lo != d.lo) try cg.e.mov(.x, d.lo, p.lo);
        return;
    }
    if (p.lo != d.lo) try cg.e.mov(.x, d.lo, p.lo);
    if (p.hi != d.hi) try cg.e.mov(.x, d.hi, p.hi);
}

/// Copies the value `ref` to `dst`. Uses x9, x10, x16, x17, v30, and v31;
/// `dst` must not be based on those.
pub fn copyTo(cg: *CodeGen, dst: Mem, ref: Ref) Error!void {
    try cg.copyVal(dst, try cg.valOf(ref));
}

fn copyVal(cg: *CodeGen, dst: Mem, v: Val) Error!void {
    const size = Type.abiSize(cg.ip, v.ty);
    if (size == 0) return;
    switch (v.loc) {
        .none => {},
        .mem => |src| try cg.copyMem(dst, src, size),
        .reg => |r| try cg.storeReg(dst, r, size),
        .vreg => |r| try vector.storeMem(cg, dst, r, @intCast(size)),
        .regs => |p| try cg.storeRegsMem(dst, p),
        .imm => |x| if (cg.passInRegs(v.ty)) {
            if (x == 0) return cg.storeReg(dst, .zr, size);
            try cg.e.movImm(.x, .x9, x);
            try cg.storeReg(dst, .x9, size);
        } else {
            // An undefined aggregate.
            try cg.fillMem(dst, size, 0xaa);
        },
        .addr, .err => {
            try cg.loadVal(.x9, v);
            try cg.storeReg(dst, .x9, size);
        },
    }
}

/// Copies `size` bytes. Uses x9, x10, x16, x17, v30, and v31: 16 bytes
/// at a time through q registers, the rest through x10.
fn copyMem(cg: *CodeGen, dst: Mem, src: Mem, size: u64) Error!void {
    if (size == 0) return;
    var s = src;
    var d = dst;
    if (s.base == .sym) {
        try cg.e.loadAddr(.x16, s.base.sym, s.off);
        s = .at(.x16, 0);
    }
    if (d.base == .sym) {
        try cg.e.loadAddr(.x17, d.base.sym, d.off);
        d = .at(.x17, 0);
    }
    var left = size;
    if (size > 128) {
        try cg.addrTo(.x16, s);
        try cg.addrTo(.x17, d);
        try cg.e.movImm(.x, .x9, size / 32);
        const top = try cg.e.newLabel();
        cg.e.bind(top);
        try cg.e.ldpQ(.v30, .v31, .{ .base = .x16, .offset = .{ .post = 32 } });
        try cg.e.stpQ(.v30, .v31, .{ .base = .x17, .offset = .{ .post = 32 } });
        try cg.e.addSub(.subs, .x, .x9, .x9, .{ .imm = 1 });
        try cg.e.bcond(.ne, top);
        s = .at(.x16, 0);
        d = .at(.x17, 0);
        left = size % 32;
    }
    var off: u64 = 0;
    while (left - off >= 16) : (off += 16) {
        try cg.e.ldrQ(.v31, try cg.access(s.plus(off), 16, .x16));
        try cg.e.strQ(.v31, try cg.access(d.plus(off), 16, .x17));
    }
    while (off < left) {
        const chunk: u64 = if (left - off >= 8) 8 else if (left - off >= 4) 4 else if (left - off >= 2) 2 else 1;
        try cg.e.ldr(sizeOf(chunk), .x10, try cg.access(s.plus(off), @intCast(chunk), .x16));
        try cg.e.str(sizeOf(chunk), .x10, try cg.access(d.plus(off), @intCast(chunk), .x17));
        off += chunk;
    }
}

/// Fills `size` bytes with `byte`. Uses x9, x10, x16, x17, and v31: 16
/// bytes at a time from a q register, the rest from x10.
fn fillMem(cg: *CodeGen, dst: Mem, size: u64, byte: u8) Error!void {
    if (size == 0) return;
    var d = dst;
    if (d.base == .sym) {
        try cg.e.loadAddr(.x17, d.base.sym, d.off);
        d = .at(.x17, 0);
    }
    var pattern: u64 = byte;
    pattern *%= 0x0101_0101_0101_0101;
    const r: Reg = if (pattern == 0) .zr else .x10;
    if (pattern != 0) try cg.e.movImm(.x, .x10, pattern);
    if (size >= 16) {
        if (pattern == 0) {
            try cg.e.raw(0x6f00e400 | 31); // movi v31.2d, #0
        } else {
            try cg.e.raw(0x4e010c00 | 10 << 5 | 31); // dup v31.16b, w10
        }
    }
    var left = size;
    if (size > 128) {
        try cg.addrTo(.x17, d);
        try cg.e.movImm(.x, .x9, size / 32);
        const top = try cg.e.newLabel();
        cg.e.bind(top);
        try cg.e.stpQ(.v31, .v31, .{ .base = .x17, .offset = .{ .post = 32 } });
        try cg.e.addSub(.subs, .x, .x9, .x9, .{ .imm = 1 });
        try cg.e.bcond(.ne, top);
        d = .at(.x17, 0);
        left = size % 32;
    }
    var off: u64 = 0;
    while (left - off >= 16) : (off += 16) {
        try cg.e.strQ(.v31, try cg.access(d.plus(off), 16, .x16));
    }
    while (off < left) {
        const chunk: u64 = if (left - off >= 8) 8 else if (left - off >= 4) 4 else if (left - off >= 2) 2 else 1;
        try cg.e.str(sizeOf(chunk), r, try cg.access(d.plus(off), @intCast(chunk), .x16));
        off += chunk;
    }
}

/// The memory holding value `ref`, materializing a constant into a
/// scratch slot if needed.
pub fn memOf(cg: *CodeGen, ref: Ref) Error!Mem {
    return cg.valMem(try cg.valOf(ref));
}

fn valMem(cg: *CodeGen, v: Val) Error!Mem {
    if (v.loc == .mem) return v.loc.mem;
    if (v.loc == .reg) {
        const m = try cg.tempSlot();
        try cg.copyVal(m, v);
        return m;
    }
    if (v.loc == .vreg) {
        const m = try cg.tempSlot16();
        try vector.storeMem(cg, m, v.loc.vreg, @intCast(Type.abiSize(cg.ip, v.ty)));
        return m;
    }
    if (v.loc == .regs) {
        const m = try cg.tempSlot16();
        try cg.storeRegsMem(m, v.loc.regs);
        return m;
    }
    const m = try cg.allocSlot(Type.abiSize(cg.ip, v.ty), Type.abiAlignment(cg.ip, v.ty));
    try cg.copyVal(m, v);
    return m;
}

/// Truncates the 64-bit value in `reg` to integer type `ty` and extends it
/// back, so it is normalized.
pub fn normalize(cg: *CodeGen, reg: Reg, ty: Index) Error!void {
    if (!Type.isInt(cg.ip, ty)) return; // bools stay 0 or 1
    const info = Type.intInfo(cg.ip, ty);
    if (info.bits >= 64) return;
    // A zero-bit integer's only value.
    if (info.bits == 0) return cg.e.movImm(.x, reg, 0);
    try cg.e.bitfield(if (info.signedness == .signed) .sbfm else .ubfm, .x, reg, reg, 0, @intCast(info.bits - 1));
}

/// Stores value `inst` of type `ty`, computed in `reg`, to its slot, or
/// moves it to its register, extended as a load of its type extends it.
pub fn setResult(cg: *CodeGen, inst: Inst.Index, ty: Index, reg: Reg) Error!void {
    if (cg.homes[@backingInt(inst)] == .vreg) {
        const v = cg.homes[@backingInt(inst)].vreg;
        if (Type.abiSize(cg.ip, ty) == 8) return cg.e.fmovFromGpr(.f64, v, .x, reg);
        return cg.e.fmovFromGpr(.f32, v, .w, reg);
    }
    if (cg.homes[@backingInt(inst)] == .reg) {
        const home = cg.homes[@backingInt(inst)].reg;
        // Computed in its register (`resultReg`), already extended.
        if (home == reg) return;
        const vty = cg.ir.typeOfIndex(inst, cg.ip);
        const size = Type.abiSize(cg.ip, vty);
        if (size == 8) {
            if (home != reg) try cg.e.mov(.x, home, reg);
        } else {
            try cg.e.bitfield(if (cg.signed(vty)) .sbfm else .ubfm, .x, home, reg, 0, @intCast(size * 8 - 1));
        }
        return;
    }
    const m = try cg.resultMem(inst, ty) orelse return;
    try cg.storeReg(m, reg, Type.abiSize(cg.ip, ty));
}

/// The memory pointer `ptr` points to. May use x11.
fn ptrMem(cg: *CodeGen, ptr: Ref) Error!Mem {
    switch (try cg.locOf(ptr)) {
        .addr => |m| return m,
        .reg => |r| return .at(r, 0),
        else => {
            try cg.load(.x11, ptr);
            return .at(.x11, 0);
        },
    }
}

/// The register of promoted variable `ptr` (`Ssa.plan`), if it is one
/// that has a register.
fn promoted(cg: *CodeGen, ptr: Ref) ?Reg {
    const p = ptr.toIndex() orelse return null;
    if (cg.ir.instructions.items(.tag)[@backingInt(p)] != .alloc) return null;
    return switch (cg.homes[@backingInt(p)]) {
        .reg => |r| r,
        else => null,
    };
}

/// As `promoted`, for a variable in a floating-point or vector register.
fn promotedV(cg: *CodeGen, ptr: Ref) ?VReg {
    const p = ptr.toIndex() orelse return null;
    if (cg.ir.instructions.items(.tag)[@backingInt(p)] != .alloc) return null;
    return switch (cg.homes[@backingInt(p)]) {
        .vreg => |v| v,
        else => null,
    };
}

/// As `promoted`, for a variable in two registers (`inPair`).
fn promotedPair(cg: *CodeGen, ptr: Ref) ?Regs {
    const p = ptr.toIndex() orelse return null;
    if (cg.ir.instructions.items(.tag)[@backingInt(p)] != .alloc) return null;
    return cg.pairOf(ptr);
}

/// `d = ptr + off`.
fn addrPlus(cg: *CodeGen, d: Reg, ptr: Ref, off: u64) Error!void {
    switch (try cg.locOf(ptr)) {
        .addr => |m| try cg.addrTo(d, m.plus(off)),
        else => {
            try cg.load(d, ptr);
            try cg.addImm(d, d, @intCast(off));
        },
    }
}

/// `d = base + index * size`, where `base` is a pointer or, if `is_slice`,
/// a slice. Uses x10 and x11; `d` is not one of them.
fn elemAddrTo(cg: *CodeGen, d: Reg, is_slice: bool, base: Ref, index: Ref, size: u64) Error!void {
    const b = if (is_slice) b: {
        if (cg.pairOf(base)) |p| break :b p.lo;
        try cg.loadMem(d, try cg.memOf(base), .usize_type);
        break :b d;
    } else try cg.use(base, d);
    if (size == 0) {
        if (b != d) try cg.e.mov(.x, d, b);
        return;
    }
    switch (try cg.locOf(index)) {
        .imm => |v| if (std.math.cast(i32, @as(i64, @bitCast(v *% size)))) |off| return cg.addImm(d, b, off),
        else => {},
    }
    const i = try cg.use(index, .x10);
    if (std.math.isPowerOfTwo(size) and size <= 1 << 32) {
        return cg.e.addSub(.add, .x, d, b, .{ .reg = .{ .reg = i, .amount = @intCast(std.math.log2_int(u64, size)) } });
    }
    try cg.e.movImm(.x, .x11, size);
    try cg.e.mulAdd(.madd, .x, d, i, .x11, b);
}

/// `reg += index * size`. Uses x11.
fn scaleAdd(cg: *CodeGen, reg: Reg, index: Reg, size: u64) Error!void {
    if (size == 0) return;
    if (std.math.isPowerOfTwo(size) and size <= 1 << 32) {
        return cg.e.addSub(.add, .x, reg, reg, .{ .reg = .{ .reg = index, .amount = @intCast(std.math.log2_int(u64, size)) } });
    }
    try cg.e.movImm(.x, .x11, size);
    try cg.e.mulAdd(.madd, .x, reg, index, .x11, reg);
}

// ---------------------------------------------------------------------------
// Instructions

pub fn genBlock(cg: *CodeGen, block: Ssa.Block.Index, next: Ssa.Block.Index) Error!void {
    cg.e.bind(cg.labels[@backingInt(block)]);
    cg.block = block;
    cg.tmp_next = 0;
    cg.tmp16_next = 0;
    // `returnError` has no registers, but its writes are checked too.
    const ret_err = cg.ir.func == cg.emit.zcu.returnError();
    const checked = cg.live and (!cg.ssa.no_regs or ret_err);
    const b = cg.ssa.blocks.items[@backingInt(block)];
    const cl = cg.ssa.clobbers.items;
    for (cg.ssa.blockInsts(block), b.start..) |inst, idx| {
        if (cg.fate(inst) != .dead) {
            const calls = cg.e.calls;
            cg.e.written = 0;
            try cg.genInst(inst);
            // A call clobbers v20-v29: only clobber points may make one,
            // and calls of `returnError`, which writes no vector register.
            assert(!cg.vregs or cg.e.calls == calls or !cg.callFree(inst) or cg.ir.instructions.items(.tag)[@backingInt(inst)] == .call);
            try cg.flushResults();
            if (checked) {
                const q = Ssa.valuePos(idx);
                const planned = if (ret_err) 0 else cg.scratch_values.items[idx];
                try cg.checkWrites(inst, planned, !std.meta.eql(cl[q], cl[q - 1]), cg.ownRegs(inst));
            }
        } else try cg.keepSymbols(inst);
    }
    cg.e.written = 0;
    try cg.genTerm(b.term, next);
    if (checked) {
        // A `ret` ends with the epilogue, which restores x19-x28.
        const own: u32 = if (b.term.tag == .ret) callee_saved_mask else 0;
        try cg.checkWrites(null, if (ret_err) 0 else cg.scratch_terms.items[@backingInt(block)], false, own);
    }
}

fn checkNaked(cg: *CodeGen, tag: Inst.Tag) Error!void {
    if (cg.fn_ty.cc == .naked) switch (tag) {
        .assembly, .trap, .unreach, .dbg_stmt, .dbg_inline_begin, .dbg_inline_end => {},
        else => return cg.fail("'{t}' in a naked function", .{tag}),
    };
}

/// Emits a block's terminator; `next` is the block after it in the layout.
fn genTerm(cg: *CodeGen, term: Ssa.Term, next: Ssa.Block.Index) Error!void {
    const ir = cg.ir;
    const tag = ir.instructions.items(.tag)[@backingInt(term.inst)];
    const data = ir.instructions.items(.data)[@backingInt(term.inst)];
    switch (term.tag) {
        .noreturn => {},
        .fallthrough => try cg.jumpTo(term.succ[0], next),
        .jump => {
            try cg.checkNaked(tag);
            if (tag == .br) try cg.brResult(data.br);
            try cg.jumpTo(term.succ[0], next);
        },
        .branch => {
            try cg.checkNaked(tag);
            // A threaded `br` writes its block's result first.
            if (tag == .br) try cg.brResult(data.br);
            const cond = Ssa.branchCond(ir, term);
            const fused = if (cond.toIndex()) |c| cg.fate(c) == .fused else false;
            const fall = cg.ssa.fwd.items[term.succ[1]] == next;
            if (fused) {
                const cc = try cg.condFlags(cond.toIndex().?);
                if (fall) return cg.e.bcond(cc, cg.blockLabel(term.succ[0]));
                try cg.e.bcond(cc.negate(), cg.blockLabel(term.succ[1]));
            } else {
                // Its low bit, as the x86_64 backend.
                const c = try cg.use(cond, .x9);
                if (fall) return cg.e.tbz(true, c, 0, cg.blockLabel(term.succ[0]));
                try cg.e.tbz(false, c, 0, cg.blockLabel(term.succ[1]));
            }
            try cg.jumpTo(term.succ[0], next);
        },
        .switch_br => {
            try cg.checkNaked(tag);
            if (try cg.switchBr(data, term)) try cg.jumpTo(term.succ[1], next);
        },
        .ret => {
            try cg.checkNaked(tag);
            try cg.ret(data.un_op);
        },
        // As LLVM lowers `@trap` and `unreachable` on arm64. A naked
        // function's `unreachable` without safety (its end in ReleaseFast,
        // or under `@setRuntimeSafety(false)`) is no instruction, as
        // upstream's: the function is its assembly and nothing after it.
        .unreach => if (cg.fn_ty.cc != .naked or tag == .trap) try cg.e.brk(1),
    }
}

/// Writes a `br`'s operand to its block's result.
fn brResult(cg: *CodeGen, br: @FieldType(Inst.Data, "br")) Error!void {
    switch (cg.homes[@backingInt(br.block_inst)]) {
        .slot => |m| {
            // Computed there (`elide.blockResults`).
            if (br.operand.toIndex()) |v| if (cg.homes[@backingInt(v)] == .slot and std.meta.eql(cg.homes[@backingInt(v)].slot, m)) return;
            try cg.copyTo(m, br.operand);
        },
        else => {},
    }
}

fn jumpTo(cg: *CodeGen, target: u32, next: Ssa.Block.Index) Error!void {
    if (cg.ssa.fwd.items[target] != next) try cg.e.b(.{ .label = cg.blockLabel(target) });
}

fn blockLabel(cg: *CodeGen, target: u32) Encoder.Label {
    return cg.labels[@backingInt(cg.ssa.fwd.items[target])];
}

/// Branches to the case holding the operand's value; the else block
/// follows. Cases with constant values are sorted and lowered as a binary
/// search over them, with a jump table for each dense enough run and
/// compares with immediates at the leaves (`switch_br.lower`). Items whose
/// values only the linker knows (error codes) and wide integers get a
/// compare and branch per item, in order. Returns whether the code falls
/// through to what follows, the jump to the else block.
fn switchBr(cg: *CodeGen, data: Inst.Data, term: Ssa.Term) Error!bool {
    const ir = cg.ir;
    const extra = ir.extraData(Ir.SwitchBr, data.pl_op.payload);
    const op_ty = cg.typeOf(data.pl_op.operand);
    const wide = cg.isWideInt(op_ty);
    const blocks = cg.ssa.switchCases(term, extra.data.cases_len);
    if (!wide) sorted: {
        var cases: std.ArrayList(switch_br.Case) = .empty;
        defer cases.deinit(cg.gpa);
        const flip: u64 = if (cg.signed(op_ty)) @as(u64, 1) << 63 else 0;
        var it = ir.switchCases(data.pl_op.payload);
        for (blocks) |case_block| {
            const c = it.next().?;
            const label = cg.blockLabel(@backingInt(case_block));
            for (c.items) |item| {
                const v = switch (try cg.locOf(item)) {
                    .imm => |v| v,
                    else => break :sorted,
                };
                try cases.append(cg.gpa, .{ .lo = v ^ flip, .hi = v ^ flip, .label = @backingInt(label) });
            }
            var k: usize = 0;
            while (k < c.ranges.len) : (k += 2) {
                const lo = (try cg.locOf(c.ranges[k])).imm;
                const hi = (try cg.locOf(c.ranges[k + 1])).imm;
                try cases.append(cg.gpa, .{ .lo = lo ^ flip, .hi = hi ^ flip, .label = @backingInt(label) });
            }
        }
        try cg.load(.x9, data.pl_op.operand);
        const else_label = cg.blockLabel(term.succ[1]);
        const em: SwitchEmit = .{ .cg = cg, .flip = flip, .else_label = else_label };
        const b = switch_br.bounds(switch (Type.class(cg.ip, op_ty)) {
            .int, .@"enum" => Type.intInfo(cg.ip, op_ty).bits,
            else => Type.abiSize(cg.ip, op_ty) * 8,
        }, flip != 0);
        return switch_br.lower(cg.gpa, em, switch_br.prepare(cases.items), b[0], b[1], @backingInt(else_label));
    }
    if (!wide) try cg.load(.x9, data.pl_op.operand);
    // Ranges only on integers of at most 64 bits, sorted above.
    var it = ir.switchCases(data.pl_op.payload);
    for (blocks) |case_block| {
        const c = it.next().?;
        const label = cg.blockLabel(@backingInt(case_block));
        for (c.items) |item| {
            if (wide) {
                try cg.wideEq(data.pl_op.operand, item);
                try cg.e.cbz(false, .x, .x9, label);
                continue;
            }
            try cg.cmpOperand(.x9, item);
            try cg.e.bcond(.eq, label);
        }
    }
    return true;
}

/// Emits `switch_br.lower`'s steps for a switch on the value in x9. Uses
/// x10, x11, x16, and x17.
const SwitchEmit = struct {
    cg: *CodeGen,
    /// The sign bit, for a signed operand: a key is the value with it
    /// flipped.
    flip: u64,
    else_label: Encoder.Label,

    pub fn newLabel(s: SwitchEmit) Error!u32 {
        return @backingInt(try s.cg.e.newLabel());
    }

    pub fn bind(s: SwitchEmit, l: u32) void {
        s.cg.e.bind(@fromBackingInt(l));
    }

    pub fn jump(s: SwitchEmit, l: u32) Error!void {
        try s.cg.e.b(.{ .label = @fromBackingInt(l) });
    }

    /// `cmp r, #v`, through x10 when `v` is no immediate.
    fn cmpImm(s: SwitchEmit, r: Reg, v: u64) Error!void {
        const cg = s.cg;
        if (v < 4096) return cg.e.cmp(.x, r, .{ .imm = @intCast(v) });
        if (-%v < 4096) return cg.e.cmn(.x, r, .{ .imm = @intCast(-%v) });
        try cg.e.movImm(.x, .x10, v);
        try cg.e.cmp(.x, r, .r(.x10));
    }

    pub fn branch(s: SwitchEmit, key: u64, cond: std.math.CompareOperator, l: u32, again: bool) Error!void {
        if (!again) try s.cmpImm(.x9, key ^ s.flip);
        const is_signed = s.flip != 0;
        const cc: Cond = switch (cond) {
            .lt => if (is_signed) .lt else .lo,
            .lte => if (is_signed) .le else .ls,
            .eq => .eq,
            .gte => if (is_signed) .ge else .hs,
            else => unreachable,
        };
        try s.cg.e.bcond(cc, @fromBackingInt(l));
    }

    /// The register holding the key minus `lo` (as values), whose keys
    /// `lo` through `lo + n` are then 0 through n unsigned: x9 itself when
    /// `lo` is 0, else x11.
    fn offset(s: SwitchEmit, lo: u64) Error!Reg {
        const cg = s.cg;
        const v = lo ^ s.flip;
        if (v == 0) return .x9;
        if (v < 4096) {
            try cg.e.addSub(.sub, .x, .x11, .x9, .{ .imm = @intCast(v) });
        } else if (-%v < 4096) {
            try cg.e.addSub(.add, .x, .x11, .x9, .{ .imm = @intCast(-%v) });
        } else {
            try cg.e.movImm(.x, .x11, v);
            try cg.e.addSub(.sub, .x, .x11, .x9, .r(.x11));
        }
        return .x11;
    }

    pub fn branchIn(s: SwitchEmit, lo: u64, hi: u64, l: u32) Error!void {
        const r = try s.offset(lo);
        try s.cmpImm(r, hi - lo);
        try s.cg.e.bcond(.ls, @fromBackingInt(l));
    }

    /// 32-bit offsets of the targets from the table, which follows the
    /// indirect branch.
    pub fn table(s: SwitchEmit, cases: []const switch_br.Case, lo: u64, hi: u64, check: bool, out: u32) Error!void {
        const cg = s.cg;
        const r = try s.offset(lo);
        if (check) {
            try s.cmpImm(r, hi - lo);
            try cg.e.bcond(.hi, @fromBackingInt(out));
        }
        const tab = try cg.e.newLabel();
        try cg.e.adr(.x16, tab);
        try cg.e.ldrs(.word, .x, .x17, .{ .base = .x16, .offset = .{ .index = .{ .reg = r, .scaled = true } } });
        try cg.e.addSub(.add, .x, .x16, .x16, .r(.x17));
        try cg.e.br(.x16);
        cg.e.bind(tab);
        var k = lo;
        for (cases) |c| {
            while (k < c.lo) : (k += 1) try cg.e.labelDelta(s.else_label, tab);
            while (true) : (k += 1) {
                try cg.e.labelDelta(@fromBackingInt(c.label), tab);
                if (k == c.hi) break;
            }
            // Past the last key there may be none.
            k +%= 1;
        }
    }
};

/// `cmp lhs, ref`, with `ref` as an immediate when it fits. Uses x10.
fn cmpOperand(cg: *CodeGen, lhs: Reg, ref: Ref) Error!void {
    switch (try cg.locOf(ref)) {
        .imm => |v| {
            if (v < 4096) return cg.e.cmp(.x, lhs, .{ .imm = @intCast(v) });
            const neg = -%v;
            if (neg < 4096) return cg.e.cmn(.x, lhs, .{ .imm = @intCast(neg) });
        },
        else => {},
    }
    try cg.e.cmp(.x, lhs, .r(try cg.use(ref, .x10)));
}

/// Emits a value, from its IR instruction.
fn genInst(cg: *CodeGen, inst: Inst.Index) Error!void {
    const ip = cg.ip;
    const ir = cg.ir;
    const tag = ir.instructions.items(.tag)[@backingInt(inst)];
    const data = ir.instructions.items(.data)[@backingInt(inst)];
    try cg.checkNaked(tag);
    if (vector.lowers(cg, inst)) return vector.gen(cg, inst, tag, data);
    switch (tag) {
        .arg => {},
        .comptime_tick, .comptime_quota, .comptime_dep, .comptime_effect, .comptime_exit, .comptime_ref => unreachable,
        // Vector-only, lowered in vector.zig.
        .cmp_vector, .reduce, .min_int, .max_int, .select, .shuffle => unreachable,
        .dbg_stmt => {
            cg.dbg_line = data.dbg_stmt.line;
            cg.dbg_column = data.dbg_stmt.column;
            try cg.e.line(data.dbg_stmt.line, data.dbg_stmt.column);
        },
        .dbg_inline_begin => try cg.beginInline(data.dbg_inline.func, ir.extraData(Ir.DbgInline, data.dbg_inline.payload).data),
        .dbg_inline_end => try cg.endInline(),
        .alloc => {
            // A promoted variable in a register needs no memory.
            if (data.ty == .none or cg.homes[@backingInt(inst)] == .reg or cg.homes[@backingInt(inst)] == .vreg or cg.homes[@backingInt(inst)] == .regs) return;
            const info = Type.ptrInfo(ip, data.ty);
            const size = @max(Type.abiSize(ip, info.child), 1);
            const alignment = cg.allocAlignment(data.ty);
            if (inst == cg.rvo_alloc) {
                // The result's memory, through the pointer the caller passed.
                cg.homes[@backingInt(inst)] = .{ .slot = cg.ret_ptr_slot.? };
                return;
            }
            if (cg.payload_region.count() != 0) if (cg.payload_region.get(@backingInt(inst))) |r| {
                // The error union its initializer unwraps, around it.
                const eu_ty = ir.typeOfIndex(@fromBackingInt(r[0]), ip);
                const region = try cg.allocSlot(Type.abiSize(ip, eu_ty), Type.abiAlignment(ip, eu_ty));
                const payload = region.plus(Type.errorUnionLayout(ip, eu_ty).payload_offset);
                cg.homes[r[0]] = .{ .slot = region };
                cg.homes[r[1]] = .{ .slot = payload };
                cg.homes[@backingInt(inst)] = .{ .frame_addr = payload };
                return;
            };
            if (cg.initializerMem(@backingInt(inst))) |m| if (@rem(m.off, @as(i32, @intCast(@min(alignment, 16)))) == 0 and alignment <= 16) {
                cg.homes[@backingInt(inst)] = .{ .frame_addr = m };
                return;
            };
            if (alignment <= 16) {
                cg.homes[@backingInt(inst)] = .{ .frame_addr = try cg.allocSlot(size, alignment) };
                return;
            }
            cg.homes[@backingInt(inst)] = .{ .slot = try cg.alignedBuffer(.x9, size, alignment) };
        },
        .load => {
            const ty = data.ty_op.ty;
            // Read in place from the result (`elide.resultAlloc`).
            if (cg.homes[@backingInt(inst)] == .result) return;
            // A forwarded constant is the value stored (`Live.fwd`), whose
            // interval `Ssa.plan` extended over the load's.
            if (cg.live) {
                const w = cg.ssa.live.items(.fwd)[@backingInt(inst)];
                if (w != Ssa.no_tie) {
                    cg.homes[@backingInt(inst)] = cg.homes[w];
                    return;
                }
            }
            // Read in place by its users (`view.plan`, `elide`), whose pointer lives
            // until they have.
            if (cg.views.bit_length != 0 and cg.views.isSet(@backingInt(inst))) switch (try cg.locOf(data.ty_op.operand)) {
                .addr => |m| {
                    cg.homes[@backingInt(inst)] = .{ .slot = m };
                    return;
                },
                .reg => |r| {
                    cg.homes[@backingInt(inst)] = .{ .slot = .at(r, 0) };
                    return;
                },
                else => {},
            };
            // A load of a promoted variable is a move, or nothing when it
            // shares the variable's register (`Live.share`).
            if (cg.promotedV(data.ty_op.operand)) |v| {
                if (cg.inVec(ty)) {
                    if (cg.homes[@backingInt(inst)] == .vreg) return vector.move(cg, cg.homes[@backingInt(inst)].vreg, v);
                    return vector.storeMem(cg, (try cg.resultMem(inst, ty)) orelse return, v, @intCast(Type.abiSize(ip, ty)));
                }
                if (cg.homes[@backingInt(inst)] == .vreg and cg.homes[@backingInt(inst)].vreg == v) return;
                return cg.setFpResult(inst, ty, v);
            }
            if (cg.promoted(data.ty_op.operand)) |v| {
                if (cg.homes[@backingInt(inst)] == .reg and cg.homes[@backingInt(inst)].reg == v) return;
                return cg.setResult(inst, ty, v);
            }
            if (cg.promotedPair(data.ty_op.operand)) |p| {
                if (cg.pairOf(inst.toRef())) |d| return cg.loadRegs(d, data.ty_op.operand);
                return cg.storeRegsMem((try cg.resultMem(inst, ty)) orelse return, p);
            }
            if (cg.paddedVector(ty)) {
                const dst = try cg.resultMem(inst, ty) orelse return;
                try cg.load(.x11, data.ty_op.operand);
                return cg.copyMem(dst, .at(.x11, 0), Type.laneBytes(ip, ty));
            }
            if (cg.pairOf(inst.toRef())) |d| return cg.loadRegsMem(d, try cg.ptrMem(data.ty_op.operand));
            if (cg.homes[@backingInt(inst)] == .vreg and cg.inVec(ty))
                return vector.loadMem(cg, cg.homes[@backingInt(inst)].vreg, try cg.ptrMem(data.ty_op.operand), @intCast(Type.abiSize(ip, ty)));
            if (cg.passInRegs(ty)) {
                const m = try cg.ptrMem(data.ty_op.operand);
                if (cg.homes[@backingInt(inst)] == .reg) return cg.loadMem(cg.homes[@backingInt(inst)].reg, m, ty);
                if (cg.homes[@backingInt(inst)] == .vreg) return cg.loadFp(cg.homes[@backingInt(inst)].vreg, memVal(ty, m));
                const d = cg.resultReg(inst, .x9);
                try cg.loadMem(d, m, ty);
                return cg.setResult(inst, ty, d);
            }
            const dst = try cg.resultMem(inst, ty) orelse return;
            try cg.load(.x11, data.ty_op.operand);
            try cg.copyLoaded(dst, .at(.x11, 0), ty);
        },
        .store => {
            // Built there (`elide.planDeferred`).
            if (cg.in_place.count() != 0) if (data.bin_op.rhs.toIndex()) |v| if (cg.in_place.contains(@backingInt(v))) return;
            // A `*const` alloc that is its initializer's memory, or an
            // alloc that shares its initializer's region.
            if (data.bin_op.lhs.toIndex()) |a| if (data.bin_op.rhs.toIndex()) |v| if (cg.homes[@backingInt(a)] == .frame_addr and cg.homes[@backingInt(v)] == .slot and
                std.meta.eql(cg.homes[@backingInt(a)].frame_addr, cg.homes[@backingInt(v)].slot)) return;
            const val = vector.stored(cg, data.bin_op.rhs);
            const padded = cg.paddedVector(cg.typeOf(val));
            const size = if (padded) Type.laneBytes(ip, cg.typeOf(val)) else Type.abiSize(ip, cg.typeOf(val));
            if (size == 0) return;
            if (cg.promoted(data.bin_op.lhs)) |v| return cg.load(v, val);
            if (cg.promotedPair(data.bin_op.lhs)) |p| return cg.loadRegs(p, val);
            if (cg.promotedV(data.bin_op.lhs)) |v| return if (cg.inVec(cg.typeOf(val))) vector.loadVec(cg, v, val) else cg.loadFp(v, try cg.valOf(val));
            const m = try cg.ptrMem(data.bin_op.lhs);
            if (val.toInterned()) |v| if (ip.keyTag(v) == .undef and (padded or !cg.passInRegs(cg.typeOf(val)))) return cg.fillMem(m, size, 0xaa);
            if (padded) return cg.copyMem(m, try cg.memOf(val), size);
            try cg.copyTo(m, val);
        },

        .add_wrap, .sub_wrap, .mul_wrap, .bit_and, .bit_or, .xor, .shl, .shr, .div_trunc, .div_floor, .div_ceil, .rem, .mod => {
            const ty = cg.typeOf(data.bin_op.lhs);
            if (cg.isFloat(ty)) return cg.genFloat(inst, tag, data);
            if (cg.isWideInt(ty)) return cg.genWide(inst, tag, data);
            const d = cg.resultReg(inst, .x9);
            try cg.binOp(tag, ty, data.bin_op.lhs, data.bin_op.rhs, d);
            try cg.setResult(inst, ty, d);
        },
        .add_with_overflow, .sub_with_overflow, .mul_with_overflow => try cg.overflowOp(inst, tag, data),
        .add_float, .sub_float, .mul_float, .div_float, .min_float, .max_float, .neg_float, .abs_float => try cg.genFloat(inst, tag, data),
        .sqrt, .sin, .cos, .tan, .exp, .exp2, .log, .log2, .log10, .floor, .ceil, .round, .trunc_float => try cg.genFloat(inst, tag, data),
        .mul_add, .float_cast, .float_from_int, .int_from_float => try cg.genFloat(inst, tag, data),
        .not => {
            const ty = data.ty_op.ty;
            if (cg.isWideInt(ty)) return cg.genWide(inst, tag, data);
            const a = try cg.use(data.ty_op.operand, .x9);
            const d = cg.resultReg(inst, .x9);
            if (ty == .bool_type) {
                try cg.e.logic(.eor, .x, d, a, .{ .imm = 1 });
            } else {
                try cg.e.mvn(.x, d, a);
                try cg.normalize(d, ty);
            }
            try cg.setResult(inst, ty, d);
        },
        .cmp_lt, .cmp_lte, .cmp_eq, .cmp_gte, .cmp_gt, .cmp_neq => {
            const ty = cg.typeOf(data.bin_op.lhs);
            if (cg.isFloat(ty)) return cg.genFloat(inst, tag, data);
            if (cg.isWideInt(ty)) return cg.genWide(inst, tag, data);
            try cg.genCond(inst);
        },
        .atomic_load => {
            const ty = data.ty_op.ty;
            const size = Type.abiSize(ip, ty);
            if (size == 0) return;
            if (size == 16) return cg.atomicLoad16(inst, ty, data.ty_op.operand);
            if (!cg.passInRegs(ty)) return cg.fail("atomic load of {d} bytes", .{size});
            try cg.load(.x12, data.ty_op.operand);
            try cg.e.ldar(sizeOf(size), .x9, .x12);
            try cg.setResult(inst, ty, .x9);
        },
        .atomic_store => {
            const size = Type.abiSize(ip, cg.typeOf(data.bin_op.rhs));
            if (size == 0) return;
            if (size == 16) return cg.atomicStore16(data.bin_op.lhs, data.bin_op.rhs);
            if (!cg.passInRegs(cg.typeOf(data.bin_op.rhs))) return cg.fail("atomic store of {d} bytes", .{size});
            try cg.load(.x12, data.bin_op.lhs);
            try cg.load(.x9, data.bin_op.rhs);
            try cg.e.stlr(sizeOf(size), .x9, .x12);
        },
        .atomic_rmw => try cg.atomicRmw(inst, data),
        .cmpxchg => {
            const x = ir.extraData(Ir.Cmpxchg, data.ty_pl.payload).data;
            const elem_ty = cg.typeOf(x.expected);
            const bytes = Type.abiSize(ip, elem_ty);
            if (bytes == 16) return cg.cmpxchg16(inst, data.ty_pl.ty, x);
            if (!cg.passInRegs(elem_ty)) return cg.fail("cmpxchg of {d} bytes", .{bytes});
            const size = sizeOf(bytes);
            try cg.load(.x12, x.ptr);
            try cg.load(.x9, x.expected);
            try cg.load(.x10, x.new);
            // cas zero-extends the value it loads: compare at its width.
            if (bytes < 8) try cg.e.uxt(size, .x9, .x9);
            try cg.e.mov(.x, .x11, .x9);
            try cg.atomicCas(size, .x9, .x10, .x12);
            try cg.e.cmp(.x, .x9, .r(.x11));
            const dst = try cg.resultMem(inst, data.ty_pl.ty) orelse return;
            if (Type.optionalReprIsPtr(ip, elem_ty)) {
                // Null (0) on success, else the pointer found.
                try cg.e.csel(.csel, .x, .x13, .x9, .zr, .ne);
                try cg.storeReg(dst, .x13, 8);
            } else {
                try cg.e.cset(.x, .x13, .ne);
                try cg.storeReg(dst.plus(Type.optionalFlagOffset(ip, data.ty_pl.ty)), .x13, 1);
                try cg.storeReg(dst, .x9, bytes);
            }
        },
        .ret_addr, .frame_addr => {
            if (tag == .ret_addr) {
                try cg.e.ldr(.dword, .x9, .at(.fp, 8));
            } else {
                try cg.e.mov(.x, .x9, .fp);
            }
            try cg.setResult(inst, .usize_type, .x9);
        },
        .extern_ptr => {
            const name = ip.stringSlice(@fromBackingInt(data.ty_pl.payload));
            const weak = Type.class(ip, data.ty_pl.ty) == .optional;
            _ = try cg.emit.requestCompilerRtExport(name);
            const slot = try cg.emit.useExtern(name, weak);
            try cg.loadMem(.x9, .sym(slot, 0), .usize_type);
            try cg.setResult(inst, data.ty_pl.ty, .x9);
        },
        .extern_pcrel => return cg.fail("@extern with '.relocation = .pcrel' on aarch64-macos", .{}),
        .extern_tls => {
            const name = ip.stringSlice(@fromBackingInt(data.ty_pl.payload));
            if (cg.ip.target == .aarch64_linux) {
                try cg.linuxThreadLocal(try cg.emit.tlsTarget(name));
                return cg.setResult(inst, data.ty_pl.ty, .x9);
            }
            // The symbol's address is its descriptor's, in another image too.
            try cg.loadMem(.x0, .sym(try cg.emit.useExtern(name, false), 0), .usize_type);
            try cg.e.threadLocalThunk();
            try cg.setResult(inst, data.ty_pl.ty, .x0);
        },
        .c_va_start => {
            // Apple's `va_list` is the address of the next variadic
            // argument, all of which are on the stack.
            try cg.addImm(.x9, .fp, 16 + cg.va_stack);
            try cg.setResult(inst, data.ty, .x9);
        },
        .c_va_arg => try cg.cVaArg(inst, data.ty_op.ty, data.ty_op.operand),
        .c_va_copy => {
            try cg.load(.x12, data.ty_op.operand);
            try cg.e.ldr(.dword, .x9, .at(.x12, 0));
            try cg.setResult(inst, data.ty_op.ty, .x9);
        },
        .err_return_trace => {
            try cg.loadTrace(.x9);
            try cg.setResult(inst, data.ty, .x9);
        },
        .set_err_return_trace => {
            // Sema sets up a trace only in functions other than `.auto`
            // ones (`setupParams`).
            assert(!cg.trace_x15);
            if (cg.trace_slot == null) cg.trace_slot = try cg.allocSlot(8, 8);
            try cg.load(.x9, data.un_op);
            try cg.storeReg(cg.trace_slot.?, .x9, 8);
        },
        .save_err_return_trace_index => {
            if (data.ty_pl.ty == .none) return;
            const off: i32 = @intCast(Type.fieldOffset(ip, data.ty_pl.ty, data.ty_pl.payload));
            if (cg.trace_x15) {
                try cg.loadMem(.x9, .at(.x15, off), .usize_type);
            } else if (cg.trace_slot) |m| {
                try cg.loadMem(.x9, m, .usize_type);
                try cg.loadMem(.x9, .at(.x9, off), .usize_type);
            } else {
                try cg.e.movImm(.x, .x9, 0);
            }
            try cg.setResult(inst, .usize_type, .x9);
        },
        .tls_ptr => {
            const key = try cg.emit.navKey(@fromBackingInt(data.ty_pl.payload));
            if (cg.ip.target == .aarch64_linux) {
                try cg.linuxThreadLocal(.{ .key = key, .local = true });
                return cg.setResult(inst, data.ty_pl.ty, .x9);
            }
            try cg.e.threadLocalAddr(key);
            try cg.setResult(inst, data.ty_pl.ty, .x0);
        },
        .intcast, .trunc, .bitcast, .ptr_from_int => {
            const ty = data.ty_op.ty;
            const src_ty = cg.typeOf(data.ty_op.operand);
            // Its operand's memory (`Home.result`).
            if (cg.homes[@backingInt(inst)] == .result) return;
            if (tag != .ptr_from_int and (cg.isWideInt(ty) or cg.isWideInt(src_ty)) and Type.isInt(ip, ty)) {
                if (int128.lowers(cg, inst) != null) return int128.gen(cg, inst, tag, data);
                // A 16-byte vector as a 128-bit integer in a pair.
                if (tag == .bitcast) if (cg.pairOf(inst.toRef())) |d| return cg.loadRegs(d, data.ty_op.operand);
                // A 16-byte vector in a register, stored as the integer.
                if (tag == .bitcast) if (try cg.locOf(data.ty_op.operand) == .vreg) {
                    const v = (try cg.locOf(data.ty_op.operand)).vreg;
                    return vector.storeMem(cg, (try cg.resultMem(inst, ty)) orelse return, v, @intCast(Type.abiSize(ip, ty)));
                };
                // A wide integer truncated to a register: its low limb.
                if (tag != .bitcast and cg.passInRegs(ty) and Type.isInt(ip, src_ty)) {
                    const d = cg.resultReg(inst, .x9);
                    try cg.loadLimb(d, try cg.wideVal(data.ty_op.operand), 0);
                    try cg.normalize(d, ty);
                    return cg.setResult(inst, ty, d);
                }
                return cg.genWide(inst, tag, data);
            }
            const size = Type.abiSize(ip, ty);
            const src_size = Type.abiSize(ip, src_ty);
            if (cg.pairOf(inst.toRef())) |d| return cg.loadRegs(d, data.ty_op.operand);
            // A vector in a register from an array or vector of its size.
            if (vector.bitcastToVreg(cg, inst)) {
                const v = cg.homes[@backingInt(inst)].vreg;
                if (vector.loaded(cg, data.ty_op.operand)) |ptr| return vector.loadMem(cg, v, try cg.ptrMem(ptr), @intCast(size));
                return vector.loadVec(cg, v, data.ty_op.operand);
            }
            if (cg.passInRegs(ty) and cg.passInRegs(src_ty)) {
                try cg.load(.x9, data.ty_op.operand);
                if (Type.isInt(ip, ty)) try cg.normalize(.x9, ty);
                // A bool from an i1 (a lane of a vector bitcast): its
                // register holds -1 as all ones.
                if (ty == .bool_type and src_ty != .bool_type) try cg.e.logic(.@"and", .x, .x9, .x9, .{ .imm = 1 });
                return cg.setResult(inst, ty, .x9);
            }
            const dst = try cg.resultMem(inst, ty) orelse return;
            if (src_size != size) {
                // A bitcast between a vector and an array or integer
                // without its padding: the low bytes.
                try cg.fillMem(dst, size, 0);
                try cg.copyMem(dst, try cg.memOf(data.ty_op.operand), @min(size, src_size));
                if (Type.isInt(ip, ty) and cg.passInRegs(ty)) {
                    try cg.loadKnown(.x9, dst, ty);
                    try cg.normalize(.x9, ty);
                    try cg.storeReg(dst, .x9, size);
                }
            } else {
                try cg.copyTo(dst, data.ty_op.operand);
            }
        },
        .error_name => {
            // The table holds a slice per error code.
            try cg.emit.useErrorNames();
            const dst = try cg.resultMem(inst, .slice_const_u8_sentinel_0_type) orelse return;
            try cg.load(.x9, data.un_op);
            try cg.e.uxt(.half, .x9, .x9);
            try cg.e.loadAddr(.x12, Emit.error_name_table, 0);
            try cg.e.addSub(.add, .x, .x12, .x12, .{ .reg = .{ .reg = .x9, .amount = 4 } });
            try cg.copyMem(dst, .at(.x12, 0), 16);
        },
        .int_from_bool, .int_from_ptr => |t| {
            try cg.load(.x9, data.un_op);
            if (t == .int_from_bool and !Ssa.isBit(ir, data.un_op)) try cg.e.logic(.@"and", .x, .x9, .x9, .{ .imm = 1 });
            try cg.setResult(inst, ir.typeOfIndex(inst, ip), .x9);
        },

        // The block's result, which each `br` writes (see `genTerm`).
        .block => _ = try cg.slotFor(inst, data.ty_pl.ty),
        .loop => {},
        .repeat, .br, .cond_br, .switch_br, .ret, .unreach, .trap => unreachable,
        // As LLVM lowers `@breakpoint` on Darwin.
        .breakpoint => try cg.e.brk(0xf000),
        .call => try cg.call(inst, data),

        .struct_field_ptr => {
            const sf = ir.extraData(Ir.StructField, data.ty_pl.payload).data;
            const container = Type.ptrInfo(ip, cg.typeOf(sf.operand)).child;
            try cg.addrPlus(.x9, sf.operand, Type.fieldOffset(ip, container, sf.index));
            try cg.setResult(inst, data.ty_pl.ty, .x9);
        },
        .struct_field_val => {
            const sf = ir.extraData(Ir.StructField, data.ty_pl.payload).data;
            // Written by the overflow operation.
            if (sf.operand.toIndex()) |op| if (cg.fate(op) == .pair) return;
            const ty = data.ty_pl.ty;
            // The field a vector-register struct wraps.
            if (cg.inVec(ty) and cg.inVec(cg.typeOf(sf.operand))) return vector.copy(cg, inst, ty, sf.operand);
            const off = Type.fieldOffset(ip, cg.typeOf(sf.operand), sf.index);
            const src = try cg.memOf(sf.operand);
            if (cg.pairOf(inst.toRef())) |d| return cg.loadRegsMem(d, src.plus(off));
            if (cg.passInRegs(ty)) {
                const d = cg.resultReg(inst, .x9);
                try cg.loadMem(d, src.plus(off), ty);
                return cg.setResult(inst, ty, d);
            }
            const dst = try cg.resultMem(inst, ty) orelse return;
            try cg.copyLoaded(dst, src.plus(off), ty);
        },
        .ptr_elem_ptr, .slice_elem_ptr, .ptr_add => {
            const bin = ir.extraData(Ir.Bin, data.ty_pl.payload).data;
            const elem_ty = Type.ptrInfo(ip, data.ty_pl.ty).child;
            const d = cg.resultReg(inst, .x9);
            try cg.elemAddrTo(d, tag == .slice_elem_ptr, bin.lhs, bin.rhs, Type.abiSize(ip, elem_ty));
            try cg.setResult(inst, data.ty_pl.ty, d);
        },
        .vector_store_elem => {
            const bin = ir.extraData(Ir.Bin, data.pl_op.payload).data;
            const elem_ty = Type.childType(ip, Type.ptrInfo(ip, cg.typeOf(data.pl_op.operand)).child);
            try cg.load(.x12, data.pl_op.operand);
            try cg.load(.x10, bin.lhs);
            if (elem_ty == .bool_type) {
                // Bit x10 % 8 of byte x10 / 8: clear it, then or in the value.
                try cg.e.addSub(.add, .x, .x12, .x12, .{ .reg = .{ .reg = .x10, .shift = .lsr, .amount = 3 } });
                try cg.e.logic(.@"and", .x, .x10, .x10, .{ .imm = 7 });
                try cg.e.movImm(.x, .x11, 1);
                try cg.e.shiftReg(.lsl, .x, .x11, .x11, .x10);
                try cg.e.ldr(.byte, .x13, .at(.x12, 0));
                try cg.e.logic(.bic, .x, .x13, .x13, .r(.x11));
                try cg.load(.x9, bin.rhs);
                try cg.e.shiftReg(.lsl, .x, .x9, .x9, .x10);
                try cg.e.logic(.orr, .x, .x13, .x13, .r(.x9));
                try cg.e.str(.byte, .x13, .at(.x12, 0));
                return;
            }
            try cg.scaleAdd(.x12, .x10, Type.abiSize(ip, elem_ty));
            try cg.copyTo(.at(.x12, 0), bin.rhs);
        },
        .slice_elem_val => {
            const ty = ir.typeOfIndex(inst, ip);
            const size = Type.abiSize(ip, ty);
            try cg.elemAddrTo(.x12, true, data.bin_op.lhs, data.bin_op.rhs, size);
            if (cg.pairOf(inst.toRef())) |d| return cg.loadRegsMem(d, .at(.x12, 0));
            if (cg.passInRegs(ty)) {
                const d = cg.resultReg(inst, .x9);
                try cg.loadMem(d, .at(.x12, 0), ty);
                return cg.setResult(inst, ty, d);
            }
            const dst = try cg.resultMem(inst, ty) orelse return;
            try cg.copyLoaded(dst, .at(.x12, 0), ty);
        },
        .array_elem_val => {
            const ty = ir.typeOfIndex(inst, ip);
            const size = Type.abiSize(ip, ty);
            const packed_bool = ty == .bool_type and ip.keyTag(cg.typeOf(data.bin_op.lhs)) == .vector_type;
            // A constant index needs no address, nor for a float the vector
            // in memory. One out of bounds is in code that never runs.
            if (!packed_bool and cg.passInRegs(ty)) if (data.bin_op.rhs.toInterned()) |v| if (ip.intValue(u31, v)) |i| if (i * size < Type.abiSize(ip, cg.typeOf(data.bin_op.lhs))) {
                if (size >= 4 and cg.isFloat(ty)) if (data.bin_op.lhs.toIndex()) |x| switch (cg.homes[@backingInt(x)]) {
                    .vreg => |n| {
                        const d = cg.fpResult(inst, .v0);
                        try vector.lane0(cg, d, n, @intCast(i), size);
                        return cg.setFpResult(inst, ty, d);
                    },
                    else => {},
                };
                const src = (try cg.memOf(data.bin_op.lhs)).plus(i * size);
                const d = cg.resultReg(inst, .x9);
                try cg.loadMem(d, src, ty);
                return cg.setResult(inst, ty, d);
            };
            const dst = try cg.resultMem(inst, ty) orelse return;
            try cg.addrTo(.x12, try cg.memOf(data.bin_op.lhs));
            try cg.load(.x10, data.bin_op.rhs);
            if (packed_bool) {
                // Bit x10 % 8 of byte x10 / 8.
                try cg.e.addSub(.add, .x, .x12, .x12, .{ .reg = .{ .reg = .x10, .shift = .lsr, .amount = 3 } });
                try cg.e.ldr(.byte, .x9, .at(.x12, 0));
                try cg.e.logic(.@"and", .x, .x10, .x10, .{ .imm = 7 });
                try cg.e.shiftReg(.lsr, .x, .x9, .x9, .x10);
                try cg.e.logic(.@"and", .x, .x9, .x9, .{ .imm = 1 });
                return cg.storeReg(dst, .x9, 1);
            }
            try cg.scaleAdd(.x12, .x10, size);
            try cg.copyLoaded(dst, .at(.x12, 0), ty);
        },
        .slice_ptr, .slice_len => {
            if (cg.pairOf(data.ty_op.operand)) |p| {
                const r = if (tag == .slice_len) p.hi else p.lo;
                // Folded: the slice's register itself (`lengthenIntervals`).
                if (cg.pair_base[@backingInt(inst)] != no_base and cg.homes[@backingInt(inst)] == .none) {
                    cg.homes[@backingInt(inst)] = .{ .reg = r };
                    return;
                }
                return cg.setResult(inst, data.ty_op.ty, r);
            }
            const src = try cg.memOf(data.ty_op.operand);
            const d = cg.resultReg(inst, .x9);
            try cg.loadMem(d, src.plus(if (tag == .slice_len) 8 else 0), .usize_type);
            try cg.setResult(inst, data.ty_op.ty, d);
        },
        .slice => {
            const bin = ir.extraData(Ir.Bin, data.ty_pl.payload).data;
            if (cg.pairOf(inst.toRef())) |d| {
                // A pair takes no operand's register (`Ssa.allocate`).
                try cg.load(d.lo, bin.lhs);
                return cg.load(d.hi, bin.rhs);
            }
            const dst = try cg.resultMem(inst, data.ty_pl.ty) orelse return;
            try cg.load(.x9, bin.lhs);
            try cg.storeReg(dst, .x9, 8);
            try cg.load(.x9, bin.rhs);
            try cg.storeReg(dst.plus(8), .x9, 8);
        },

        .is_non_null, .is_non_err, .cmp_lt_errors_len => try cg.genCond(inst),
        .optional_payload => {
            const child = data.ty_op.ty;
            if (cg.pairOf(inst.toRef())) |d| return cg.loadRegs(d, data.ty_op.operand);
            if (Type.optionalReprIsPtr(ip, child)) {
                try cg.load(.x9, data.ty_op.operand);
                return cg.setResult(inst, child, .x9);
            }
            const src = try cg.memOf(data.ty_op.operand);
            if (cg.passInRegs(child)) {
                const d = cg.resultReg(inst, .x9);
                try cg.loadMem(d, src, child);
                return cg.setResult(inst, child, d);
            }
            const dst = try cg.resultMem(inst, child) orelse return;
            try cg.copyLoaded(dst, src, child);
        },
        .optional_payload_ptr, .optional_payload_ptr_set => {
            try cg.load(.x9, data.ty_op.operand);
            if (tag == .optional_payload_ptr_set) {
                const opt_ty = Type.ptrInfo(ip, cg.typeOf(data.ty_op.operand)).child;
                if (!Type.optionalReprIsPayload(ip, Type.childType(ip, opt_ty))) {
                    try cg.e.movImm(.x, .x10, 1);
                    try cg.storeReg(.at(.x9, @intCast(Type.optionalFlagOffset(ip, opt_ty))), .x10, 1);
                }
            }
            try cg.setResult(inst, data.ty_op.ty, .x9);
        },
        .wrap_optional => {
            const opt_ty = data.ty_op.ty;
            if (cg.pairOf(inst.toRef())) |d| return cg.loadRegs(d, data.ty_op.operand);
            const dst = try cg.resultMem(inst, opt_ty) orelse return;
            try cg.copyTo(dst, data.ty_op.operand);
            if (!Type.optionalReprIsPayload(ip, Type.childType(ip, opt_ty))) {
                try cg.e.movImm(.x, .x10, 1);
                try cg.storeReg(dst.plus(Type.optionalFlagOffset(ip, opt_ty)), .x10, 1);
            }
        },
        .unwrap_errunion_payload, .unwrap_errunion_err => {
            // Read in place in the function's result (`elide.planRetCalls`).
            if (cg.homes[@backingInt(inst)] == .result) return;
            const ty = data.ty_op.ty;
            const layout = Type.errorUnionLayout(ip, cg.typeOf(data.ty_op.operand));
            const off = if (tag == .unwrap_errunion_err) layout.err_offset else layout.payload_offset;
            if (cg.pairOf(data.ty_op.operand)) |p| {
                if (tag == .unwrap_errunion_payload) return cg.setResult(inst, ty, p.hi);
                const d = cg.resultReg(inst, .x9);
                try cg.e.uxt(.half, d, p.lo);
                return cg.setResult(inst, ty, d);
            }
            const src = try cg.memOf(data.ty_op.operand);
            if (cg.pairOf(inst.toRef())) |d| return cg.loadRegsMem(d, src.plus(off));
            if (cg.passInRegs(ty)) {
                const d = cg.resultReg(inst, .x9);
                try cg.loadMem(d, src.plus(off), ty);
                return cg.setResult(inst, ty, d);
            }
            const dst = try cg.resultMem(inst, ty) orelse return;
            try cg.copyLoaded(dst, src.plus(off), ty);
        },
        .unwrap_errunion_payload_ptr, .errunion_payload_ptr_set => {
            const eu_ty = Type.ptrInfo(ip, cg.typeOf(data.ty_op.operand)).child;
            const layout = Type.errorUnionLayout(ip, eu_ty);
            const off = layout.payload_offset;
            if (tag == .errunion_payload_ptr_set) {
                try cg.load(.x9, data.ty_op.operand);
                try cg.storeReg(.at(.x9, @intCast(layout.err_offset)), .zr, 2);
                try cg.addImm(.x9, .x9, @intCast(off));
            } else try cg.addrPlus(.x9, data.ty_op.operand, off);
            try cg.setResult(inst, data.ty_op.ty, .x9);
        },
        .wrap_errunion_payload, .wrap_errunion_err => {
            const eu_ty = data.ty_op.ty;
            if (cg.pairOf(inst.toRef())) |d| {
                // The payload is undefined in an error.
                if (tag == .wrap_errunion_err) return cg.load(d.lo, data.ty_op.operand);
                try cg.load(d.hi, data.ty_op.operand);
                return cg.e.movImm(.x, d.lo, 0);
            }
            const layout = Type.errorUnionLayout(ip, eu_ty);
            if (cg.homes[@backingInt(inst)] == .result) {
                // Its payload is already there (`elide.planRetCalls`).
                const m = (try cg.locOf(inst.toRef())).mem;
                return cg.storeReg(m.plus(layout.err_offset), .zr, 2);
            }
            const dst = try cg.resultMem(inst, eu_ty) orelse return;
            if (tag == .wrap_errunion_payload) {
                try cg.storeReg(dst.plus(layout.err_offset), .zr, 2);
                try cg.copyTo(dst.plus(layout.payload_offset), data.ty_op.operand);
            } else {
                try cg.load(.x9, data.ty_op.operand);
                try cg.storeReg(dst.plus(layout.err_offset), .x9, 2);
            }
        },
        .aggregate_init => {
            const ty = data.ty_pl.ty;
            const extra = ir.extraData(Ir.Aggregate, data.ty_pl.payload);
            const elems = ir.refSlice(extra.end, extra.data.len);
            // A vector-register struct is the field it wraps.
            if (ip.keyTag(ty) == .struct_type and cg.inVec(ty)) return vector.copy(cg, inst, ty, elems[shared_vector.wrappedField(ip, ty).?]);
            const dst = try cg.resultMem(inst, ty) orelse return;
            if (ip.keyTag(ty) == .vector_type and ip.keyPayload(.vector_type, ty).child == .bool_type) {
                // Bit-packed: element i is bit i % 8 of byte i / 8.
                const size = Type.abiSize(ip, ty);
                try cg.fillMem(dst, size, 0);
                var byte: u64 = 0;
                while (byte * 8 < elems.len) : (byte += 1) {
                    try cg.e.movImm(.x, .x11, 0);
                    for (elems[byte * 8 .. @min(elems.len, byte * 8 + 8)], 0..) |elem, bit| {
                        // An undefined lane's bits (0xaa) would spill into its neighbors'.
                        if (elem.toInterned()) |v| if (ip.keyTag(v) == .undef) continue;
                        try cg.load(.x9, elem);
                        try cg.e.logic(.orr, .x, .x11, .x11, .{ .reg = .{ .reg = .x9, .amount = @intCast(bit) } });
                    }
                    try cg.storeReg(dst.plus(byte), .x11, 1);
                }
                return;
            }
            // A run of one element over 128 bytes (a `@splat`), as the
            // x86_64 backend: copies of the element until they span 64
            // bytes, then one forward copy of what is written repeats it
            // (`copyMem` reads 32 bytes behind its writes at most).
            var first: usize = 0;
            if (elems.len > 1 and ip.keyTag(ty) != .struct_type and ip.keyTag(ty) != .tuple_type) {
                const elem_size = Type.abiSize(ip, cg.typeOf(elems[0]));
                const run = for (elems, 0..) |elem, i| {
                    if (elem != elems[0]) break i;
                } else elems.len;
                const total = run * elem_size;
                if (total > 128) {
                    var span: u64 = 0;
                    while (span < 64) : (span += elem_size) try cg.copyTo(dst.plus(span), elems[0]);
                    try cg.copyMem(dst.plus(span), dst, total - span);
                    first = run;
                }
            }
            for (elems[first..], first..) |elem, i| {
                const off = switch (ip.indexToKey(ty)) {
                    .array_type => |a| i * Type.abiSize(ip, a.child),
                    .vector_type => |v| i * Type.abiSize(ip, v.child),
                    else => if (Type.comptimeFieldValue(ip, ty, i) != .none) continue else Type.fieldOffset(ip, ty, i),
                };
                try cg.copyTo(dst.plus(off), elem);
            }
        },
        .union_init => {
            const ty = data.ty_pl.ty;
            const dst = try cg.resultMem(inst, ty) orelse return;
            const sf = ir.extraData(Ir.StructField, data.ty_pl.payload).data;
            const layout = Type.unionLayout(ip, ty);
            try cg.copyTo(dst.plus(layout.payload_offset), sf.operand);
            if (layout.tag_size != 0) {
                try cg.e.movImm(.x, .x9, Type.unionFieldTag(ip, ty, sf.index));
                try cg.storeBytes(dst.plus(layout.tag_offset), .x9, layout.tag_size);
            }
        },
        .get_union_tag => {
            const ty = data.ty_op.ty;
            const layout = Type.unionLayout(ip, cg.typeOf(data.ty_op.operand));
            const src = try cg.memOf(data.ty_op.operand);
            if (cg.passInRegs(ty)) {
                const d = cg.resultReg(inst, .x9);
                try cg.loadMem(d, src.plus(layout.tag_offset), ty);
                return cg.setResult(inst, ty, d);
            }
            const dst = try cg.resultMem(inst, ty) orelse return;
            try cg.copyMem(dst, src.plus(layout.tag_offset), layout.tag_size);
        },
        .set_union_tag => {
            const layout = Type.unionLayout(ip, Type.ptrInfo(ip, cg.typeOf(data.bin_op.lhs)).child);
            if (layout.tag_size == 0) return;
            try cg.load(.x12, data.bin_op.lhs);
            try cg.load(.x9, data.bin_op.rhs);
            try cg.storeBytes(.at(.x12, @intCast(layout.tag_offset)), .x9, layout.tag_size);
        },
        .memcpy, .memmove, .memset => if (cg.memCall(inst)) {
            return cg.callMem(tag, data);
        } else if (tag == .memset) {
            try cg.memset(data);
        } else {
            const elem_size = try cg.memDest(.x13, .x11, data.bin_op.lhs);
            if (elem_size != 1) {
                try cg.e.movImm(.x, .x9, elem_size);
                try cg.e.mul(.x, .x11, .x11, .x9);
            }
            try cg.load(.x14, data.bin_op.rhs);
            try cg.copyBytes(tag == .memmove);
        },
        .clz, .ctz, .popcount, .byte_swap, .bit_reverse => {
            const ty = data.ty_op.ty;
            const src_ty = cg.typeOf(data.ty_op.operand);
            if (cg.isWideInt(src_ty)) return cg.wideBitOp(inst, tag, data);
            const bits = Type.intInfo(ip, src_ty).bits;
            try cg.bitOp(tag, bits, data.ty_op.operand);
            if (tag == .byte_swap or tag == .bit_reverse) try cg.normalize(.x9, ty);
            try cg.setResult(inst, ty, .x9);
        },
        .tag_name => {
            const dst = try cg.resultMem(inst, data.ty_op.ty) orelse return;
            const enum_ty = cg.typeOf(data.ty_op.operand);
            const wide = cg.isWideInt(enum_ty);
            if (!wide) try cg.load(.x9, data.ty_op.operand);
            if (!wide) if (try cg.emit.tagNames(enum_ty)) |t| {
                if (t.first != 0) {
                    try cg.e.movImm(.x, .x10, t.first);
                    try cg.e.addSub(.sub, .x, .x9, .x9, .r(.x10));
                }
                const named = try cg.e.newLabel();
                try cg.e.movImm(.x, .x10, t.len);
                try cg.e.cmp(.x, .x9, .r(.x10));
                try cg.e.bcond(.lo, named);
                const unnamed = try cg.e.newLabel();
                cg.e.bind(unnamed);
                try cg.e.brk(1);
                cg.e.bind(named);
                try cg.e.loadAddr(.x12, t.key, 0);
                try cg.e.addSub(.add, .x, .x10, .x12, .{ .reg = .{ .reg = .x9, .shift = .lsl, .amount = 2 } });
                try cg.e.ldr(.word, .x9, .at(.x10, 0));
                try cg.e.ldr(.word, .x10, .at(.x10, 4));
                try cg.e.addSub(.sub, .x, .x10, .x10, .r(.x9));
                try cg.e.cbz(false, .x, .x10, unnamed);
                try cg.e.addSub(.sub, .x, .x10, .x10, .{ .imm = 1 });
                try cg.e.addSub(.add, .x, .x9, .x9, .r(.x12));
                try cg.storeReg(dst, .x9, 8);
                return cg.storeReg(dst.plus(8), .x10, 8);
            };
            // A compare chain over the tags; each name is a content atom.
            const info = ip.structInfo(enum_ty);
            const done = try cg.e.newLabel();
            for (info.field_names, info.field_defaults) |name, v| {
                const next = try cg.e.newLabel();
                if (wide) {
                    try cg.wideEq(data.ty_op.operand, .fromInterned(v));
                    try cg.e.cbz(true, .x, .x9, next);
                } else {
                    try cg.cmpOperand(.x9, .fromInterned(v));
                    try cg.e.bcond(.ne, next);
                }
                const bytes = ip.stringSlice(name);
                const z = try cg.emit.allocator().alloc(u8, bytes.len + 1);
                @memcpy(z[0..bytes.len], bytes);
                z[bytes.len] = 0;
                try cg.e.loadAddr(.x10, try cg.emit.contentAtom(1, z, &.{}, &.{}), 0);
                try cg.storeReg(dst, .x10, 8);
                try cg.e.movImm(.x, .x10, bytes.len);
                try cg.storeReg(dst.plus(8), .x10, 8);
                try cg.e.b(.{ .label = done });
                cg.e.bind(next);
            }
            try cg.e.brk(1);
            cg.e.bind(done);
        },
        .assembly => cg.assembly(inst, data) catch |err| switch (err) {
            // Reported. The result gets a home, so that the code after it
            // generates and its own statements report their errors too.
            error.CodegenFail => {
                cg.asm_failed = true;
                _ = try cg.resultMem(inst, data.ty_pl.ty);
            },
            else => |e| return e,
        },
    }
}

/// Whether `@memcpy`, `@memmove` or `@memset` `inst` calls `memcpy`,
/// `memmove` or `memset`. `@memmove` does: `copyBytes` goes backward a byte
/// at a time. The others do as upstream's backends do for a length known
/// only at run time (its self-hosted aarch64 backend for every length,
/// LLVM for those it does not expand): a slice destination, of bytes for
/// `memset`, not volatile, outside `@disableIntrinsics()` functions and
/// `-fno-builtin` modules (compiler_rt among them), and only when the
/// program defines the function itself (`Emit.own_mem`, fastmem's): it is
/// the one called. Else the copy stays inline.
fn memCall(cg: *CodeGen, inst: Inst.Index) bool {
    const ip = cg.ip;
    const tag = cg.ir.instructions.items(.tag)[@backingInt(inst)];
    const data = cg.ir.instructions.items(.data)[@backingInt(inst)];
    const dst = Type.ptrInfo(ip, cg.typeOf(data.bin_op.lhs));
    if (tag != .memmove and (dst.flags.size != .slice or !cg.emit.own_mem.has(@tagName(tag)))) return false;
    if (dst.flags.is_volatile) return false;
    switch (tag) {
        .memset => if (Type.abiSize(ip, dst.child) != 1) return false,
        else => if (Type.ptrInfo(ip, cg.typeOf(data.bin_op.rhs)).flags.is_volatile) return false,
    }
    if (cg.ir.disable_intrinsics) return false;
    const func = ip.keyPayload(.func, cg.ir.func);
    return !cg.emit.zcu.fe.module(cg.emit.zcu.file(ip.getNav(func.owner_nav).file).module).no_builtin;
}

/// `@memcpy`, `@memmove` or `@memset` as a call of the C function of that
/// name (`memCall`): destination, source or byte, and length in bytes in
/// x0-x2.
fn callMem(cg: *CodeGen, tag: Inst.Tag, data: Inst.Data) Error!void {
    const elem_size = try cg.memDest(.x0, .x2, data.bin_op.lhs);
    if (elem_size != 1) {
        try cg.e.movImm(.x, .x9, elem_size);
        try cg.e.mul(.x, .x2, .x2, .x9);
    }
    if (tag == .memset) {
        const elem = data.bin_op.rhs;
        if (elem.toInterned()) |v| if (cg.ip.keyTag(v) == .undef) {
            try cg.e.movImm(.x, .x1, 0xaa);
        } else try cg.load(.x1, elem) else try cg.load(.x1, elem);
    } else try cg.load(.x1, data.bin_op.rhs);
    try cg.saveTrace();
    const name = @tagName(tag);
    if (cg.ip.target == .aarch64_macos) {
        // libSystem's, through its slot.
        try cg.callExtern(name);
    } else {
        // A direct call, as upstream's.
        try cg.e.bl(.{ .sym = try cg.emit.useMemFunction(name) });
    }
    try cg.restoreTrace();
}

/// Loads the pointer of `@memcpy`/`@memset` destination `dest` (a slice
/// or `*[N]T`) into `ptr` and its length in elements into `len`, and
/// returns the element size.
fn memDest(cg: *CodeGen, ptr: Reg, len: Reg, dest: Ref) Error!u64 {
    const ip = cg.ip;
    const p = Type.ptrInfo(ip, cg.typeOf(dest));
    if (p.flags.size == .slice) {
        if (cg.pairOf(dest)) |r| {
            try cg.e.mov(.x, ptr, r.lo);
            try cg.e.mov(.x, len, r.hi);
            return Type.abiSize(ip, p.child);
        }
        const m = try cg.memOf(dest);
        try cg.loadMem(ptr, m, .usize_type);
        try cg.loadMem(len, m.plus(8), .usize_type);
        return Type.abiSize(ip, p.child);
    }
    const a = ip.keyPayload(.array_type, p.child);
    try cg.load(ptr, dest);
    try cg.e.movImm(.x, len, a.len);
    return Type.abiSize(ip, a.child);
}

/// Copies x11 bytes from x14 to x13: forward, or for `memmove` backward
/// when the destination is above the source. Uses x9.
fn copyBytes(cg: *CodeGen, memmove: bool) Error!void {
    const e = &cg.e;
    const done = try e.newLabel();
    const forward = try e.newLabel();
    if (memmove) {
        // Backward, a byte at a time, when x14 < x13 < x14 + x11.
        try e.cmp(.x, .x13, .r(.x14));
        try e.bcond(.ls, forward);
        try e.addSub(.add, .x, .x9, .x14, .r(.x11));
        try e.cmp(.x, .x13, .r(.x9));
        try e.bcond(.hs, forward);
        try e.addSub(.add, .x, .x13, .x13, .r(.x11));
        try e.mov(.x, .x14, .x9);
        try e.cbz(false, .x, .x11, done);
        const back = try e.newLabel();
        e.bind(back);
        try e.ldr(.byte, .x9, .{ .base = .x14, .offset = .{ .pre = -1 } });
        try e.str(.byte, .x9, .{ .base = .x13, .offset = .{ .pre = -1 } });
        try e.addSub(.subs, .x, .x11, .x11, .{ .imm = 1 });
        try e.bcond(.ne, back);
        try e.b(.{ .label = done });
    }
    e.bind(forward);
    const tail = try e.newLabel();
    const words = try e.newLabel();
    try e.addSub(.subs, .x, .x11, .x11, .{ .imm = 8 });
    try e.bcond(.lo, tail);
    e.bind(words);
    try e.ldr(.dword, .x9, .{ .base = .x14, .offset = .{ .post = 8 } });
    try e.str(.dword, .x9, .{ .base = .x13, .offset = .{ .post = 8 } });
    try e.addSub(.subs, .x, .x11, .x11, .{ .imm = 8 });
    try e.bcond(.hs, words);
    e.bind(tail);
    try e.addSub(.adds, .x, .x11, .x11, .{ .imm = 8 });
    try e.bcond(.eq, done);
    const bytes = try e.newLabel();
    e.bind(bytes);
    try e.ldr(.byte, .x9, .{ .base = .x14, .offset = .{ .post = 1 } });
    try e.str(.byte, .x9, .{ .base = .x13, .offset = .{ .post = 1 } });
    try e.addSub(.subs, .x, .x11, .x11, .{ .imm = 1 });
    try e.bcond(.ne, bytes);
    e.bind(done);
}

fn memset(cg: *CodeGen, data: Inst.Data) Error!void {
    const ip = cg.ip;
    const elem = data.bin_op.rhs;
    const elem_size = try cg.memDest(.x13, .x11, data.bin_op.lhs);
    const e = &cg.e;
    const done = try e.newLabel();
    if (elem_size == 1) {
        // The byte in every byte of x10, then words and a byte tail.
        try cg.load(.x10, elem);
        try e.uxt(.byte, .x10, .x10);
        try e.movImm(.x, .x9, 0x0101_0101_0101_0101);
        try e.mul(.x, .x10, .x10, .x9);
        const tail = try e.newLabel();
        const words = try e.newLabel();
        try e.addSub(.subs, .x, .x11, .x11, .{ .imm = 8 });
        try e.bcond(.lo, tail);
        e.bind(words);
        try e.str(.dword, .x10, .{ .base = .x13, .offset = .{ .post = 8 } });
        try e.addSub(.subs, .x, .x11, .x11, .{ .imm = 8 });
        try e.bcond(.hs, words);
        e.bind(tail);
        try e.addSub(.adds, .x, .x11, .x11, .{ .imm = 8 });
        try e.bcond(.eq, done);
        const bytes = try e.newLabel();
        e.bind(bytes);
        try e.str(.byte, .x10, .{ .base = .x13, .offset = .{ .post = 1 } });
        try e.addSub(.subs, .x, .x11, .x11, .{ .imm = 1 });
        try e.bcond(.ne, bytes);
        e.bind(done);
        return;
    }
    // An element at a time; the copy uses x9, x10, x16, and x17 (and x11
    // only for 3-byte and larger copies, so the count goes in x14).
    try e.mov(.x, .x14, .x11);
    try e.cbz(false, .x, .x14, done);
    const top = try e.newLabel();
    e.bind(top);
    if (elem.toInterned()) |v| if (ip.keyTag(v) == .undef) {
        try cg.fillMem(.at(.x13, 0), elem_size, 0xaa);
    } else try cg.copyTo(.at(.x13, 0), elem) else try cg.copyTo(.at(.x13, 0), elem);
    try cg.addImm(.x13, .x13, @intCast(elem_size));
    try e.addSub(.subs, .x, .x14, .x14, .{ .imm = 1 });
    try e.bcond(.ne, top);
    e.bind(done);
}

/// The bit operations into x9.
fn bitOp(cg: *CodeGen, tag: Inst.Tag, bits: u16, operand: Ref) Error!void {
    const e = &cg.e;
    // A u0 at run time (`std.mem.writeInt` of no bytes): every result is
    // 0.
    if (bits == 0) return e.movImm(.x, .x9, 0);
    try cg.load(.x9, operand);
    // Only the operand's own bits.
    if (bits < 64) try e.bitfield(.ubfm, .x, .x9, .x9, 0, @intCast(bits - 1));
    switch (tag) {
        .clz => {
            try e.bitOp(.clz, .x, .x9, .x9);
            if (bits < 64) try e.addSub(.sub, .x, .x9, .x9, .{ .imm = 64 - bits });
        },
        .ctz => {
            // A bit above the operand's makes 0 count `bits`.
            if (bits < 64) try e.logic(.orr, .x, .x9, .x9, .{ .imm = @as(u64, 1) << @intCast(bits) });
            try e.bitOp(.rbit, .x, .x9, .x9);
            try e.bitOp(.clz, .x, .x9, .x9);
        },
        .popcount => {
            try e.fmovFromGpr(.f64, .v0, .x, .x9);
            try e.cnt(.v0, .v0);
            try e.addv(.v0, .v0);
            try e.fmovToGpr(.w, .x9, .f32, .v0);
        },
        .byte_swap => if (bits > 8) {
            try e.bitOp(.rev, .x, .x9, .x9);
            if (bits < 64) try e.shiftImm(.lsr, .x, .x9, .x9, @intCast(64 - bits));
        },
        .bit_reverse => {
            try e.bitOp(.rbit, .x, .x9, .x9);
            if (bits < 64) try e.shiftImm(.lsr, .x, .x9, .x9, @intCast(64 - bits));
        },
        else => unreachable,
    }
}

/// A condition as a bool.
pub fn genCond(cg: *CodeGen, inst: Inst.Index) Error!void {
    if (cg.fate(inst) == .fused) return;
    const cond = try cg.condFlags(inst);
    const d = cg.resultReg(inst, .x9);
    try cg.e.cset(.x, d, cond);
    try cg.setResult(inst, .bool_type, d);
}

/// Sets the flags for condition `inst` (a compare, `is_non_err`, or
/// `is_non_null`) and returns the condition code that holds when it
/// is true.
fn condFlags(cg: *CodeGen, inst: Inst.Index) Error!Cond {
    const ip = cg.ip;
    const tag = cg.ir.instructions.items(.tag)[@backingInt(inst)];
    const data = cg.ir.instructions.items(.data)[@backingInt(inst)];
    switch (tag) {
        .reduce => return vector.condFlags(cg, inst),
        .cmp_lt, .cmp_lte, .cmp_eq, .cmp_gte, .cmp_gt, .cmp_neq => {
            if (data.bin_op.lhs.toIndex()) |bit| if (cg.fate(bit) == .fused) {
                // An overflow bit left in the flags.
                return if (Ssa.ovfBitCmp(cg.ir, ip, inst, @backingInt(bit)).?) cg.ovf_cc else cg.ovf_cc.negate();
            };
            if (int128.is128(ip, cg.typeOf(data.bin_op.lhs))) return int128.cmpFlags(cg, tag, data.bin_op.lhs, data.bin_op.rhs);
            const s = cg.signed(cg.typeOf(data.bin_op.lhs));
            try cg.cmpOperand(try cg.use(data.bin_op.lhs, .x9), data.bin_op.rhs);
            return switch (tag) {
                .cmp_lt => if (s) .lt else .lo,
                .cmp_lte => if (s) .le else .ls,
                .cmp_eq => .eq,
                .cmp_gte => if (s) .ge else .hs,
                .cmp_gt => if (s) .gt else .hi,
                .cmp_neq => .ne,
                else => unreachable,
            };
        },
        .cmp_lt_errors_len => {
            // The count of codes is a link-time value; a code is below it
            // plus one.
            try cg.load(.x9, data.un_op);
            try cg.e.movWideValue(.movz, .x, .x10, Emit.errors_len, 0);
            try cg.e.cmp(.x, .x9, .{ .reg = .{ .reg = .x10 } });
            return .ls;
        },
        .is_non_err => {
            if (cg.pairOf(data.un_op)) |p| {
                // The error code is the low 16 bits.
                try cg.e.tst(.w, p.lo, .{ .imm = 0xffff });
                return .eq;
            }
            const layout = Type.errorUnionLayout(ip, cg.typeOf(data.un_op));
            try cg.loadMem(.x9, (try cg.memOf(data.un_op)).plus(layout.err_offset), .u16_type);
            try cg.e.cmp(.x, .x9, .{ .imm = 0 });
            return .eq;
        },
        .is_non_null => {
            const opt_ty = cg.typeOf(data.un_op);
            const child = Type.childType(ip, opt_ty);
            if (Type.optionalReprIsPtr(ip, child)) {
                try cg.load(.x9, data.un_op);
            } else if (cg.pairOf(data.un_op)) |p| {
                // An optional slice: a null `ptr`.
                try cg.e.cmp(.x, p.lo, .{ .imm = 0 });
                return .ne;
            } else if (Type.optionalReprIsPayload(ip, child)) {
                // A slice's `ptr` or an error code; zero is null.
                try cg.loadMem(.x9, try cg.memOf(data.un_op), if (Type.isSlice(ip, child)) .usize_type else .u16_type);
            } else {
                try cg.loadMem(.x9, (try cg.memOf(data.un_op)).plus(Type.optionalFlagOffset(ip, opt_ty)), .u8_type);
            }
            try cg.e.cmp(.x, .x9, .{ .imm = 0 });
            return .ne;
        },
        else => unreachable,
    }
}

/// Computes `lhs op rhs` on 64-bit extended operands into `d`, normalized
/// to `ty`, writing `d` after reading both. Uses x9, x10, x11, x13, and
/// x14; `d` is x9 or none of those.
fn binOp(cg: *CodeGen, tag: Inst.Tag, ty: Index, lhs: Ref, rhs: Ref, d: Reg) Error!void {
    const e = &cg.e;
    const s = cg.signed(ty);
    const a = try cg.use(lhs, .x9);
    // Immediate forms of the operations that have them.
    const imm: ?u64 = switch (try cg.locOf(rhs)) {
        .imm => |v| v,
        else => null,
    };
    switch (tag) {
        .add_wrap, .sub_wrap => if (imm) |v| if (v < 4096) {
            try e.addSub(if (tag == .add_wrap) .add else .sub, .x, d, a, .{ .imm = @intCast(v) });
            return cg.normalize(d, ty);
        },
        .bit_and, .bit_or, .xor => if (imm) |v| if (Encoder.bitmaskImm(.x, v) != null) {
            return e.logic(switch (tag) {
                .bit_and => .@"and",
                .bit_or => .orr,
                else => .eor,
            }, .x, d, a, .{ .imm = v });
        },
        .shl, .shr => if (imm) |v| {
            try e.shiftImm(if (tag == .shl) .lsl else if (s) .asr else .lsr, .x, d, a, @intCast(v & 63));
            return cg.normalize(d, ty);
        },
        // The results are at most the dividend: they stay normalized.
        .div_trunc, .div_floor, .div_ceil, .rem, .mod => if (imm) |v| {
            const bits = Type.intInfo(cg.ip, ty).bits;
            if (!s and v != 0) return cg.divConst(tag, a, v, bits, d);
            if (s and @as(i64, @bitCast(v)) >= 1 and tag != .div_ceil) return cg.divConstSigned(tag, a, v, bits, d);
        },
        else => {},
    }
    const b = try cg.use(rhs, .x10);
    switch (tag) {
        .add_wrap => try e.addSub(.add, .x, d, a, .r(b)),
        .sub_wrap => try e.addSub(.sub, .x, d, a, .r(b)),
        .mul_wrap => try e.mul(.x, d, a, b),
        .bit_and => return e.logic(.@"and", .x, d, a, .r(b)),
        .bit_or => return e.logic(.orr, .x, d, a, .r(b)),
        .xor => return e.logic(.eor, .x, d, a, .r(b)),
        .shl => try e.shiftReg(.lsl, .x, d, a, b),
        .shr => try e.shiftReg(if (s) .asr else .lsr, .x, d, a, b),
        .div_trunc, .div_floor, .div_ceil, .rem, .mod => try cg.divide(tag, s, a, b, d),
        else => unreachable,
    }
    try cg.normalize(d, ty);
}

/// `d = a op b` for division `tag` of 64-bit extended registers, signed
/// or not by `s`, writing `d` after reading both. Uses x11, x13, and x14.
fn divide(cg: *CodeGen, tag: Inst.Tag, s: bool, a: Reg, b: Reg, d: Reg) Error!void {
    const e = &cg.e;
    // x11 = quotient, x13 = remainder. Safety checks before this
    // rule out division by zero and minInt / -1.
    try e.div(s, .x, .x11, a, b);
    try e.mulAdd(.msub, .x, .x13, .x11, b, a);
    if (s and (tag == .div_floor or tag == .mod)) {
        // Adjust when the remainder is non-zero and its sign
        // differs from the divisor's.
        const done = try e.newLabel();
        try e.cbz(false, .x, .x13, done);
        try e.logic(.eor, .x, .x14, .x13, .r(b));
        try e.tbz(false, .x14, 63, done);
        if (tag == .div_floor) {
            try e.addSub(.sub, .x, .x11, .x11, .{ .imm = 1 });
        } else {
            try e.addSub(.add, .x, .x13, .x13, .r(b));
        }
        e.bind(done);
    }
    if (tag == .div_ceil) {
        // Round up when the remainder is non-zero and the exact
        // quotient is positive (dividend and divisor signs agree).
        const done = try e.newLabel();
        try e.cbz(false, .x, .x13, done);
        if (s) {
            try e.logic(.eor, .x, .x14, .x13, .r(b));
            try e.tbz(true, .x14, 63, done);
        }
        try e.addSub(.add, .x, .x11, .x11, .{ .imm = 1 });
        e.bind(done);
    }
    try e.mov(.x, d, if (tag == .rem or tag == .mod) .x13 else .x11);
}

/// x11 = `x / c` for the `bits`-bit unsigned value in `x` and constant `c`
/// (not zero) without a divide: a shift for a power of two, a compare when
/// the quotient is 0 or 1, else a multiply by `Ssa.divMagic`'s number.
/// Uses x10.
fn udivConst(cg: *CodeGen, x: Reg, c: u64, bits: u16) Error!void {
    const e = &cg.e;
    if (std.math.isPowerOfTwo(c)) {
        const k: u6 = @intCast(@ctz(c));
        if (k == 0) return e.mov(.x, .x11, x);
        return e.shiftImm(.lsr, .x, .x11, x, k);
    }
    if (c > @as(u64, 1) << @intCast(bits - 1)) {
        try e.movImm(.x, .x10, c);
        try e.cmp(.x, x, .r(.x10));
        return e.csel(.csinc, .x, .x11, .zr, .zr, .lo);
    }
    const magic = Ssa.divMagic(c, bits);
    try e.movImm(.x, .x10, @truncate(magic.m));
    try e.mulHigh(false, .x11, x, .x10);
    if (magic.m >> 64 == 0) {
        if (magic.p > 64) try e.shiftImm(.lsr, .x, .x11, .x11, @intCast(magic.p - 64));
        return;
    }
    try e.addSub(.sub, .x, .x10, x, .r(.x11));
    try e.addSub(.add, .x, .x11, .x11, .{ .reg = .{ .reg = .x10, .shift = .lsr, .amount = 1 } });
    if (magic.p > 65) try e.shiftImm(.lsr, .x, .x11, .x11, @intCast(magic.p - 65));
}

/// `d = a op c` for unsigned division `tag` of the `bits`-bit value in `a`
/// by constant `c` (not zero), writing `d` last. Uses x10, x11, and x13.
fn divConst(cg: *CodeGen, tag: Inst.Tag, a: Reg, c: u64, bits: u16, d: Reg) Error!void {
    const e = &cg.e;
    const want_q = tag == .div_trunc or tag == .div_floor;
    if (!want_q and tag != .div_ceil and std.math.isPowerOfTwo(c)) {
        if (c == 1) return e.movImm(.x, d, 0);
        return e.logic(.@"and", .x, d, a, .{ .imm = c - 1 });
    }
    try cg.udivConst(a, c, bits);
    if (want_q) return e.mov(.x, d, .x11);
    try e.movImm(.x, .x10, c);
    if (tag != .div_ceil) return e.mulAdd(.msub, .x, d, .x11, .x10, a);
    // Up by one when the remainder is not zero.
    try e.mulAdd(.msub, .x, .x13, .x11, .x10, a);
    try e.cmp(.x, .x13, .{ .imm = 0 });
    try e.csel(.csinc, .x, d, .x11, .x11, .eq);
}

/// `d = a op c` for signed division `tag` (not ceil) of the `bits`-bit
/// value in `a`, extended to 64 bits, by positive constant `c`, through
/// `udivConst` on a non-negative value: with `s = a >> 63`, floor's
/// quotient is `((a ^ s) / c) ^ s`, and trunc's is `((|a| / c) ^ s) - s`;
/// the remainder is `a - q * c`. Writes `d` last. Uses x10, x11, x13, and
/// x14.
fn divConstSigned(cg: *CodeGen, tag: Inst.Tag, a: Reg, c: u64, bits: u16, d: Reg) Error!void {
    const e = &cg.e;
    const floor = tag == .div_floor or tag == .mod;
    if (floor and std.math.isPowerOfTwo(c)) {
        // Two's complement shifts and masks round toward minus infinity.
        if (c == 1) return if (tag == .mod) e.movImm(.x, d, 0) else e.mov(.x, d, a);
        if (tag == .mod) return e.logic(.@"and", .x, d, a, .{ .imm = c - 1 });
        return e.shiftImm(.asr, .x, d, a, @intCast(@ctz(c)));
    }
    try e.shiftImm(.asr, .x, .x14, a, 63);
    try e.logic(.eor, .x, .x13, a, .r(.x14));
    if (!floor) try e.addSub(.sub, .x, .x13, .x13, .r(.x14));
    // `a ^ s` has `bits - 1` bits; `|a|` has `bits` (|minInt|).
    try cg.udivConst(.x13, c, if (floor) bits - 1 else bits);
    try e.logic(.eor, .x, .x11, .x11, .r(.x14));
    if (!floor) try e.addSub(.sub, .x, .x11, .x11, .r(.x14));
    if (tag == .div_trunc or tag == .div_floor) return e.mov(.x, d, .x11);
    try e.movImm(.x, .x10, c);
    try e.mulAdd(.msub, .x, d, .x11, .x10, a);
}

/// `{ T, u1 }` results: the wrapped value and whether it overflowed `T`.
/// A `pair` writes its fields' homes instead of the tuple, and a fused bit
/// stays in the flags for the branch (`ovf_cc`).
fn overflowOp(cg: *CodeGen, inst: Inst.Index, tag: Inst.Tag, data: Inst.Data) Error!void {
    const ip = cg.ip;
    const e = &cg.e;
    const bin = cg.ir.extraData(Ir.Bin, data.ty_pl.payload).data;
    const tuple_ty = data.ty_pl.ty;
    const ty = cg.typeOf(bin.lhs);
    if (int128.isOverflow(cg, inst)) return int128.overflow(cg, inst, tag, data);
    if (cg.isWideInt(ty)) {
        try cg.genWide(inst, tag, data);
        if (cg.fate(inst) == .pair) try cg.wideFields(inst, ty, tuple_ty);
        return;
    }
    const pair = cg.fate(inst) == .pair;
    const dst = if (pair) undefined else try cg.resultMem(inst, tuple_ty) orelse return;
    const fields = if (pair) cg.ssa.pairs.get(@backingInt(inst)).? else .{ Ssa.no_tie, Ssa.no_tie };
    const in_flags = fields[1] != Ssa.no_tie and cg.fate(@fromBackingInt(fields[1])) == .fused;
    const info = Type.intInfo(ip, ty);
    const s = info.signedness == .signed;
    const a = try cg.use(bin.lhs, .x9);
    const b = try cg.use(bin.rhs, .x10);
    // The condition under which the flags say it overflowed, or null when
    // x11 holds the bit.
    const cc: ?Cond = switch (tag) {
        .add_with_overflow, .sub_with_overflow => cc: {
            const add = tag == .add_with_overflow;
            if (info.bits == 32 or info.bits == 64) {
                // The flags of the operation at the type's width; the
                // extension after it keeps them.
                try e.addSub(if (add) .adds else .subs, if (info.bits == 64) .x else .w, .x9, a, .r(b));
                if (info.bits == 32 and s) try e.sxt(.word, .x, .x9, .x9);
                break :cc if (s) .vs else if (add) .hs else .lo;
            }
            try e.addSub(if (add) .add else .sub, .x, .x9, a, .r(b));
            break :cc try cg.truncCheck(ty);
        },
        .mul_with_overflow => if (info.bits <= 32) cc: {
            // The product of extended operands is exact in 64 bits.
            try e.mul(.x, .x9, a, b);
            break :cc try cg.truncCheck(ty);
        } else cc: {
            // The high half must extend the low one.
            try e.mulHigh(s, .x11, a, b);
            try e.mul(.x, .x9, a, b);
            if (s) {
                try e.cmp(.x, .x11, .{ .reg = .{ .reg = .x9, .shift = .asr, .amount = 63 } });
            } else {
                try e.cmp(.x, .x11, .{ .imm = 0 });
            }
            if (info.bits == 64) break :cc .ne;
            try e.cset(.x, .x14, .ne);
            try e.cset(.x, .x11, try cg.truncCheck(ty));
            try e.logic(.orr, .x, .x11, .x11, .r(.x14));
            break :cc null;
        },
        else => unreachable,
    };
    if (cc) |c| {
        if (in_flags) cg.ovf_cc = c else try e.cset(.x, .x11, c);
    } else assert(!in_flags);
    // Only stores from here on, which keep the flags.
    if (pair) {
        if (fields[0] != Ssa.no_tie) try cg.setResult(@fromBackingInt(fields[0]), ty, .x9);
        if (fields[1] != Ssa.no_tie and !in_flags) try cg.setResult(@fromBackingInt(fields[1]), .u1_type, .x11);
        return;
    }
    try cg.storeReg(dst, .x9, Type.abiSize(ip, ty));
    try cg.storeReg(dst.plus(Type.fieldOffset(ip, tuple_ty, 1)), .x11, 1);
}

/// Writes the fields of overflow result `inst` (`pair`), which `genWide`
/// computed into its slot, to their homes: a 128-bit `@mulWithOverflow`,
/// whose bit is never left in the flags (`ovfFlagsOnly`).
fn wideFields(cg: *CodeGen, inst: Inst.Index, ty: Index, tuple_ty: Index) Error!void {
    const m = cg.homes[@backingInt(inst)].slot;
    const fields = cg.ssa.pairs.get(@backingInt(inst)).?;
    if (fields[0] != Ssa.no_tie) {
        const v: Inst.Index = @fromBackingInt(fields[0]);
        if (cg.pairOf(v.toRef())) |d| try cg.loadRegsMem(d, m) else if (try cg.resultMem(v, ty)) |dst| try cg.copyMem(dst, m, Type.abiSize(cg.ip, ty));
    }
    if (fields[1] != Ssa.no_tie) {
        try cg.loadMem(.x9, m.plus(Type.fieldOffset(cg.ip, tuple_ty, 1)), .u1_type);
        try cg.setResult(@fromBackingInt(fields[1]), .u1_type, .x9);
    }
}

/// Normalizes x9 to `ty` and compares it with its value before: `ne` if
/// that changed it. Uses x13.
fn truncCheck(cg: *CodeGen, ty: Index) Error!Cond {
    try cg.e.mov(.x, .x13, .x9);
    try cg.normalize(.x9, ty);
    try cg.e.cmp(.x, .x9, .r(.x13));
    return .ne;
}

/// `@atomicRmw` with the LSE instructions, acquire-release, or a cas loop
/// for nand. Floats only exchange (`Sema.atomicRmwLoop`). The old value goes
/// to x9.
fn atomicRmw(cg: *CodeGen, inst: Inst.Index, data: Inst.Data) Error!void {
    const ip = cg.ip;
    const e = &cg.e;
    const x = cg.ir.extraData(Ir.AtomicRmw, data.ty_pl.payload).data;
    const ty = data.ty_pl.ty;
    const bytes = Type.abiSize(ip, ty);
    if (bytes == 16) return cg.atomicRmw16(inst, ty, x);
    if (!cg.passInRegs(ty)) return cg.fail("atomic read-modify-write of {d} bytes", .{bytes});
    const size = sizeOf(bytes);
    const is_signed = Type.isInt(ip, ty) and Type.intInfo(ip, ty).signedness == .signed;
    try cg.load(.x12, x.ptr);
    try cg.load(.x10, x.operand);
    if (x.operation() == .Nand) {
        // A cas loop computing the new value in x11 from the old in x9.
        try e.ldr(size, .x9, .at(.x12, 0));
        const top = try e.newLabel();
        e.bind(top);
        try e.logic(.@"and", .x, .x11, .x9, .r(.x10));
        try e.mvn(.x, .x11, .x11);
        try e.mov(.x, .x13, .x9);
        try cg.atomicCas(size, .x9, .x11, .x12);
        try e.cmp(if (bytes == 8) .x else .w, .x9, .r(.x13));
        try e.bcond(.ne, top);
    } else switch (x.operation()) {
        .Xchg => try cg.atomicOp(.swp, size, .x10, .x9, .x12),
        .Add => try cg.atomicOp(.add, size, .x10, .x9, .x12),
        .Sub => {
            try e.addSub(.sub, .x, .x10, .zr, .r(.x10));
            try cg.atomicOp(.add, size, .x10, .x9, .x12);
        },
        .And => {
            try e.mvn(.x, .x10, .x10);
            try cg.atomicOp(.clr, size, .x10, .x9, .x12);
        },
        .Or => try cg.atomicOp(.set, size, .x10, .x9, .x12),
        .Xor => try cg.atomicOp(.eor, size, .x10, .x9, .x12),
        .Max => try cg.atomicOp(if (is_signed) .smax else .umax, size, .x10, .x9, .x12),
        .Min => try cg.atomicOp(if (is_signed) .smin else .umin, size, .x10, .x9, .x12),
        .Nand => unreachable,
    }
    try cg.setResult(inst, ty, .x9);
}

// 16-byte atomics (u128, f128, packed structs backed by u128) work on
// register pairs, as LLVM lowers them for Apple Silicon: FEAT_LSE2 makes an
// aligned `ldp` or `stp` single-copy atomic, with `dmb ish` for sequential
// consistency, and `caspal` (whose pairs start at even registers) does the
// rest. A CPU without them (aarch64-linux's ARMv8.0 baseline) gets LLVM's
// `ldaxp`/`stlxp` loops instead, where a pair load is atomic only once
// the store-exclusive after it succeeds.

/// Whether an aligned `ldp` or `stp` is single-copy atomic (FEAT_LSE2).
fn hasLse2(cg: *const CodeGen) bool {
    return cg.emit.zcu.cpu.has(.aarch64, .lse2);
}

/// Stores x10:x11 back to [x12] with `stlxp`, repeating from `top` (whose
/// `ldaxp` reloads them) until it succeeds. Uses x7.
fn storePairExclusive(cg: *CodeGen, lo: Reg, hi: Reg, top: Encoder.Label) Error!void {
    try cg.e.stlxp(.x7, lo, hi, .x12);
    try cg.e.cbz(true, .w, .x7, top);
}

/// `ldp`, `stp` and `caspal` need 16-byte alignment, which f80 and f128
/// lack under LLVM's layout (upstream's LLVM build fails to compile their
/// atomics on aarch64-macos too).
fn atomic16Aligned(cg: *CodeGen, ty: Index) Error!void {
    if (Type.abiAlignment(cg.ip, ty) < 16) return cg.fail("atomic operation on '{f}', which is aligned to fewer than 16 bytes", .{cg.fmtType(ty)});
}

fn atomicLoad16(cg: *CodeGen, inst: Inst.Index, ty: Index, ptr: Ref) Error!void {
    try cg.atomic16Aligned(ty);
    try cg.load(.x12, ptr);
    if (cg.hasLse2()) {
        try cg.e.ldp(.dword, .x10, .x11, .at(.x12, 0));
        try cg.e.dmb(.ish);
    } else {
        const top = try cg.e.newLabel();
        cg.e.bind(top);
        try cg.e.ldaxp(.x10, .x11, .x12);
        try cg.storePairExclusive(.x10, .x11, top);
    }
    const dst = try cg.resultMem(inst, ty) orelse return;
    try cg.storePair16(dst, .x10, .x11);
}

fn atomicStore16(cg: *CodeGen, ptr: Ref, operand: Ref) Error!void {
    try cg.atomic16Aligned(cg.typeOf(operand));
    const v = try cg.pairVal(operand);
    try cg.load(.x12, ptr);
    try cg.loadPair(.x10, .x11, v);
    if (!cg.hasLse2()) {
        const top = try cg.e.newLabel();
        cg.e.bind(top);
        try cg.e.ldaxp(.x4, .x5, .x12);
        return cg.storePairExclusive(.x10, .x11, top);
    }
    try cg.e.dmb(.ish);
    try cg.e.stp(.dword, .x10, .x11, .at(.x12, 0));
    try cg.e.dmb(.ish);
}

/// `ref`'s value in memory, which `loadPair` then loads with x16 alone.
fn pairVal(cg: *CodeGen, ref: Ref) Error!Val {
    const v = try cg.valOf(ref);
    return memVal(v.ty, try cg.valMem(v));
}

fn storePair16(cg: *CodeGen, dst: Mem, lo: Reg, hi: Reg) Error!void {
    try cg.storeReg(dst, lo, 8);
    try cg.storeReg(dst.plus(8), hi, 8);
}

/// `caspal` of x10:x11 (the expected value, then the old one) and x2:x3
/// (the new value) at [x12]; sets `ne` if it failed. Uses x4-x7.
/// Without LSE, an exclusive loop that stores the old value back when it
/// differs, as LLVM's, so the old value read is atomic.
fn casPair(cg: *CodeGen) Error!void {
    const e = &cg.e;
    try e.mov(.x, .x4, .x10);
    try e.mov(.x, .x5, .x11);
    if (!cg.hasLse()) {
        const top = try e.newLabel();
        const differ = try e.newLabel();
        const done = try e.newLabel();
        e.bind(top);
        try e.ldaxp(.x10, .x11, .x12);
        try e.logic(.eor, .x, .x6, .x10, .r(.x4));
        try e.logic(.eor, .x, .x7, .x11, .r(.x5));
        try e.logic(.orr, .x, .x6, .x6, .r(.x7));
        try e.cbz(true, .x, .x6, differ);
        try cg.storePairExclusive(.x2, .x3, top);
        try e.b(.{ .label = done });
        e.bind(differ);
        try cg.storePairExclusive(.x10, .x11, top);
        e.bind(done);
        return e.cmp(.x, .x6, .{ .imm = 0 });
    }
    try e.casp(.dword, .acq_rel, .x10, .x2, .x12);
    try e.logic(.eor, .x, .x6, .x10, .r(.x4));
    try e.logic(.eor, .x, .x7, .x11, .r(.x5));
    try e.logic(.orr, .x, .x6, .x6, .r(.x7));
    try e.cmp(.x, .x6, .{ .imm = 0 });
}

fn cmpxchg16(cg: *CodeGen, inst: Inst.Index, ty: Index, x: Ir.Cmpxchg) Error!void {
    try cg.atomic16Aligned(cg.typeOf(x.expected));
    const expected = try cg.pairVal(x.expected);
    const new = try cg.pairVal(x.new);
    try cg.load(.x12, x.ptr);
    try cg.loadPair(.x10, .x11, expected);
    try cg.loadPair(.x2, .x3, new);
    try cg.casPair();
    const dst = try cg.resultMem(inst, ty) orelse return;
    try cg.e.cset(.x, .x13, .ne);
    try cg.storeReg(dst.plus(Type.optionalFlagOffset(cg.ip, ty)), .x13, 1);
    try cg.storePair16(dst, .x10, .x11);
}

/// A `caspal` loop computing the new value in x2:x3 from the old in
/// x10:x11 and the operand in x8:x9.
fn atomicRmw16(cg: *CodeGen, inst: Inst.Index, ty: Index, x: Ir.AtomicRmw) Error!void {
    const e = &cg.e;
    try cg.atomic16Aligned(ty);
    const op = x.operation();
    const operand = try cg.pairVal(x.operand);
    try cg.load(.x12, x.ptr);
    try cg.loadPair(.x8, .x9, operand);
    try e.ldp(.dword, .x10, .x11, .at(.x12, 0));
    const top = try e.newLabel();
    e.bind(top);
    switch (op) {
        .Xchg => {
            try e.mov(.x, .x2, .x8);
            try e.mov(.x, .x3, .x9);
        },
        .Add => {
            try e.addSub(.adds, .x, .x2, .x10, .r(.x8));
            try e.carry(.adc, .x, .x3, .x11, .x9);
        },
        .Sub => {
            try e.addSub(.subs, .x, .x2, .x10, .r(.x8));
            try e.carry(.sbc, .x, .x3, .x11, .x9);
        },
        .And, .Nand, .Or, .Xor => {
            const l: Encoder.LogicOp = switch (op) {
                .Or => .orr,
                .Xor => .eor,
                else => .@"and",
            };
            try e.logic(l, .x, .x2, .x10, .r(.x8));
            try e.logic(l, .x, .x3, .x11, .r(.x9));
            if (op == .Nand) {
                try e.mvn(.x, .x2, .x2);
                try e.mvn(.x, .x3, .x3);
            }
        },
        .Max, .Min => {
            // Flags of old - operand; the old value stays where it wins.
            try e.cmp(.x, .x10, .r(.x8));
            try e.carry(.sbcs, .x, .zr, .x11, .x9);
            const keep: Cond = if (op == .Max) (if (cg.signed(ty)) .ge else .hs) else (if (cg.signed(ty)) .lt else .lo);
            try e.csel(.csel, .x, .x2, .x10, .x8, keep);
            try e.csel(.csel, .x, .x3, .x11, .x9, keep);
        },
    }
    try cg.casPair();
    try e.bcond(.ne, top);
    const dst = try cg.resultMem(inst, ty) orelse return;
    try cg.storePair16(dst, .x10, .x11);
}

/// Whether the CPU has the ARMv8.1 atomics (LSE). aarch64-linux's
/// baseline, ARMv8.0, does not: its atomics are exclusive load and
/// store loops, as upstream's LLVM backend emits for it.
fn hasLse(cg: *const CodeGen) bool {
    return cg.emit.zcu.cpu.has(.aarch64, .lse);
}

/// `cas` acquire-release: compares the `size` bytes at `[base]` with
/// `expected`, zero-extended, stores `new` if they are equal, and leaves
/// the old value in `expected`. Without LSE, a loop that uses x14 and x17.
fn atomicCas(cg: *CodeGen, size: Size, expected: Reg, new: Reg, base: Reg) Error!void {
    const e = &cg.e;
    if (cg.hasLse()) return e.cas(size, .acq_rel, expected, new, base);
    const width: Encoder.Width = if (size == .dword) .x else .w;
    const top = try e.newLabel();
    const done = try e.newLabel();
    try e.mov(.x, .x14, expected);
    e.bind(top);
    try e.ldaxr(size, expected, base);
    try e.cmp(width, expected, .r(.x14));
    try e.bcond(.ne, done);
    try e.stlxr(size, .x17, new, base);
    try e.cbz(true, .w, .x17, top);
    e.bind(done);
}

/// The LSE read-modify-write `op` acquire-release (`Encoder.atomic`):
/// `dst` gets the old `size` bytes at `[base]`, zero-extended, and memory
/// gets `old op src`, where `src` is extended as its type loads. Without
/// LSE, a loop that uses x11, x13, and x17.
fn atomicOp(cg: *CodeGen, op: Encoder.AtomicOp, size: Size, src: Reg, dst: Reg, base: Reg) Error!void {
    const e = &cg.e;
    if (cg.hasLse()) return e.atomic(op, size, .acq_rel, src, dst, base);
    assert(dst != .x11);
    assert(dst != .x13);
    assert(src != .x11);
    assert(src != .x13);
    const width: Encoder.Width = if (size == .dword) .x else .w;
    const top = try e.newLabel();
    e.bind(top);
    try e.ldaxr(size, dst, base);
    switch (op) {
        .swp => try e.mov(.x, .x11, src),
        .add => try e.addSub(.add, .x, .x11, dst, .r(src)),
        .clr => try e.logic(.bic, .x, .x11, dst, .r(src)),
        .eor => try e.logic(.eor, .x, .x11, dst, .r(src)),
        .set => try e.logic(.orr, .x, .x11, dst, .r(src)),
        .smax, .smin, .umax, .umin => {
            const is_signed = op == .smax or op == .smin;
            // The old value is zero-extended and `src` sign-extended: a
            // signed byte or halfword compares sign-extended.
            if (is_signed and (size == .byte or size == .half)) {
                try e.sxt(size, .x, .x13, dst);
                try e.cmp(.x, .x13, .r(src));
            } else try e.cmp(width, dst, .r(src));
            const keep_old: Cond = switch (op) {
                .smax => .gt,
                .smin => .lt,
                .umax => .hi,
                .umin => .lo,
                else => unreachable,
            };
            try e.csel(.csel, .x, .x11, dst, src, keep_old);
        },
    }
    try e.stlxr(size, .x17, .x11, base);
    try e.cbz(true, .w, .x17, top);
}

fn ret(cg: *CodeGen, operand: Ref) Error!void {
    const ty = cg.fn_ty.return_type;
    if (isC(cg.fn_ty.cc)) {
        try cg.cRet(operand);
    } else switch (cg.autoClass(ty)) {
        .none => {},
        .gpr => try cg.loadGpr(.x0, operand),
        .gpr_pair => try cg.loadPair(.x0, .x1, try cg.valOf(operand)),
        .fpr => try cg.loadFp(.v0, try cg.valOf(operand)),
        .memory => {
            // Already there (`elide.planRetCalls`).
            if (operand.toIndex()) |v| if (cg.homes[@backingInt(v)] == .result) return cg.epilogue();
            // Built there (`elide.planDeferred`).
            if (operand.toIndex()) |v| if (cg.in_place.count() != 0 and cg.in_place.get(@backingInt(v)) == .none) return cg.epilogue();
            try cg.loadMem(.x11, cg.ret_ptr_slot.?, .usize_type);
            try cg.copyTo(.at(.x11, 0), operand);
        },
    }
    try cg.epilogue();
}

fn cRet(cg: *CodeGen, operand: Ref) Error!void {
    const ty = cg.fn_ty.return_type;
    switch (cg.cRetClass(ty)) {
        .none => {},
        .int => try cg.loadGpr(.x0, operand),
        .int_pair => try cg.loadPair(.x0, .x1, try cg.valOf(operand)),
        .fpr => {
            const v = try cg.valOf(operand);
            if (v.loc == .mem and cg.inVec(ty)) try vector.loadMem(cg, .v0, v.loc.mem, @intCast(Type.abiSize(cg.ip, ty))) else try cg.loadFp(.v0, v);
        },
        .fpr_run => {
            const h = cg.cHfa(ty).?;
            try cg.loadFpRun(try cg.valMem(try cg.valOf(operand)), 0, h.n, h.size);
        },
        .lanes, .gpr_run => try cg.loadElems(try cg.valMem(try cg.valOf(operand)), ty),
        .indirect => {
            try cg.loadMem(.x11, cg.ret_ptr_slot.?, .usize_type);
            try cg.copyTo(.at(.x11, 0), operand);
        },
        .bool_split => unreachable, // arguments only
    }
}

/// Calls panic handler `target` through a chain of stubs,
/// one per call the backend inlined that is open here, so that the stack
/// trace shows the frames those calls would have had (docs/slop/architecture.md,
/// "Synthetic panic frames"), as the x86_64 backend does: the `bl` itself
/// is at the outermost such call's site, in its caller, and the stubs
/// after the blocks (`emitStubs`) are at each next site inward, the last
/// at the check. Without such calls open, or past the stubs' room, calls
/// `target`.
fn panicThroughStubs(cg: *CodeGen, target: SymbolKey) Error!void {
    const open = cg.dbg_open.items;
    var first: ?usize = null;
    var depth: u32 = 0;
    for (open, 0..) |o, i| if (o.backend) {
        if (first == null) first = i;
        depth += 1;
    };
    // `Atom.Unwind.epilogue` counts the stubs and probes in 16 bits.
    if (first == null or cg.stub_bytes + stub_size * depth > 0xfe00) return cg.e.bl(.{ .sym = target });
    cg.stub_bytes += stub_size * depth;
    const b = first.?;
    const label = try cg.e.newLabel();
    try cg.stub_chains.append(cg.gpa, .{ .label = label, .target = target, .open_start = @intCast(cg.stub_open.items.len), .open_len = @intCast(open.len), .line = cg.dbg_line, .column = cg.dbg_column });
    try cg.stub_open.appendSlice(cg.gpa, open);
    // The call is the outermost inlined call's caller's: the inlined calls
    // from there in end before it. No code that runs follows it.
    const pc: u32 = @intCast(cg.e.code.items.len);
    for (open[b..]) |o| cg.dbg_inlines.items[o.index].high = pc;
    const site = cg.dbg_inlines.items[open[b].index];
    if (b != 0) {
        try cg.e.switchLines(cg.dbg_inlines.items[open[b - 1].index].file, open[b - 1].index + 1);
    } else try cg.e.switchLines(0, 0);
    cg.dbg_open.shrinkRetainingCapacity(b);
    cg.dbg_line = site.call_line;
    cg.dbg_column = site.call_column;
    try cg.e.line(site.call_line, site.call_column);
    try cg.e.bl(.{ .label = label });
    if (cg.in_cold) return;
    // In the entry block, the one that is not cold: code that never runs
    // may follow, in the same inlined calls.
    try common.reopenInlines(cg, cg.stub_open.items[cg.stub_open.items.len - (open.len - b) ..]);
}

/// The bytes of a stub: `stp x29, x30, [sp, #-16]!; mov x29, sp; bl`.
const stub_size = 12;

/// The stubs of the panic calls `panicThroughStubs` made, after the
/// blocks. Each makes a frame record, as a prologue does, so the frame
/// pointer chain and the stubs' unwind info (the frame record's rule with
/// no saved registers, `Atom.Unwind.epilogue`) step through it. Stub k is
/// in entries copying the inlined calls open from the k-th backend-inlined
/// call to the next one (from the function's own for the first), at the
/// next one's site, and calls stub k + 1, which follows; the last is at
/// the check and calls the handler.
fn emitStubs(cg: *CodeGen) Error!void {
    for (cg.stub_chains.items) |ch| {
        cg.e.bind(ch.label);
        const open = cg.stub_open.items[ch.open_start..][0..ch.open_len];
        const clones_start = cg.dbg_inlines.items.len;
        var parent: u32 = Atom.Debug.Inline.none;
        var i: usize = 0;
        while (i < open.len) {
            // The entries up to the next backend-inlined call after `i`.
            var end = i + 1;
            while (end < open.len and !open[end].backend) end += 1;
            if (i == 0) {
                // The first stub's: those up to the second backend call.
                end = 0;
                var seen: u32 = 0;
                while (end < open.len) : (end += 1) {
                    if (open[end].backend) {
                        seen += 1;
                        if (seen == 2) break;
                    }
                }
            }
            const pc: u32 = @intCast(cg.e.code.items.len);
            for (open[i..end]) |o| {
                var copy = cg.dbg_inlines.items[o.index];
                copy.low = pc;
                copy.parent = parent;
                parent = @intCast(cg.dbg_inlines.items.len);
                // Copied first: `append` may take the element by reference and
                // read it after growing (and freeing) the buffer.
                const callee = cg.dbg_inline_callees.items[o.index];
                try cg.dbg_inline_callees.append(cg.gpa, callee);
                try cg.dbg_inlines.append(cg.gpa, copy);
            }
            try cg.e.switchLines(cg.dbg_inlines.items[parent].file, parent + 1);
            if (end < open.len) {
                const site = cg.dbg_inlines.items[open[end].index];
                try cg.e.line(site.call_line, site.call_column);
            } else try cg.e.line(ch.line, ch.column);
            try cg.e.stp(.dword, .fp, .lr, .{ .base = .sp, .offset = .{ .pre = -16 } });
            try cg.e.mov(.x, .fp, .sp);
            if (end < open.len) {
                const next = try cg.e.newLabel();
                try cg.e.bl(.{ .label = next });
                cg.e.bind(next);
            } else try cg.e.bl(.{ .sym = ch.target });
            i = end;
        }
        const end_pc: u32 = @intCast(cg.e.code.items.len);
        for (cg.dbg_inlines.items[clones_start..]) |*in| in.high = end_pc;
    }
    if (cg.stub_chains.items.len != 0) try cg.e.switchLines(0, 0);
}

/// The epilogue: `popFrame`, then `ret`.
fn epilogue(cg: *CodeGen) Error!void {
    // The epilogue belongs to the closing brace, as in upstream's line tables.
    try cg.e.line(cg.ir.rbrace_line, cg.ir.rbrace_column);
    try cg.popFrame();
    try cg.e.ret();
}

/// Pops the frame: `mov sp, fp` (or `sub sp, fp, #16n` above `n` saved
/// pairs), the saved pairs' `ldp`s in reverse, and `ldp fp, lr, [sp], #16`.
fn popFrame(cg: *CodeGen) Error!void {
    const n = @popCount(cg.saved);
    if (n == 0) {
        try cg.e.mov(.x, .sp, .fp);
    } else {
        try cg.e.addSub(.sub, .x, .sp, .fp, .{ .imm = 16 * @as(u12, n) });
        var j: usize = 4;
        while (j > 0) {
            j -= 1;
            if (cg.saved >> @intCast(8 + j) & 1 != 0) try cg.e.ldpFp(.f64, float_regs[2 * j + 1], float_regs[2 * j], .{ .base = .sp, .offset = .{ .post = 16 } });
        }
        var k: usize = 5;
        while (k > 0) {
            k -= 1;
            if (cg.saved >> @intCast(k) & 1 != 0) try cg.e.ldp(.dword, pairReg(k, 1), pairReg(k, 0), .{ .base = .sp, .offset = .{ .post = 16 } });
        }
    }
    try cg.e.ldp(.dword, .fp, .lr, .{ .base = .sp, .offset = .{ .post = 16 } });
}

/// Loads a value of class `gpr` (at most 8 bytes) into `reg`.
fn loadGpr(cg: *CodeGen, reg: Reg, ref: Ref) Error!void {
    try cg.loadGprVal(reg, try cg.valOf(ref));
}

fn loadGprVal(cg: *CodeGen, reg: Reg, v: Val) Error!void {
    const size = Type.abiSize(cg.ip, v.ty);
    switch (size) {
        1, 2, 4, 8 => try cg.loadVal(reg, v),
        else => try cg.loadBytes(reg, try cg.valMem(v), size),
    }
}

/// Loads a value of 9 to 16 bytes into `lo` and `hi`.
fn loadPair(cg: *CodeGen, lo: Reg, hi: Reg, v: Val) Error!void {
    if (v.loc == .regs) {
        // Into argument or result registers, none of x19-x28.
        try cg.e.mov(.x, lo, v.loc.regs.lo);
        return cg.e.mov(.x, hi, v.loc.regs.hi);
    }
    const size = Type.abiSize(cg.ip, v.ty);
    const m = try cg.valMem(v);
    try cg.e.ldr(.dword, lo, try cg.access(m, 8, .x16));
    try cg.loadBytes(hi, m.plus(8), size - 8);
}

/// Loads the error return trace pointer, or null if the function has none.
fn loadTrace(cg: *CodeGen, reg: Reg) Error!void {
    if (cg.trace_x15) {
        try cg.e.mov(.x, reg, .x15);
    } else if (cg.trace_slot) |m| {
        try cg.loadMem(reg, m, .usize_type);
    } else {
        try cg.e.movImm(.x, reg, 0);
    }
}

/// Before code that may write x15 in a `trace_x15` function: saves the
/// trace pointer, which `restoreTrace` reloads after it.
fn saveTrace(cg: *CodeGen) Error!void {
    if (!cg.trace_x15) return;
    if (cg.trace_slot == null) cg.trace_slot = try cg.allocSlot(8, 8);
    try cg.storeReg(cg.trace_slot.?, .x15, 8);
}

fn restoreTrace(cg: *CodeGen) Error!void {
    if (cg.trace_x15) try cg.loadMem(.x15, cg.trace_slot.?, .usize_type);
}

/// x9 = the address of thread-local `t` on aarch64-linux. An executable
/// has its own in its static block (local-exec) and a shared library's
/// through the slot of its offset, which the loader writes
/// (initial-exec); so does other code than position-independent code for
/// its own, and an object reaches another module's initial-exec.
/// Position-independent code calls the variable's TLS descriptor, which
/// a shared object holds itself (`aarch64_tlsdesc`) and a pic object
/// leaves to the final link, as upstream's code does. The descriptor
/// call clobbers only x0, x1 and lr, which hold no values.
fn linuxThreadLocal(cg: *CodeGen, t: Emit.TlsTarget) Error!void {
    const emit = cg.emit;
    if (t.slot) {
        try cg.loadMem(.x9, .sym(t.key, 0), .usize_type);
    } else if (emit.pic == .pic) {
        if (emit.shared) {
            const zeros: [16]u8 = @splat(0);
            try cg.e.threadLocalDesc(try emit.contentAtom(8, &zeros, &.{t.key}, &.{.init(0, .aarch64_tlsdesc, 0, 0)}), false);
        } else try cg.e.threadLocalDesc(t.key, true);
        try cg.e.mov(.x, .x9, .x0);
    } else if (t.local) {
        return cg.e.threadLocalOffset(.x9, t.key);
    } else try cg.e.threadLocalInitial(.x9, t.key);
    try cg.e.raw(Encoder.System.mrs_tpidr_el0 | 10); // mrs x10, tpidr_el0
    try cg.e.addSub(.add, .x, .x9, .x10, .{ .reg = .{ .reg = .x9 } });
}

/// Calls the function in extern slot `name` (`Emit.useExtern`), which the
/// linker binds to libSystem's or compiler_rt's definition. Uses x16.
fn callExtern(cg: *CodeGen, name: []const u8) Error!void {
    _ = try cg.emit.requestCompilerRtExport(name);
    const slot = try cg.emit.useExtern(name, false);
    try cg.loadMem(.x16, .sym(slot, 0), .usize_type);
    try cg.e.blr(.x16);
}

fn call(cg: *CodeGen, inst: Inst.Index, data: Inst.Data) Error!void {
    const ip = cg.ip;
    const ir = cg.ir;
    const extra = ir.extraData(Ir.Call, data.pl_op.payload);
    // `@call(.always_tail, ...)`: Sema made the callee's type the
    // caller's, so its arguments go where the caller's own came, and its
    // result where the caller's goes; the caller's frame is popped and the
    // callee branched to.
    const tail = extra.data.flags.always_tail;
    const args = ir.refSlice(extra.end, extra.data.args_len);
    const callee_ref = data.pl_op.operand;
    const intrinsic = vector.intrinsic(cg, callee_ref);
    const callee_val: ?Index = if (callee_ref.toInterned()) |v| switch (ip.indexToKey(v)) {
        .func => v,
        .ptr => |p| if (p.base == .nav and p.byte_offset == 0 and ip.keyTag(ip.getNav(p.base.nav).val) == .func) ip.getNav(p.base.nav).val else null,
        else => null,
    } else null;
    const callee_ty = cg.calleeType(callee_ref);
    const ret_ty = extra.data.ret_ty;
    const is_c = isC(callee_ty.cc);
    // A scalar result in a register is moved there from x0 (or v0), and
    // so is a vector returned in v0.
    const vec_in_v0 = cg.inVec(ret_ty) and (if (is_c) cg.cRetClass(ret_ty) == .fpr else cg.autoClass(ret_ty) == .fpr);
    const in_reg = !tail and (cg.homes[@backingInt(inst)] == .reg or (cg.homes[@backingInt(inst)] == .vreg and (vec_in_v0 or !cg.inVec(ret_ty))));
    // Written straight into this function's result (`elide.planRetCalls`).
    const to_result: ?u32 = switch (cg.homes[@backingInt(inst)]) {
        .result => |off| off,
        else => null,
    };
    const in_pair = if (tail) null else cg.pairOf(inst.toRef());
    // A fresh `var`'s memory (`elide.planDeferred`) is a frame address the
    // argument copies leave alone; otherwise the store copies the result.
    if (cg.in_place.count() != 0) if (cg.in_place.get(@backingInt(inst))) |p| if (switch (try cg.locOf(p)) {
        .addr => |m| m.base != .reg or (m.base.reg != .sp and m.base.reg != .x29),
        else => true,
    }) {
        _ = cg.in_place.remove(@backingInt(inst));
    };
    const dst = if (tail or in_reg or to_result != null or in_pair != null) null else try cg.resultMem(inst, ret_ty);
    var pn_save: ?Mem = null;
    // Where the address of a C result is that a slot is not aligned enough
    // for.
    var aligned_result: ?Mem = null;
    var stack_args = false;

    const vals = try cg.gpa.alloc(Val, args.len);
    defer cg.gpa.free(vals);
    for (args, vals) |arg, *v| v.* = try cg.valOf(arg);
    var callee: Val = if (callee_val == null and intrinsic == null) try cg.valOf(callee_ref) else undefined;
    if (tail) {
        // The stack arguments are written over the caller's own, which may
        // hold any of the values the call still needs.
        for (vals) |*v| v.* = try cg.movedOffArgs(v.*);
        if (callee_val == null) callee = try cg.movedOffArgs(callee);
    }
    if (intrinsic) |it| {
        // The instruction takes its operands where a C call puts them.
        if (tail) return cg.fail("tail call of LLVM intrinsic '{s}'", .{it.name});
        try vector.checkIntrinsic(cg, it, callee_ty);
        try cg.cCallArgs(callee_ty.cc, vals[0..it.vectors], null, false);
    } else if (is_c) {
        try cg.cSupported(callee_ty);
        if (tail and callee_ty.is_var_args) return cg.fail("tail call to a variadic function", .{});
        if (callee_ty.cc == .aarch64_preserve_none and cg.fn_ty.cc != .aarch64_preserve_none) {
            if (tail) return cg.fail("tail call with calling convention 'aarch64_preserve_none'", .{});
            // The callee preserves none of x19-x28 and d8-d15, which this
            // function's callers expect kept, and its arguments use x20-x28.
            pn_save = try cg.allocSlot(144, 16);
            for (0..10) |k| try cg.storeReg(pn_save.?.plus(@intCast(8 * k)), @fromBackingInt(@intCast(19 + k)), 8);
            for (0..8) |k| try cg.storeFp(pn_save.?.plus(@intCast(80 + 8 * k)), @fromBackingInt(@intCast(8 + k)), 8);
        }
        try cg.cCallArgs(callee_ty.cc, vals, if (callee_ty.is_var_args) callee_ty.param_types.len else null, tail);
        if (cg.cRetClass(ret_ty) == .indirect) {
            const alignment = Type.abiAlignment(ip, ret_ty);
            if (dst != null and alignment > 16) {
                aligned_result = try cg.alignedBuffer(.x8, Type.abiSize(ip, ret_ty), alignment);
            } else try cg.resultPtrTo(dst, tail);
        }
        if (ret_ty != .noreturn_type) try cg.saveTrace();
    } else {
        const tys = try cg.gpa.alloc(Index, args.len);
        defer cg.gpa.free(tys);
        const locs = try cg.gpa.alloc(ArgLoc, args.len);
        defer cg.gpa.free(locs);
        for (vals, tys) |v, *t| t.* = v.ty;
        _ = cg.autoArgs(tys, locs);
        for (locs) |l| switch (l) {
            .stack, .stack_indirect => stack_args = true,
            else => {},
        };
        try cg.placeArgs(vals, locs, tail);
        if (cg.autoClass(ret_ty) == .memory) try cg.resultPtrTo(dst, tail);
        if (to_result) |off| {
            try cg.loadMem(.x8, cg.ret_ptr_slot.?, .usize_type);
            if (off != 0) try cg.e.addSub(.add, .x, .x8, .x8, .{ .imm = @intCast(off) });
        }
        // A callee of another convention called like `.auto` gets no trace
        // and may write x15 (`setupParams`). An `.auto` caller's x15 holds
        // the trace already.
        if (callee_ty.cc != .auto) {
            if (ret_ty != .noreturn_type) try cg.saveTrace();
        } else if (!cg.trace_x15 and cg.emit.zcu.fe.any_error_tracing) try cg.loadTrace(.x15);
    }
    if (callee_val == null and intrinsic == null) try cg.loadGprVal(.x16, callee);
    if (tail) {
        try cg.popFrame();
        if (callee_val) |f| try cg.e.b(.{ .sym = try cg.emit.funcKey(f) }) else try cg.e.br(.x16);
        return;
    }
    if (intrinsic) |it| {
        try vector.genIntrinsic(cg, it, args);
    } else if (callee_val) |f| {
        // A panic in code the backend inlined, with its arguments in
        // registers, gets the frames of the calls it was inlined from.
        if (ret_ty == .noreturn_type and !is_c and !stack_args and !cg.outermost_frame) {
            try cg.panicThroughStubs(try cg.emit.funcKey(f));
        } else {
            const written = cg.e.written;
            try cg.e.bl(.{ .sym = try cg.emit.funcKey(f) });
            // `returnError` writes none of the registers values get.
            if (f == cg.emit.zcu.returnError()) cg.e.written = written | (Encoder.caller_saved & ~checked_mask);
        }
    } else try cg.e.blr(.x16);
    if (pn_save) |save| {
        for (0..10) |k| try cg.loadMem(@fromBackingInt(@intCast(19 + k)), save.plus(@intCast(8 * k)), .usize_type);
        for (0..8) |k| try cg.loadFp(@fromBackingInt(@intCast(8 + k)), .{ .ty = .f64_type, .loc = .{ .mem = save.plus(@intCast(80 + 8 * k)) } });
    }
    if (intrinsic == null and callee_ty.cc != .auto and ret_ty != .noreturn_type) try cg.restoreTrace();
    if (in_reg) {
        // f32 and f64 results come back in v0 in every convention.
        if (vec_in_v0) return vector.move(cg, cg.homes[@backingInt(inst)].vreg, .v0);
        if (cg.homes[@backingInt(inst)] == .vreg) return cg.setFpResult(inst, ret_ty, .v0);
        return cg.setResult(inst, ret_ty, .x0);
    }
    if (in_pair) |d| {
        // `.auto` returns 16 bytes in x0 and x1 (`pairResult`).
        try cg.e.mov(.x, d.lo, .x0);
        return cg.e.mov(.x, d.hi, .x1);
    }
    const m = dst orelse return;
    if (aligned_result) |ptr| {
        try cg.loadMem(.x11, ptr, .usize_type);
        return cg.copyMem(m, .at(.x11, 0), Type.abiSize(ip, ret_ty));
    }
    if (is_c) return cg.cCallResult(ret_ty, m);
    const size = Type.abiSize(ip, ret_ty);
    switch (cg.autoClass(ret_ty)) {
        .gpr => try cg.storeBytes(m, .x0, size),
        .gpr_pair => {
            try cg.storeReg(m, .x0, 8);
            try cg.storeBytes(m.plus(8), .x1, size - 8);
        },
        .fpr => try cg.storeFp(m, .v0, size),
        .none, .memory => {},
    }
}

/// `v`, copied to a slot if it is in memory outside the frame's slots, such
/// as this function's stack arguments.
fn movedOffArgs(cg: *CodeGen, v: Val) Error!Val {
    const m = switch (v.loc) {
        .mem => |m| m,
        else => return v,
    };
    if (m.base != .reg or m.base.reg == .sp) return v;
    const slot = try cg.allocSlot(Type.abiSize(cg.ip, v.ty), @min(Type.abiAlignment(cg.ip, v.ty), 16));
    try cg.copyVal(slot, v);
    return memVal(v.ty, slot);
}

/// Makes `size` bytes aligned to `alignment`, above 16, in the frame, and
/// returns the slot that holds their address, which is also in `reg`. sp is
/// only 16-byte aligned, so the address is aligned at run time within a
/// buffer large enough for any sp.
fn alignedBuffer(cg: *CodeGen, reg: Reg, size: u64, alignment: u64) Error!Mem {
    const buf = try cg.allocSlot(size + alignment - 16, 16);
    const home = try cg.allocSlot(8, 8);
    try cg.addrTo(reg, buf.plus(alignment - 16));
    try cg.e.logic(.@"and", .x, reg, reg, .{ .imm = -%alignment });
    try cg.storeReg(home, reg, 8);
    return home;
}

/// Puts x8, the address a call's result returned in memory goes to: `dst`,
/// or for a tail call the caller's own result pointer.
fn resultPtrTo(cg: *CodeGen, dst: ?Mem, tail: bool) Error!void {
    if (tail) return cg.loadMem(.x8, cg.ret_ptr_slot.?, .usize_type);
    if (dst) |m| try cg.addrTo(.x8, m);
}

/// Puts call arguments where `locs` says. Only general registers that are
/// arguments and v0-v7 are written besides the scratch registers, and each
/// argument register is written once, after the copies that use scratch
/// registers. A tail call's stack arguments replace the caller's incoming
/// ones, at fp + 16.
fn placeArgs(cg: *CodeGen, vals: []const Val, locs: []const ArgLoc, tail: bool) Error!void {
    const ip = cg.ip;
    for (vals, locs) |v, l| switch (l) {
        .stack => |off| try cg.copyVal(if (tail) .at(.fp, @intCast(16 + off)) else .at(.sp, @intCast(off)), v),
        .bool_split => |b| if (b.n > b.inRegs()) {
            if (tail) return cg.fail("tail call passing '{f}' on the stack", .{cg.fmtType(v.ty)});
            const m = try cg.valMem(v);
            for (b.inRegs()..b.n) |k| {
                try cg.extractBool(.x9, m, @intCast(k));
                try cg.e.str(.byte, .x9, try cg.access(.at(.sp, @intCast(b.stack + (k - b.inRegs()) * b.slot)), 1, .x16));
            }
        },
        .gpr_indirect, .stack_indirect => {
            // The copy lives in the caller's frame, which a tail call pops.
            if (tail) return cg.fail("tail call passing '{f}' by reference", .{cg.fmtType(v.ty)});
            // A copy the callee may modify.
            const size = Type.abiSize(ip, v.ty);
            const alignment = Type.abiAlignment(ip, v.ty);
            if (alignment > 16) {
                const ptr = try cg.alignedBuffer(.x11, size, alignment);
                try cg.copyVal(.at(.x11, 0), v);
                if (l == .stack_indirect) {
                    try cg.loadMem(.x9, ptr, .usize_type);
                    try cg.storeReg(.at(.sp, @intCast(l.stack_indirect)), .x9, 8);
                } else {
                    try cg.loadMem(argReg(l.gpr_indirect), ptr, .usize_type);
                }
                continue;
            }
            const copy = try cg.allocSlot(size, alignment);
            try cg.copyVal(copy, v);
            if (l == .stack_indirect) {
                try cg.addrTo(.x9, copy);
                try cg.storeReg(.at(.sp, @intCast(l.stack_indirect)), .x9, 8);
            } else {
                try cg.addrTo(argReg(l.gpr_indirect), copy);
            }
        },
        else => {},
    };
    for (vals, locs) |v, l| switch (l) {
        .gpr => |r| try cg.loadGprVal(argReg(r), v),
        .gpr_pair => |r| try cg.loadPair(argReg(r), argReg(r + 1), v),
        .fpr => |r| try cg.loadFp(argVReg(r), v),
        .fpr_run => |run| try cg.loadFpRun(try cg.valMem(v), run.first, run.n, run.size),
        .bool_split => |b| {
            const m = try cg.valMem(v);
            for (0..b.inRegs()) |k| try cg.extractBool(argReg(b.gp + @as(u8, @intCast(k))), m, @intCast(k));
        },
        else => {},
    };
}

/// Loads bool `k` of the bit-packed bool vector at `m` into `reg`.
fn extractBool(cg: *CodeGen, reg: Reg, m: Mem, k: u8) Error!void {
    try cg.e.ldr(.byte, reg, try cg.access(m.plus(k / 8), 1, .x16));
    const bit: u6 = @intCast(k % 8);
    try cg.e.bitfield(.ubfm, .w, reg, reg, bit, bit); // ubfx reg, reg, #bit, #1
}

/// Packs the bools of `b`, arguments of this function, into the
/// `size`-byte bool vector at `dst`.
fn gatherBools(cg: *CodeGen, dst: Mem, b: BoolSplit, size: u64) Error!void {
    for (0..size) |byte| {
        try cg.e.movImm(.x, .x9, 0);
        for (0..8) |j| {
            const k = byte * 8 + j;
            if (k >= b.n) break;
            if (k < b.inRegs()) {
                try cg.e.logic(.@"and", .w, .x10, argReg(b.gp + @as(u8, @intCast(k))), .{ .imm = 1 });
            } else {
                try cg.e.ldr(.byte, .x10, try cg.access(.at(.fp, @intCast(16 + b.stack + (k - b.inRegs()) * b.slot)), 1, .x16));
                try cg.e.logic(.@"and", .w, .x10, .x10, .{ .imm = 1 });
            }
            try cg.e.logic(.orr, .w, .x9, .x9, .{ .reg = .{ .reg = .x10, .amount = @intCast(j) } });
        }
        try cg.storeReg(dst.plus(@intCast(byte)), .x9, 1);
    }
}

/// Places the arguments of a call to a C function, as `placeArgs`.
fn cCallArgs(cg: *CodeGen, cc: InternPool.CallingConvention, vals: []const Val, var_from: ?usize, tail: bool) Error!void {
    const tys = try cg.gpa.alloc(Index, vals.len);
    defer cg.gpa.free(tys);
    const locs = try cg.gpa.alloc(ArgLoc, vals.len);
    defer cg.gpa.free(locs);
    for (vals, tys, 0..) |v, *t, i| {
        t.* = v.ty;
        if (var_from != null and i >= var_from.?) try cg.checkVariadic(v.ty);
    }
    _ = cg.cArgs(cc, tys, var_from, locs);
    try cg.placeArgs(vals, locs, tail);
}

/// Stores the result of a C call, of type `ret_ty`, to `dst`.
fn cCallResult(cg: *CodeGen, ret_ty: Index, dst: Mem) Error!void {
    const size = Type.abiSize(cg.ip, ret_ty);
    switch (cg.cRetClass(ret_ty)) {
        .none, .indirect, .bool_split => {},
        .int => try cg.storeBytes(dst, .x0, size),
        .int_pair => {
            try cg.storeReg(dst, .x0, 8);
            try cg.storeBytes(dst.plus(8), .x1, size - 8);
        },
        .fpr => if (cg.inVec(ret_ty)) try vector.storeMem(cg, dst, .v0, @intCast(size)) else try cg.storeFp(dst, .v0, size),
        .fpr_run => {
            const h = cg.cHfa(ret_ty).?;
            try cg.storeFpRun(dst, 0, h.n, h.size);
        },
        .lanes, .gpr_run => try cg.storeElems(dst, ret_ty),
    }
}

/// Fails for a variadic argument that Clang's own `va_arg` reads from where
/// its calls do not put it.
fn checkVariadic(cg: *CodeGen, ty: Index) Error!void {
    if (cg.cClass(ty) == .bool_split) return cg.fail("bs cannot pass or return a vector as a variadic argument as C does ('{f}'); use a pointer to it", .{cg.fmtType(ty)});
}

/// `@cVaArg(list, T)`: the value at Apple's `va_list` pointer, which
/// advances by the value's 8-byte slot.
fn cVaArg(cg: *CodeGen, inst: Inst.Index, ty: Index, list: Ref) Error!void {
    const ip = cg.ip;
    const size = Type.abiSize(ip, ty);
    try cg.checkVariadic(ty);
    const indirect = cg.cClass(ty) == .indirect;
    try cg.load(.x12, list);
    try cg.e.ldr(.dword, .x13, .at(.x12, 0));
    if (Type.abiAlignment(ip, ty) >= 16 and !indirect) {
        try cg.e.addSub(.add, .x, .x13, .x13, .{ .imm = 15 });
        try cg.e.logic(.@"and", .x, .x13, .x13, .{ .imm = ~@as(u64, 15) });
    }
    try cg.e.addSub(.add, .x, .x14, .x13, .{ .imm = if (indirect) 8 else @intCast(std.mem.alignForward(u64, size, 8)) });
    try cg.e.str(.dword, .x14, .at(.x12, 0));
    if (indirect) try cg.e.ldr(.dword, .x13, .at(.x13, 0));
    const dst = try cg.resultMem(inst, ty) orelse return;
    // Callers promote a variadic f32 to f64, as C does.
    if (ty == .f32_type) {
        try cg.e.ldrFp(.f64, .v0, .at(.x13, 0));
        try cg.e.fcvt(.f32, .v0, .f64, .v0);
        return cg.storeFp(dst, .v0, 4);
    }
    try cg.copyMem(dst, .at(.x13, 0), size);
}

// ---------------------------------------------------------------- inline assembly
//
// Templates use the GNU/LLVM aarch64 syntax. bs assembles the loads,
// stores, moves, arithmetic, branches, and system instructions that std
// and system-call stubs use, and the NEON instructions of std's crypto
// (AES, PMULL, SHA-256). Every value lives in memory, so operands get
// scratch registers: `{xN}` constraints that register, `r` a free one of
// x0-x15, `w` a free SIMD register and `x` one of v0-v15; a digit ties an
// input to that output's register. `m` operands are written `[xN]`, as
// LLVM writes them: a free register with the address of an input's value
// in the frame, or of an output. `X`, `i`, `n`, and `N` inputs are
// substituted as symbols or immediates. The function saves callee-saved
// registers the template or the clobbers name (`allocateRegs`).
//
// A named label (`loop:`, `.Lloop:`) belongs to the asm that defines it
// and is a branch target there only; LLVM's are the module's. `.p2align`,
// `.balign` and `.align` pad with nops from the start of the function,
// whose alignment they raise.

const AsmArg = union(enum) { sym: struct { key: SymbolKey, off: i32 }, imm: i64, reg: Reg, vreg: VReg, mem: Reg };

/// The register an output is in, or that has the address of an `m` one,
/// which the template writes in place.
const AsmOut = union(enum) { gpr: Reg, fpr: VReg, mem: Reg };

fn assembly(cg: *CodeGen, inst: Inst.Index, data: Inst.Data) Error!void {
    // Errors point at the statement, and `assemble` at the line in it.
    cg.asm_line = 0;
    defer cg.asm_line = null;
    const ip = cg.ip;
    const ir = cg.ir;
    const extra = ir.extraData(Ir.Asm, data.ty_pl.payload);
    var i = extra.end;
    const Operand = Ir.Asm.Operand;
    const n_ops = extra.data.outputs_len + extra.data.inputs_len;
    const ops = try cg.gpa.alloc(Operand, n_ops);
    defer cg.gpa.free(ops);
    for (ops) |*op| {
        op.* = ir.extraData(Operand, i).data;
        i += 3;
    }
    const outputs = ops[0..extra.data.outputs_len];
    const inputs = ops[extra.data.outputs_len..];
    const source = ip.stringSlice(extra.data.source);

    var names: std.StringHashMapUnmanaged(AsmArg) = .empty;
    defer names.deinit(cg.gpa);
    // Registers named by constraints or clobbers; `r` operands get others.
    var used: u64 = extra.data.gpr_clobbers;
    for (ops) |op| {
        const c = asmAlternative(std.mem.trimStart(u8, ip.stringSlice(op.constraint), "=+&"));
        if (regConstraint(c)) |rn| if (parseReg(rn)) |r| {
            used |= @as(u64, 1) << @backingInt(r.reg);
        };
    }
    // Memory inputs' values, before any operand has a register: copying one
    // may use any scratch register.
    const in_mems = try cg.gpa.alloc(?Mem, inputs.len);
    defer cg.gpa.free(in_mems);
    for (inputs, in_mems) |in, *m| m.* = if (cg.asmMemInput(in) and asmTemplateNames(source, ip.stringSlice(in.name))) try cg.asmInputMem(in.operand) else null;
    var vused = cg.asmNamedVRegs(extra.data, extra.end);
    const free_regs = [_]Reg{ .x9, .x10, .x11, .x12, .x13, .x14, .x15, .x0, .x1, .x2, .x3, .x4, .x5, .x6, .x7, .x8 };
    // The trace pointer in x15 (`trace_x15`) is saved around a statement
    // that names x15 or may call; otherwise no operand takes x15.
    const keeps_trace = cg.trace_x15 and (used >> 15 & 1 != 0 or mentionsReg(source, 15) or asmCalls(source));
    if (keeps_trace) try cg.saveTrace() else if (cg.trace_x15) {
        used |= 1 << 15;
    }
    // Callee-saved registers the template mentions or the clobbers name,
    // which the prologue saves (`allocateRegs`) in a function whose values
    // get registers, saved to slots first in another. A context switch
    // (zio's) names them only as clobbers, and its caller's values live in
    // them. A naked function has no frame to save them in, and saves
    // nothing, as upstream.
    var saved: [10]?Mem = @splat(null);
    if (cg.fn_ty.cc != .naked and cg.emit.ssa.no_regs) for (19..29) |r| {
        if (mentionsReg(source, @intCast(r)) or used & (@as(u64, 1) << @intCast(r)) != 0) {
            const m = try cg.allocSlot(8, 8);
            try cg.storeReg(m, @fromBackingInt(@intCast(r)), 8);
            saved[r - 19] = m;
        }
    };
    // v8-v15, whose low halves are callee-saved (and hold f32 and f64
    // values): saved whole when the template names them, the clobbers do,
    // or an operand gets one.
    var vsaved: [8]?Mem = @splat(null);
    for (8..16) |r| {
        if (vused >> @intCast(r) & 1 != 0) try cg.saveVReg(&vsaved, @intCast(r));
    }
    const out_regs = try cg.gpa.alloc(AsmOut, outputs.len);
    defer cg.gpa.free(out_regs);
    // The general registers to load, once every SIMD operand is: with an
    // operand's value, with what it points to, of type `pointee`, or with
    // the address of an input's value.
    const Load = struct { reg: Reg, operand: Ref, pointee: ?Index, address: ?Mem = null };
    var loads: std.ArrayList(Load) = try .initCapacity(cg.gpa, n_ops);
    defer loads.deinit(cg.gpa);
    for (outputs, out_regs) |out, *out_reg| {
        const full = ip.stringSlice(out.constraint);
        if (full.len == 0 or (full[0] != '=' and full[0] != '+')) return cg.fail("asm output constraint '{s}'", .{full});
        const read = full[0] == '+';
        // Early clobbers need nothing more: each operand has a register of
        // its own.
        const constraint = asmAlternative(std.mem.trimStart(u8, full[1..], "&"));
        const ty = if (out.operand == .none) data.ty_pl.ty else Type.ptrInfo(ip, cg.typeOf(out.operand)).child;
        if (std.mem.eql(u8, constraint, "r")) {
            const reg = for (free_regs) |r| {
                if (used & (@as(u64, 1) << @backingInt(r)) == 0) break r;
            } else return cg.fail("asm with too many register operands", .{});
            used |= @as(u64, 1) << @backingInt(reg);
            out_reg.* = .{ .gpr = reg };
            try names.put(cg.gpa, ip.stringSlice(out.name), .{ .reg = reg });
        } else if (std.mem.eql(u8, constraint, "m")) {
            if (out.operand == .none) return cg.fail("asm output constraint '{s}': a result has no memory, so name a variable", .{full});
            const reg = for (free_regs) |r| {
                if (used & (@as(u64, 1) << @backingInt(r)) == 0) break r;
            } else return cg.fail("asm with too many register operands", .{});
            used |= @as(u64, 1) << @backingInt(reg);
            out_reg.* = .{ .mem = reg };
            loads.appendAssumeCapacity(.{ .reg = reg, .operand = out.operand, .pointee = null });
            try names.put(cg.gpa, ip.stringSlice(out.name), .{ .mem = reg });
            continue;
        } else if (try cg.asmVecOperand(constraint, &vused, &vsaved)) |v| {
            out_reg.* = .{ .fpr = v };
            try names.put(cg.gpa, ip.stringSlice(out.name), .{ .vreg = v });
        } else {
            const reg_name = regConstraint(constraint) orelse return cg.fail("asm output constraint '{s}'", .{full});
            out_reg.* = .{ .gpr = (parseReg(reg_name) orelse return cg.fail("unknown register in asm constraint '{s}'", .{full})).reg };
            try names.put(cg.gpa, ip.stringSlice(out.name), .{ .reg = out_reg.gpr });
        }
        if (!read) continue;
        if (out.operand == .none) return cg.fail("asm output constraint '{s}'", .{full});
        switch (out_reg.*) {
            .gpr => |reg| loads.appendAssumeCapacity(.{ .reg = reg, .operand = out.operand, .pointee = ty }),
            .fpr => |v| {
                try cg.load(.x17, out.operand);
                try cg.loadFp(v, .{ .ty = ty, .loc = .{ .mem = .at(.x17, 0) } });
            },
            .mem => unreachable, // continued above
        }
    }
    // SIMD operands first: loading one uses x9, x16 and x17, which may be
    // general operands.
    for (inputs) |in| {
        const constraint = asmAlternative(ip.stringSlice(in.constraint));
        if (try cg.asmVecOperand(constraint, &vused, &vsaved)) |v| {
            try cg.loadFp(v, try cg.valOf(in.operand));
            try names.put(cg.gpa, ip.stringSlice(in.name), .{ .vreg = v });
        } else if (tiedOutput(constraint, outputs.len)) |k| switch (out_regs[k]) {
            .fpr => |v| try cg.loadFp(v, try cg.valOf(in.operand)),
            .gpr => {},
            .mem => return cg.fail("asm input constraint '{s}' names a memory output", .{constraint}),
        };
    }
    for (inputs, in_mems) |in, in_mem| {
        const constraint = asmAlternative(ip.stringSlice(in.constraint));
        const is_r = std.mem.eql(u8, constraint, "r") or (std.mem.eql(u8, constraint, "rm") and cg.passInRegs(cg.typeOf(in.operand)));
        if (vecConstraint(constraint) != null or vecRegConstraint(constraint) != null) {
            // Loaded above.
        } else if (tiedOutput(constraint, outputs.len)) |k| switch (out_regs[k]) {
            .gpr => |r| loads.appendAssumeCapacity(.{ .reg = r, .operand = in.operand, .pointee = null }),
            .fpr, .mem => {},
        } else if (is_r) {
            const reg = for (free_regs) |r| {
                if (used & (@as(u64, 1) << @backingInt(r)) == 0) break r;
            } else return cg.fail("asm with too many register operands", .{});
            used |= @as(u64, 1) << @backingInt(reg);
            loads.appendAssumeCapacity(.{ .reg = reg, .operand = in.operand, .pointee = null });
            try names.put(cg.gpa, ip.stringSlice(in.name), .{ .reg = reg });
        } else if (regConstraint(constraint)) |reg_name| {
            const reg = parseReg(reg_name) orelse return cg.fail("unknown register '{s}' in asm constraint", .{reg_name});
            loads.appendAssumeCapacity(.{ .reg = reg.reg, .operand = in.operand, .pointee = null });
            try names.put(cg.gpa, ip.stringSlice(in.name), .{ .reg = reg.reg });
        } else if (std.mem.eql(u8, constraint, "X") or std.mem.eql(u8, constraint, "i") or std.mem.eql(u8, constraint, "n") or std.mem.eql(u8, constraint, "N")) {
            const arg: AsmArg = switch (try cg.locOf(in.operand)) {
                .imm => |v| .{ .imm = @bitCast(v) },
                .addr => |m| if (m.base == .sym) .{ .sym = .{ .key = m.base.sym, .off = m.off } } else return cg.fail("asm input '{s}' must be comptime-known", .{constraint}),
                else => return cg.fail("asm input '{s}' must be comptime-known", .{constraint}),
            };
            try names.put(cg.gpa, ip.stringSlice(in.name), arg);
        } else if (cg.asmMemInput(in)) {
            const m = in_mem orelse continue;
            const reg = for (free_regs) |r| {
                if (used & (@as(u64, 1) << @backingInt(r)) == 0) break r;
            } else return cg.fail("asm with too many register operands", .{});
            used |= @as(u64, 1) << @backingInt(reg);
            loads.appendAssumeCapacity(.{ .reg = reg, .operand = in.operand, .pointee = null, .address = m });
            try names.put(cg.gpa, ip.stringSlice(in.name), .{ .mem = reg });
        } else return cg.fail("asm input constraint '{s}'", .{constraint});
    }
    // x16 and x17 last, which reach a far slot for the others.
    for ([_]?Reg{ null, .x17, .x16 }) |last| for (loads.items) |l| {
        if (last != if (l.reg == .x16 or l.reg == .x17) l.reg else null) continue;
        if (l.address) |m| try cg.loadVal(l.reg, .{ .ty = .usize_type, .loc = .{ .addr = m } }) else try cg.load(l.reg, l.operand);
        if (l.pointee) |ty| try cg.loadMem(l.reg, .at(l.reg, 0), ty);
    };
    try cg.assemble(source, &names);

    // The stores use x16 and x17, so outputs there move to registers no
    // other output has.
    for (0..out_regs.len) |k| if (out_regs[k] == .gpr and (out_regs[k].gpr == .x16 or out_regs[k].gpr == .x17)) {
        const to = for (free_regs) |to| {
            if (to != .x15 and for (out_regs) |o| {
                if (o == .gpr and o.gpr == to) break false;
            } else true) break to;
        } else return cg.fail("asm with too many register operands", .{});
        try cg.e.mov(.x, to, out_regs[k].gpr);
        out_regs[k] = .{ .gpr = to };
    };
    for (outputs, out_regs) |out, reg| {
        if (reg == .mem) continue;
        const ty = if (out.operand == .none) data.ty_pl.ty else Type.ptrInfo(ip, cg.typeOf(out.operand)).child;
        // Into the result's register, unless the statement restores it.
        if (out.operand == .none and reg == .fpr and cg.homes[@backingInt(inst)] == .vreg) {
            const home = @backingInt(cg.homes[@backingInt(inst)].vreg);
            if (home < 8 or home >= 16 or vsaved[home - 8] == null) {
                try vector.move(cg, cg.homes[@backingInt(inst)].vreg, reg.fpr);
                continue;
            }
        }
        const dst: Mem = if (out.operand == .none) try cg.resultMem(inst, ty) orelse continue else dst: {
            try cg.load(.x17, out.operand);
            break :dst .at(.x17, 0);
        };
        switch (reg) {
            .gpr => |r| try cg.storeReg(dst, r, Type.abiSize(ip, ty)),
            .fpr => |v| try cg.storeFp(dst, v, Type.abiSize(ip, ty)),
            .mem => unreachable, // continued above
        }
    }
    for (saved, 19..) |m, r| if (m) |slot| try cg.loadMem(@fromBackingInt(@intCast(r)), slot, .usize_type);
    for (vsaved, 8..) |m, r| if (m) |slot| try cg.e.ldrQ(@fromBackingInt(@intCast(r)), try cg.access(slot, 16, .x16));
    if (keeps_trace) try cg.restoreTrace();
}

/// Whether the template takes `in` as memory: an `m` input, or an `rm` one
/// that no register holds.
fn asmMemInput(cg: *CodeGen, in: Ir.Asm.Operand) bool {
    const c = asmAlternative(cg.ip.stringSlice(in.constraint));
    return std.mem.eql(u8, c, "m") or (std.mem.eql(u8, c, "rm") and !cg.passInRegs(cg.typeOf(in.operand)));
}

/// The memory with input `ref`'s value: in the frame, so that no register
/// the statement's other operands take holds its address.
fn asmInputMem(cg: *CodeGen, ref: Ref) Error!Mem {
    if (cg.fn_ty.cc == .naked) return cg.fail("asm memory input in a naked function, which has no frame", .{});
    const m = try cg.memOf(ref);
    if (m.base == .reg and m.base.reg == .sp) return m;
    const ty = cg.typeOf(ref);
    const slot = try cg.allocSlot(Type.abiSize(cg.ip, ty), Type.abiAlignment(cg.ip, ty));
    try cg.copyTo(slot, ref);
    return slot;
}

/// The SIMD register `{v3}` names, by any of its names, in either case, as
/// LLVM: `{q3}`, `{d3}`, `{s3}`, `{h3}`, SVE's `{z3}`.
fn vecRegConstraint(c: []const u8) ?VReg {
    const name = regConstraint(c) orelse return null;
    if (name.len < 2 or std.mem.findScalar(u8, "vqdshz", std.ascii.toLower(name[0])) == null) return null;
    return @fromBackingInt(asm_sve.regNumber(name[1..]) orelse return null);
}

/// The register of an asm operand if its constraint wants a SIMD one: the
/// one it names, or one from `asmVReg`.
fn asmVecOperand(cg: *CodeGen, c: []const u8, used: *u32, vsaved: *[8]?Mem) Error!?VReg {
    if (vecRegConstraint(c)) |v| return v;
    const v = try cg.asmVReg(used, vsaved, vecConstraint(c) orelse return null);
    return v;
}

/// The SIMD register constraints: `w`, any of v0-v31, and `x`, one of
/// v0-v15 (whether only those).
fn vecConstraint(c: []const u8) ?bool {
    if (std.mem.eql(u8, c, "w")) return false;
    if (std.mem.eql(u8, c, "x")) return true;
    return null;
}

/// The output a digit constraint ties an input to.
fn tiedOutput(c: []const u8, outputs: usize) ?usize {
    const k = std.fmt.parseInt(usize, c, 10) catch return null;
    return if (k < outputs) k else null;
}

/// The SIMD registers no value is allocated, which `asmVReg` gives out
/// first.
const asm_scratch_vregs = [_]u5{ 0, 1, 2, 3, 4, 5, 6, 7, 16, 17, 18, 19, 30, 31 };

/// A SIMD register for an asm operand that `used` does not have, of
/// v0-v15 if `low`: the scratch registers first, then v20-v29, which
/// values that meet the statement do not take (`asmRegs`), then v8-v15,
/// which are saved to `vsaved` first.
fn asmVReg(cg: *CodeGen, used: *u32, vsaved: *[8]?Mem, low: bool) Error!VReg {
    const order = asm_scratch_vregs ++ [_]u5{ 20, 21, 22, 23, 24, 25, 26, 27, 28, 29, 8, 9, 10, 11, 12, 13, 14, 15 };
    for (order) |r| {
        if (low and r >= 16) continue;
        if (used.* & (@as(u32, 1) << r) != 0) continue;
        used.* |= @as(u32, 1) << r;
        if (r >= 8 and r < 16) try cg.saveVReg(vsaved, r);
        return @fromBackingInt(r);
    }
    return cg.fail("asm with too many SIMD register operands", .{});
}

/// Saves v`r`, one of v8-v15, to a slot in `vsaved` unless it is saved
/// or the function is naked.
fn saveVReg(cg: *CodeGen, vsaved: *[8]?Mem, r: u5) Error!void {
    if (vsaved[r - 8] != null or cg.fn_ty.cc == .naked) return;
    const m = try cg.allocSlot(16, 16);
    try cg.e.strQ(@fromBackingInt(r), try cg.access(m, 16, .x16));
    vsaved[r - 8] = m;
}

/// Whether template `source` names SIMD register `r` (`v3`, `q3.4s`,
/// `d3`, SVE's `z3.b`, ...), outside `%[name]` operand references.
fn mentionsVReg(source: []const u8, r: u8) bool {
    var k: usize = 0;
    while (k < source.len) {
        if (source[k] == '%') {
            k = (std.mem.findScalarPos(u8, source, k, ']') orelse return false) + 1;
            continue;
        }
        if (std.mem.findScalar(u8, "vqdshbz", source[k]) != null and (k == 0 or !std.ascii.isAlphanumeric(source[k - 1]) and source[k - 1] != '_')) {
            var end = k + 1;
            while (end < source.len and std.ascii.isDigit(source[end])) end += 1;
            if (end > k + 1 and (end == source.len or !std.ascii.isAlphanumeric(source[end]) and source[end] != '_')) {
                if ((std.fmt.parseInt(u8, source[k + 1 .. end], 10) catch 255) == r) return true;
            }
            k = end;
            continue;
        }
        k += 1;
    }
    return false;
}

/// Whether template `source` names register x`r` or w`r`.
fn mentionsReg(source: []const u8, r: u8) bool {
    var it = std.mem.tokenizeAny(u8, source, " \t\n,[]!;{}");
    while (it.next()) |tok| {
        if (tok.len < 2 or (tok[0] != 'x' and tok[0] != 'w')) continue;
        if ((std.fmt.parseInt(u8, tok[1..], 10) catch continue) == r) return true;
    }
    return false;
}

/// Whether an asm template has a `bl` or `blr*`, which may call code that
/// writes any caller-saved register.
fn asmCalls(source: []const u8) bool {
    var it = std.mem.tokenizeAny(u8, source, " \t\n,[]!;{}");
    while (it.next()) |tok| {
        if (std.ascii.eqlIgnoreCase(tok, "bl") or std.ascii.startsWithIgnoreCase(tok, "blr")) return true;
    }
    return false;
}

fn parseReg(name: []const u8) ?ParsedReg {
    if (std.mem.eql(u8, name, "sp")) return .{ .reg = .sp, .width = .x };
    if (std.mem.eql(u8, name, "wsp")) return .{ .reg = .sp, .width = .w };
    if (std.mem.eql(u8, name, "xzr")) return .{ .reg = .zr, .width = .x };
    if (std.mem.eql(u8, name, "wzr")) return .{ .reg = .zr, .width = .w };
    if (std.mem.eql(u8, name, "fp")) return .{ .reg = .fp, .width = .x };
    if (std.mem.eql(u8, name, "lr")) return .{ .reg = .lr, .width = .x };
    if (name.len < 2 or (name[0] != 'x' and name[0] != 'w')) return null;
    const n = asm_sve.regNumber(name[1..]) orelse return null;
    if (n > 30) return null;
    return .{ .reg = @fromBackingInt(n), .width = if (name[0] == 'x') .x else .w };
}

/// Container-level assembly (`comptime { asm (...); }`), which
/// src/codegen/global_asm.zig drives one statement at a time: the inline
/// assembler without a function, on a CodeGen with only `emit`, `gpa`, `e`,
/// `outermost_frame` and `global_asm` set, which is all it reads.
// ast-grep-ignore: public-struct-field-default -- accumulator: labels added by assembly
pub const GlobalAsm = struct {
    cg: CodeGen,
    locals: LocalLabels = .{},

    pub const Src = struct { file: u32, span: std.zig.Ast.Span };

    pub fn init(emit: *Emit, src: Src) GlobalAsm {
        var cg: CodeGen = undefined;
        cg.emit = emit;
        cg.gpa = emit.gpa;
        cg.e = .init(emit.gpa);
        cg.outermost_frame = false;
        cg.global_asm = src;
        return .{ .cg = cg };
    }

    pub fn deinit(g: *GlobalAsm) void {
        g.locals.named.deinit(g.cg.gpa);
        g.cg.e.deinit();
        g.* = undefined;
    }

    pub fn statement(g: *GlobalAsm, line: []const u8) Error!void {
        return g.cg.assembleStatement(line, &.empty, &g.locals);
    }

    /// Binds named label `name`, which must outlive `g`, to the current
    /// offset, as a target of the block's branches.
    pub fn label(g: *GlobalAsm, name: []const u8) Error!void {
        return g.cg.asmDefineLabel(&g.locals, name);
    }

    pub fn fail(g: *GlobalAsm, comptime fmt: []const u8, args: anytype) Error {
        return g.cg.fail(fmt, args);
    }

    pub fn finish(g: *GlobalAsm) Error!void {
        try g.cg.asmLabelsDefined(&g.locals);
        g.cg.e.finish() catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.BranchOutOfRange => return g.cg.fail("asm branch out of range", .{}),
            error.AlignedCodeMoved => return g.cg.fail(asm_aligned_code_moved, .{}),
        };
    }
};

const asm_aligned_code_moved = "a conditional branch cannot reach its label (b.cond, cbz and cbnz reach 1 MiB, tbz and tbnz 32 KiB) in code that an assembler alignment directive pads; bs does not relax branches there yet";

/// The labels of one asm: GNU as local labels `0:` to `9:`, referenced as
/// `1f` (the next) and `1b` (the previous), and named labels (`loop:`,
/// `.Lloop:`), keyed by their names in the template.
const LocalLabels = struct {
    fwd: [10]?Encoder.Label = @splat(null),
    back: [10]?Encoder.Label = @splat(null),
    named: std.StringHashMapUnmanaged(Named) = .empty,
    /// The target's CPU with what the block's `.arch` and
    /// `.arch_extension` lines changed; null before the first.
    cpu: ?std.Target.Cpu = null,
    /// `.globl` and `.hidden` names, which a named label defines.
    globals: std.StringHashMapUnmanaged(Emit.AsmLabelFlags) = .empty,

    /// `line` is the asm line of the first branch to it, for the error
    /// when nothing defines it.
    const Named = struct { label: Encoder.Label, defined: bool, line: u32 = 0 };
};

/// Binds named label `name` to the current offset.
fn asmDefineLabel(cg: *CodeGen, locals: *LocalLabels, name: []const u8) Error!void {
    const gop = try locals.named.getOrPut(cg.gpa, name);
    if (!gop.found_existing) {
        gop.value_ptr.* = .{ .label = undefined, .defined = true };
        errdefer _ = locals.named.remove(name);
        gop.value_ptr.label = try cg.e.newLabel();
    } else if (gop.value_ptr.defined) {
        return cg.fail("asm label '{s}' is defined twice", .{name});
    }
    gop.value_ptr.defined = true;
    cg.e.bind(gop.value_ptr.label);
}

/// Named label `name` as a branch target, defined before or after.
fn asmNamedLabel(cg: *CodeGen, locals: *LocalLabels, name: []const u8) Error!Encoder.Label {
    const gop = try locals.named.getOrPut(cg.gpa, name);
    if (!gop.found_existing) {
        errdefer _ = locals.named.remove(name);
        gop.value_ptr.* = .{ .label = try cg.e.newLabel(), .defined = false, .line = cg.asm_line orelse 0 };
    }
    return gop.value_ptr.label;
}

/// Fails if the asm that ends here refers to a label it does not define.
fn asmLabelsDefined(cg: *CodeGen, locals: *const LocalLabels) Error!void {
    for (locals.fwd) |l| if (l != null) return cg.fail("asm refers to an undefined local label", .{});
    // The first one in the source, whatever the map's order.
    var first: ?struct { []const u8, u32 } = null;
    var it = locals.named.iterator();
    while (it.next()) |entry| {
        if (entry.value_ptr.defined) continue;
        if (first == null or entry.value_ptr.line < first.?[1]) first = .{ entry.key_ptr.*, entry.value_ptr.line };
    }
    const name, const line = first orelse return;
    if (cg.asm_line != null) cg.asm_line = line;
    return cg.fail("asm branches to '{s}', which is not a label this asm defines; bs resolves a label only in the asm that defines it, and does not resolve a symbol by name (pass it as an operand)", .{name});
}

/// `name:` at the start of `line`, a named label's definition.
fn asmLabelName(line: []const u8) ?[]const u8 {
    const colon = std.mem.findScalar(u8, line, ':') orelse return null;
    const name = line[0..colon];
    return if (isLabelName(name)) name else null;
}

fn isLabelName(name: []const u8) bool {
    if (name.len == 0 or std.ascii.isDigit(name[0])) return false;
    for (name) |c| if (!std.ascii.isAlphanumeric(c) and c != '_' and c != '.' and c != '$') return false;
    return true;
}

/// Whether instruction `mnemonic` ends in a label operand.
fn asmTakesLabel(mnemonic: []const u8) bool {
    for ([_][]const u8{ "b", "bl", "cbz", "cbnz", "tbz", "tbnz", "adr" }) |m| if (std.mem.eql(u8, mnemonic, m)) return true;
    return asmBranchCond(mnemonic) != null;
}

/// The condition of a conditional branch: `b.hi` or, as LLVM also reads
/// it, `bhi`.
fn asmBranchCond(mnemonic: []const u8) ?Cond {
    if (mnemonic.len < 3 or mnemonic[0] != 'b') return null;
    const name = mnemonic[@as(usize, 1) + @intFromBool(mnemonic[1] == '.') ..];
    if (std.mem.eql(u8, name, "cs")) return .hs;
    if (std.mem.eql(u8, name, "cc")) return .lo;
    return std.meta.stringToEnum(Cond, name);
}

/// The constant expressions of operands and directives: integers (`0x`
/// hexadecimal, `0b` binary, a leading `0` octal), parentheses, unary
/// `-`, `+` and `~`, and the binary operators below, with the precedence
/// LLVM's assembler gives them, which is GNU as's on ELF and its own on
/// Mach-O. 64-bit and wrapping.
const AsmExpr = struct {
    s: []const u8,
    i: usize = 0,
    macho: bool,

    const Op = enum { add, sub, mul, div, rem, shl, shr, @"and", @"or", xor };

    /// The value of all of `s`, or null if it is not such an expression.
    fn eval(s: []const u8, macho: bool) ?i64 {
        var p: AsmExpr = .{ .s = s, .macho = macho };
        const v = p.binary(1) orelse return null;
        p.skip();
        return if (p.i == s.len) v else null;
    }

    fn skip(p: *AsmExpr) void {
        while (p.i < p.s.len and (p.s[p.i] == ' ' or p.s[p.i] == '\t')) p.i += 1;
    }

    fn operator(p: *AsmExpr) ?struct { Op, u8, usize } {
        const rest = p.s[p.i..];
        if (rest.len == 0) return null;
        // ELF: `+ -`, then `| & ^`, then `* / % << >>`.
        // Mach-O: `| & ^`, then `<< >>`, then `+ -`, then `* / %`.
        const shift: u8 = if (p.macho) 2 else 4;
        if (std.mem.startsWith(u8, rest, "<<")) return .{ .shl, shift, 2 };
        if (std.mem.startsWith(u8, rest, ">>")) return .{ .shr, shift, 2 };
        const additive: u8 = if (p.macho) 3 else 1;
        const bitwise: u8 = if (p.macho) 1 else 2;
        return switch (rest[0]) {
            '+' => .{ .add, additive, 1 },
            '-' => .{ .sub, additive, 1 },
            '|' => .{ .@"or", bitwise, 1 },
            '&' => .{ .@"and", bitwise, 1 },
            '^' => .{ .xor, bitwise, 1 },
            '*' => .{ .mul, 4, 1 },
            '/' => .{ .div, 4, 1 },
            '%' => .{ .rem, 4, 1 },
            else => null,
        };
    }

    fn binary(p: *AsmExpr, min: u8) ?i64 {
        var lhs = p.primary() orelse return null;
        while (true) {
            p.skip();
            const op, const prec, const len = p.operator() orelse return lhs;
            if (prec < min) return lhs;
            p.i += len;
            const rhs = p.binary(prec + 1) orelse return null;
            lhs = switch (op) {
                .add => lhs +% rhs,
                .sub => lhs -% rhs,
                .mul => lhs *% rhs,
                .div => if (rhs == 0 or (rhs == -1 and lhs == std.math.minInt(i64))) return null else @divTrunc(lhs, rhs),
                .rem => if (rhs == 0 or (rhs == -1 and lhs == std.math.minInt(i64))) return null else @rem(lhs, rhs),
                .shl => if (rhs < 0 or rhs > 63) return null else lhs << @intCast(rhs),
                // Logical, as LLVM shifts.
                .shr => if (rhs < 0 or rhs > 63) return null else @bitCast(@as(u64, @bitCast(lhs)) >> @intCast(rhs)),
                .@"and" => lhs & rhs,
                .@"or" => lhs | rhs,
                .xor => lhs ^ rhs,
            };
        }
    }

    fn primary(p: *AsmExpr) ?i64 {
        p.skip();
        if (p.i == p.s.len) return null;
        const c = p.s[p.i];
        switch (c) {
            '-', '+', '~' => {
                p.i += 1;
                const v = p.primary() orelse return null;
                return switch (c) {
                    '-' => 0 -% v,
                    '~' => ~v,
                    else => v,
                };
            },
            '(' => {
                p.i += 1;
                const v = p.binary(1) orelse return null;
                p.skip();
                if (p.i == p.s.len or p.s[p.i] != ')') return null;
                p.i += 1;
                return v;
            },
            '0'...'9' => {
                const start = p.i;
                while (p.i < p.s.len and std.ascii.isAlphanumeric(p.s[p.i])) p.i += 1;
                const digits = p.s[start..p.i];
                if (std.ascii.startsWithIgnoreCase(digits, "0o")) return null;
                // 64-bit patterns such as 0xffffffffffffffff are negative values.
                const v: u64 = if (digits.len > 1 and digits[0] == '0' and std.ascii.isDigit(digits[1]))
                    std.fmt.parseInt(u64, digits[1..], 8) catch return null
                else
                    std.fmt.parseInt(u64, digits, 0) catch return null;
                return @bitCast(v);
            },
            else => return null,
        }
    }
};

fn asmConst(cg: *CodeGen, tok: []const u8) ?i64 {
    return AsmExpr.eval(tok, cg.emit.zcu.ip.target == .aarch64_macos);
}

/// Assembles `line` if it is an alignment directive: `.p2align n` and
/// `.align n` (to `1 << n` bytes) or `.balign n` (to `n`), then
/// optionally `, , max`, the most padding to add. Pads with nops.
fn asmAlign(cg: *CodeGen, line: []const u8) Error!bool {
    const eql = std.mem.eql;
    const sp = std.mem.findAny(u8, line, " \t") orelse line.len;
    const directive = line[0..sp];
    const log2 = eql(u8, directive, ".p2align") or eql(u8, directive, ".align");
    if (!log2 and !eql(u8, directive, ".balign")) return false;
    if (cg.global_asm != null) return cg.fail("bs does not support '{s}' after the start of container-level assembly yet", .{line});
    var args = std.mem.splitScalar(u8, line[sp..], ',');
    const n = cg.asmConst(args.first()) orelse return cg.fail("bad alignment in '{s}'", .{line});
    const fill = std.mem.trim(u8, args.next() orelse "", " \t");
    const max_tok = std.mem.trim(u8, args.next() orelse "", " \t");
    if (args.next() != null) return cg.fail("bad alignment in '{s}'", .{line});
    if (fill.len != 0) return cg.fail("bs pads code with nops only, not with the fill value of '{s}'", .{line});
    const alignment: std.mem.Alignment = if (log2)
        if (n >= 0 and n < 16) @fromBackingInt(@intCast(n)) else return cg.fail("bad alignment in '{s}'", .{line})
    else if (n > 0 and n <= 1 << 15 and std.math.isPowerOfTwo(n)) .fromByteUnits(@intCast(n)) else return cg.fail("bad alignment in '{s}'", .{line});
    if (max_tok.len != 0 or std.mem.count(u8, line, ",") == 2) {
        const max = cg.asmConst(max_tok) orelse return cg.fail("bad alignment in '{s}'", .{line});
        if (max < 1) return cg.fail("the most padding '{s}' allows is less than 1 byte, which upstream's assembler (LLVM) rejects", .{line});
        const at = cg.e.code.items.len;
        if (alignment.forward(at) - at > max) return true;
    }
    try cg.e.alignTo(alignment);
    return true;
}

fn assemble(cg: *CodeGen, source: []const u8, names: *const std.StringHashMapUnmanaged(AsmArg)) Error!void {
    var locals: LocalLabels = .{};
    defer locals.named.deinit(cg.gpa);
    defer locals.globals.deinit(cg.gpa);
    var source_lines = std.mem.tokenizeScalar(u8, source, '\n');
    var counted: usize = 0;
    while (source_lines.next()) |source_line| {
        const start = source_line.ptr - source.ptr;
        cg.asm_line.? += @intCast(std.mem.count(u8, source[counted..start], "\n"));
        counted = start;
        var code = source_line;
        if (std.mem.find(u8, code, "//")) |i| code = code[0..i];
        // LLVM's Mach-O assembler starts a comment at `;` and separates
        // statements with `%%`, which a template writes `%%%%`; its ELF
        // one separates them with `;`.
        const macho = cg.emit.zcu.ip.target == .aarch64_macos;
        if (macho) if (std.mem.findScalar(u8, code, ';')) |i| {
            code = code[0..i];
        };
        var statements = std.mem.tokenizeSequence(u8, code, if (macho) "%%%%" else ";");
        while (statements.next()) |raw| try cg.assembleStatement(std.mem.trim(u8, raw, " \t\r"), names, &locals);
    }
    try cg.asmCrossLabels(&locals);
    try cg.asmLabelsDefined(&locals);
}

/// A named label of a function's inline assembly, at its offset once the
/// code is final (`Emit.defineAsmLabel`).
const AsmDef = struct { name: []const u8, label: Encoder.Label, flags: Emit.AsmLabelFlags };

/// Publishes the named labels the function's own assembly block defines,
/// and turns branches to the ones it does not into relocations against
/// the symbol of that name, which another function's assembly, an export,
/// or a library defines, as LLVM assembles all of a module's assembly as
/// one file.
fn asmCrossLabels(cg: *CodeGen, locals: *LocalLabels) Error!void {
    const target = cg.emit.zcu.ip.target;
    var it = locals.named.iterator();
    while (it.next()) |entry| {
        const raw = entry.key_ptr.*;
        const name = Emit.asmSymbolName(target, raw);
        if (entry.value_ptr.defined) {
            if (cg.dbg_open.items.len != 0) continue;
            const flags = locals.globals.get(raw) orelse Emit.AsmLabelFlags{};
            try cg.asm_defs.append(cg.gpa, .{ .name = try cg.emit.allocator().dupe(u8, name), .label = entry.value_ptr.label, .flags = flags });
            continue;
        }
        if (cg.asm_line != null) cg.asm_line = entry.value_ptr.line;
        _ = try cg.emit.useExtern(name, false);
        if (!try cg.e.labelToSym(entry.value_ptr.label, Emit.externAddrKey(name)))
            return cg.fail("asm takes the address of '{s}', which is not a label this asm defines; bs resolves a label's address only in the asm that defines it (pass it as an operand)", .{raw});
        entry.value_ptr.defined = true;
        cg.asm_extern_labels = true;
    }
    var g = locals.globals.iterator();
    while (g.next()) |entry| {
        const d = locals.named.get(entry.key_ptr.*);
        if (d == null or !entry.value_ptr.global) return cg.fail("bs supports '.globl' and '.hidden' in inline assembly only for a label the block defines ('{s}')", .{entry.key_ptr.*});
    }
}

/// `tok` as a shift or extension: its name, any case, then an amount,
/// with or without `#`, which extensions may leave out.
fn parseModifier(tok: []const u8) ?AsmOperand {
    const sp = std.mem.findAny(u8, tok, " \t#") orelse tok.len;
    if (sp != 3 and sp != 4) return null;
    var buf: [4]u8 = undefined;
    const name = std.ascii.lowerString(&buf, tok[0..sp]);
    const msl = std.mem.eql(u8, name, "msl");
    const op: Modifier = if (msl) .lsl else std.meta.stringToEnum(Modifier, name) orelse return null;
    var amount_tok = std.mem.trim(u8, tok[sp..], " \t");
    if (amount_tok.len == 0) return if (msl) null else .{ .modifier = .{ .op = op, .amount = null } };
    if (amount_tok[0] == '#') amount_tok = std.mem.trimStart(u8, amount_tok[1..], " \t");
    for (amount_tok) |c| if (!std.ascii.isAlphanumeric(c)) return null;
    const amount = std.fmt.parseInt(u8, amount_tok, 0) catch return null;
    return if (msl) .{ .msl = amount } else .{ .modifier = .{ .op = op, .amount = amount } };
}

/// A SIMD register written as `v3`, `q3`, `d3`, `s3`, `h3` or `b3`,
/// optionally with an arrangement (`v3.4s`).
fn parseVReg(tok: []const u8) ?AsmOperand {
    if (tok.len < 2) return null;
    const kind = VKind.of(tok[0]) orelse return null;
    const dot = std.mem.findScalar(u8, tok, '.') orelse tok.len;
    const n = asm_sve.regNumber(tok[1..dot]) orelse return null;
    if (kind == .v and tok.len - dot >= 5 and tok[dot + 2] == '[' and tok[tok.len - 1] == ']') {
        const log2 = std.mem.findScalar(u8, "bhsd", std.ascii.toLower(tok[dot + 1])) orelse return null;
        const index = std.fmt.parseInt(u8, tok[dot + 3 .. tok.len - 1], 10) catch return null;
        return .{ .velem = .{ .reg = @fromBackingInt(n), .log2 = @intCast(log2), .index = index } };
    }
    const arr: ?Arrangement = if (dot == tok.len) null else Arrangement.parse(tok[dot + 1 ..]) orelse return null;
    return .{ .vreg = .{ .reg = @fromBackingInt(n), .kind = kind, .arr = arr } };
}

fn assembleStatement(cg: *CodeGen, line_in: []const u8, names: *const std.StringHashMapUnmanaged(AsmArg), locals: *LocalLabels) Error!void {
    var line = line_in;
    while (true) {
        if (line.len >= 2 and std.ascii.isDigit(line[0]) and line[1] == ':') {
            const n = line[0] - '0';
            const label = locals.fwd[n] orelse try cg.e.newLabel();
            cg.e.bind(label);
            locals.fwd[n] = null;
            locals.back[n] = label;
            line = std.mem.trim(u8, line[2..], " \t");
        } else if (asmLabelName(line)) |name| {
            try cg.asmDefineLabel(locals, name);
            line = std.mem.trim(u8, line[name.len + 1 ..], " \t");
        } else break;
    }
    if (line.len == 0) return;
    if (line[0] == '.') {
        if (std.mem.eql(u8, line, ".cfi_undefined lr") or std.mem.eql(u8, line, ".cfi_undefined x30")) {
            cg.outermost_frame = true;
            return;
        }
        if (try cg.asmAlign(line)) return;
        // `.arch armv8-a+sve` and `.arch_extension aes`: features for the
        // rest of the block, whatever the CPU. `.arch` also takes SVE away
        // unless it names it; the other features that upstream then takes
        // from the architecture alone stay the CPU's.
        if (std.mem.startsWith(u8, line, ".arch ") or std.mem.startsWith(u8, line, ".arch\t")) {
            try cg.asmExtension(locals, "nosve", line);
            var it = std.mem.splitScalar(u8, line, '+');
            _ = it.first();
            while (it.next()) |ext| try cg.asmExtension(locals, ext, line);
            return;
        }
        inline for (.{ ".globl", ".global", ".hidden" }) |d| if (std.mem.startsWith(u8, line, d) and line.len > d.len and (line[d.len] == ' ' or line[d.len] == '\t')) {
            if (cg.global_asm != null) break;
            const name = std.mem.trim(u8, line[d.len..], " \t");
            if (!isLabelName(name)) return cg.fail("bad symbol in '{s}'", .{line});
            const gop = try locals.globals.getOrPut(cg.gpa, name);
            if (!gop.found_existing) gop.value_ptr.* = .{};
            if (comptime std.mem.eql(u8, d, ".hidden")) gop.value_ptr.hidden = true else gop.value_ptr.global = true;
            return;
        };
        if (std.mem.startsWith(u8, line, ".arch_extension")) {
            return cg.asmExtension(locals, std.mem.trim(u8, line[".arch_extension".len..], " \t"), line);
        }
        return cg.fail("bs does not support the assembler directive '{s}' yet", .{line});
    }
    const sp = std.mem.findAny(u8, line, " \t") orelse line.len;
    const mnemonic = line[0..sp];
    const cpu = if (locals.cpu) |*c| c else &cg.emit.zcu.cpu;
    {
        var msg: []const u8 = "";
        var buf: [128]u8 = undefined;
        const text = if (asm_sve.Kind.of(mnemonic) != null) try cg.asmNamedRegs(line[sp..], names, locals, &buf) else line[sp..];
        const word = asm_sve.encode(mnemonic, text, cpu.has(.aarch64, .sve), &msg) catch |err| switch (err) {
            error.AsmUnsupported => return cg.asmUnsupported(line),
            error.AsmInvalid => return cg.fail("inline assembly: {s}: '{s}'", .{ msg, line }),
        };
        if (word) |w| return cg.e.raw(w);
    }
    var operands: [6]AsmOperand = undefined;
    var n: usize = 0;
    var it: asm_sve.Operands = .init(line[sp..]);
    while (it.next()) |tok| : (n += 1) {
        if (n == operands.len) return cg.fail("asm instruction with too many operands: '{s}'", .{line});
        operands[n] = try cg.asmOperand(tok, names, locals, line);
    }
    // A post-index immediate follows the memory operand.
    if (n >= 2 and operands[n - 2] == .mem and operands[n - 1] == .imm and std.mem.find(u8, line, "]!") == null) {
        const m = operands[n - 2].mem.mem;
        if (m.offset != .imm or m.offset.imm != 0) return cg.fail("bad post-indexed operand: '{s}'", .{line});
        const post = std.math.cast(i32, operands[n - 1].imm) orelse return cg.fail("asm memory offset out of range: '{s}'", .{line});
        operands[n - 2] = .{ .mem = .{ .mem = .{ .base = m.base, .offset = .{ .post = post } } } };
        n -= 1;
    }
    // A bare word where the instruction branches is a named label.
    if (n > 0 and operands[n - 1] == .name and isLabelName(operands[n - 1].name) and asmTakesLabel(mnemonic)) {
        const label = try cg.asmNamedLabel(locals, operands[n - 1].name);
        operands[n - 1] = .{ .label = label };
    }
    try cg.asmInst(cpu, mnemonic, operands[0..n], line);
}

/// Adds LLVM's extension `ext` and what it implies to the block's CPU, or
/// for `no<name>` removes it and what needs it.
fn asmExtension(cg: *CodeGen, locals: *LocalLabels, ext: []const u8, line: []const u8) Error!void {
    const Feature = std.Target.aarch64.Feature;
    // Those whose name is not std's.
    const renamed: std.StaticStringMap(Feature) = .initComptime(.{
        .{ "fp", .fp_armv8 },       .{ "simd", .neon },         .{ "fp16", .fullfp16 },
        .{ "rdma", .rdm },          .{ "jscvt", .jsconv },      .{ "fcma", .complxnum },
        .{ "compnum", .complxnum }, .{ "predres2", .specres2 }, .{ "memtag", .mte },
        .{ "rng", .rand },          .{ "profile", .spe },
    });
    const remove = std.ascii.startsWithIgnoreCase(ext, "no");
    const name = if (remove) ext[2..] else ext;
    var buf: [32]u8 = undefined;
    const feature = renamed.get(name) orelse feature: {
        if (name.len > buf.len) break :feature null;
        _ = std.mem.replace(u8, name, "-", "_", &buf);
        break :feature std.meta.stringToEnum(Feature, buf[0..name.len]);
    } orelse return cg.fail("inline assembly: unsupported architectural extension '{s}': '{s}'", .{ name, line });

    if (locals.cpu == null) locals.cpu = cg.emit.zcu.cpu;
    const set = &locals.cpu.?.features;
    const all = &std.Target.aarch64.all_features;
    if (!remove) {
        set.addFeature(@backingInt(feature));
        return set.populateDependencies(all);
    }
    set.removeFeature(@backingInt(feature));
    var changed = true;
    while (changed) {
        changed = false;
        for (all, 0..) |f, k| if (set.isEnabled(@intCast(k)) and !set.isSuperSetOf(f.dependencies)) {
            set.removeFeature(@intCast(k));
            changed = true;
        };
    }
}

/// `text` with each `%[name]` that is a general register or an immediate
/// written out, for `asm_sve`, which reads text. Others stay as they are.
fn asmNamedRegs(cg: *CodeGen, text: []const u8, names: *const std.StringHashMapUnmanaged(AsmArg), locals: *LocalLabels, buf: []u8) Error![]const u8 {
    var w: Io.Writer = .fixed(buf);
    var rest = text;
    while (std.mem.findScalar(u8, rest, '%')) |at| {
        const end = (std.mem.findScalarPos(u8, rest, at, ']') orelse break) + 1;
        const op = try cg.asmOperand(rest[at..end], names, locals, text);
        w.writeAll(rest[0..at]) catch return cg.asmUnsupported(text);
        (switch (op) {
            .reg => |r| w.print("{t}{d}", .{ r.width, @backingInt(r.reg) }),
            .imm => |v| w.print("{d}", .{v}),
            .mem => |m| w.print("[x{d}]", .{@backingInt(m.mem.base)}),
            else => w.writeAll(rest[at..end]),
        }) catch return cg.asmUnsupported(text);
        rest = rest[end..];
    }
    w.writeAll(rest) catch return cg.asmUnsupported(text);
    return w.buffered();
}

fn asmOperand(cg: *CodeGen, tok: []const u8, names: *const std.StringHashMapUnmanaged(AsmArg), locals: *LocalLabels, line: []const u8) Error!AsmOperand {
    if (tok.len == 0) return cg.fail("inline assembly: an operand is missing at a comma: '{s}'", .{line});
    if (tok[0] == '[') {
        const close = std.mem.findScalarLast(u8, tok, ']') orelse return cg.fail("bad asm memory operand: '{s}'", .{line});
        const inner = tok[1..close];
        const after = std.mem.trimStart(u8, tok[close + 1 ..], " \t");
        const pre = std.mem.eql(u8, after, "!");
        if (after.len != 0 and !pre) return cg.fail("bad asm memory operand: '{s}'", .{line});
        var it = std.mem.splitScalar(u8, inner, ',');
        const base_tok = std.mem.trim(u8, it.first(), " \t");
        const base = switch (try cg.asmOperand(base_tok, names, locals, line)) {
            .reg => |r| if (r.width == .x and r.reg != .zr) r.reg else return cg.fail("bad asm memory base (an x register or sp): '{s}'", .{line}),
            else => return cg.fail("bad asm memory base: '{s}'", .{line}),
        };
        var off: i64 = 0;
        var offset_written = false;
        if (it.next()) |off_tok| switch (try cg.asmOperand(std.mem.trim(u8, off_tok, " \t"), names, locals, line)) {
            .imm => |v| {
                if (it.next() != null) return cg.fail("bad asm memory operand: '{s}'", .{line});
                off = v;
                offset_written = true;
            },
            .reg => |r| {
                // `[base, xm]`, `[base, xm, lsl #n]`, `[base, wm, uxtw #n]`.
                var index: Encoder.Mem.Index = .{ .reg = r.reg };
                var shift: ?u8 = null;
                if (it.next()) |mod_tok| {
                    const m = switch (try cg.asmOperand(std.mem.trim(u8, mod_tok, " \t"), names, locals, line)) {
                        .modifier => |m| m,
                        else => return cg.fail("bad asm memory operand: '{s}'", .{line}),
                    };
                    index.extend = switch (m.op) {
                        .lsl => .lsl,
                        .uxtw => .uxtw,
                        .sxtw => .sxtw,
                        .sxtx => .sxtx,
                        else => return cg.fail("inline assembly: an index register is shifted by 'lsl' or extended by 'uxtw', 'sxtw' or 'sxtx': '{s}'", .{line}),
                    };
                    if (m.op == .lsl and m.amount == null) return cg.fail("bad asm memory operand: '{s}'", .{line});
                    shift = m.amount;
                }
                const width: Encoder.Width = if (index.extend == .uxtw or index.extend == .sxtw) .w else .x;
                if (pre or it.next() != null or r.reg == .sp) return cg.fail("bad asm memory operand: '{s}'", .{line});
                if (r.width != width) return cg.fail("inline assembly: an index register is an x register, or a w register extended by 'uxtw' or 'sxtw': '{s}'", .{line});
                return .{ .mem = .{ .mem = .{ .base = base, .offset = .{ .index = index } }, .shift = shift } };
            },
            else => return cg.fail("bad asm memory offset: '{s}'", .{line}),
        };
        if (pre and !offset_written) return cg.fail("inline assembly: '!' writes back an address with an offset: '{s}'", .{line});
        const o: i32 = std.math.cast(i32, off) orelse return cg.fail("asm memory offset out of range: '{s}'", .{line});
        return .{ .mem = .{ .mem = .{ .base = base, .offset = if (pre) .{ .pre = o } else .{ .imm = o } }, .offset_written = offset_written } };
    }
    if (tok[0] == '#') {
        const rest = std.mem.trimStart(u8, tok[1..], " \t");
        if (rest.len != 0 and rest[0] != '#') {
            const op = try cg.asmOperand(rest, names, locals, line);
            if (op == .imm or op == .fimm) return op;
        }
        return cg.fail("bad asm immediate: '{s}'", .{line});
    }
    if (tok[0] == '{') return cg.asmRegList(tok, names, locals, line);
    if (tok[0] == '%') {
        // `%[name]` or `%[name:w]`: the modifier picks the width, x or w
        // of a general register and q to b of a SIMD one. A SIMD operand's
        // arrangement or element may follow (`%[name].16b`,
        // `%[name].s[0]`), read as a register's is.
        const close = std.mem.findScalar(u8, tok, ']') orelse return cg.fail("bad asm operand '{s}'", .{tok});
        if (tok[1] != '[') return cg.fail("bad asm operand '{s}'", .{tok});
        var name = tok[2..close];
        var modifier: []const u8 = "";
        if (std.mem.findScalar(u8, name, ':')) |colon| {
            modifier = name[colon + 1 ..];
            name = name[0..colon];
        }
        if (modifier.len > 1 or (modifier.len == 1 and std.mem.findScalar(u8, "xwqdshb", modifier[0]) == null)) return cg.fail("asm operand modifier '{s}'", .{tok});
        const general = modifier.len == 0 or modifier[0] == 'x' or modifier[0] == 'w';
        const arg = names.get(name) orelse return cg.fail("unknown asm operand '{s}'", .{tok});
        const suffix = tok[close + 1 ..];
        if (arg == .vreg) {
            if (modifier.len == 1 and general) return cg.fail("asm operand modifier '{s}' on a SIMD register", .{tok});
            var buf: [32]u8 = undefined;
            const text = std.mem.print(&buf, "{s}{d}{s}", .{ if (modifier.len == 0) "v" else modifier, @backingInt(arg.vreg), suffix }) catch return cg.fail("bad asm operand '{s}'", .{tok});
            return parseVReg(text) orelse cg.fail("bad asm operand '{s}'", .{tok});
        }
        if (suffix.len != 0) return cg.fail("bad asm operand '{s}'", .{tok});
        return switch (arg) {
            .reg => |r| if (general) .{ .reg = .{ .reg = r, .width = if (modifier.len == 1 and modifier[0] == 'w') .w else .x } } else cg.fail("asm operand modifier '{s}' on a general register", .{tok}),
            .imm => |v| .{ .imm = v },
            .mem => |r| .{ .mem = .{ .mem = .{ .base = r } } },
            .sym => |x| .{ .sym = .{ .key = x.key, .off = x.off } },
            .vreg => unreachable,
        };
    }
    if (std.mem.eql(u8, tok, ".")) {
        const l = try cg.e.newLabel();
        cg.e.bind(l);
        return .{ .label = l };
    }
    if (tok.len == 2 and std.ascii.isDigit(tok[0]) and (tok[1] == 'f' or tok[1] == 'b')) {
        const n = tok[0] - '0';
        if (tok[1] == 'b') return .{ .label = locals.back[n] orelse return cg.fail("asm refers to an undefined local label: '{s}'", .{line}) };
        if (locals.fwd[n] == null) locals.fwd[n] = try cg.e.newLabel();
        return .{ .label = locals.fwd[n].? };
    }
    if (parseReg(tok)) |r| return .{ .reg = r };
    if (parseVReg(tok)) |v| return v;
    if (parseModifier(tok)) |m| return m;
    if (std.mem.findScalar(u8, "-+~(", tok[0]) != null or std.ascii.isDigit(tok[0]) or (tok[0] == '.' and tok.len > 1 and std.ascii.isDigit(tok[1]))) {
        if (cg.asmConst(tok)) |v| return .{ .imm = v };
        // A fraction or an exponent: floating point, which LLVM reads
        // without a plus sign.
        if (tok[0] != '+' and std.mem.findAny(u8, tok, ".eE") != null) if (std.fmt.parseFloat(f64, tok)) |v| return .{ .fimm = v } else |_| {};
        return cg.fail("bad asm immediate '{s}'", .{tok});
    }
    return .{ .name = tok };
}

/// A list of SIMD registers: `{v1.16b, v2.16b}`, `{v1.16b-v4.16b}`,
/// `{%[t].16b}`, in Apple's syntax `{v1, v2}`, or one element of each
/// (`{v1.b, v2.b}[5]`).
fn asmRegList(cg: *CodeGen, tok: []const u8, names: *const std.StringHashMapUnmanaged(AsmArg), locals: *LocalLabels, line: []const u8) Error!AsmOperand {
    const close = std.mem.findScalar(u8, tok, '}') orelse return cg.asmBadList(line);
    // The index of the elements, after the list.
    const after = std.mem.trim(u8, tok[close + 1 ..], " \t");
    const index: ?u8 = if (after.len == 0) null else index: {
        if (after.len < 3 or after[0] != '[' or after[after.len - 1] != ']') return cg.asmBadList(line);
        break :index std.fmt.parseInt(u8, std.mem.trim(u8, after[1 .. after.len - 1], " \t"), 10) catch return cg.asmBadList(line);
    };
    const Item = struct { reg: VReg, arr: ?Arrangement, log2: ?u2 };
    var first: ?Item = null;
    var len: u32 = 0;
    var it = std.mem.splitScalar(u8, tok[1..close], ',');
    var ranged = false;
    while (it.next()) |part| {
        // `v1.16b-v4.16b` is the registers from the first to the last,
        // and then the whole list.
        var ends = std.mem.splitScalar(u8, part, '-');
        var range: [2]Item = undefined;
        var count: usize = 0;
        while (ends.next()) |untrimmed| : (count += 1) {
            const r = std.mem.trim(u8, untrimmed, " \t");
            if (count == 2 or r.len == 0) return cg.asmBadList(line);
            range[count] = item: {
                // An element's size alone (`v1.b`), with an index.
                if (index != null) if (std.mem.findScalarLast(u8, r, '.')) |dot| if (dot + 2 == r.len) {
                    const log2 = std.mem.findScalar(u8, "bhsd", std.ascii.toLower(r[dot + 1])) orelse return cg.asmBadList(line);
                    switch (try cg.asmOperand(r[0..dot], names, locals, line)) {
                        .vreg => |v| if (v.kind == .v and v.arr == null) break :item .{ .reg = v.reg, .arr = null, .log2 = @intCast(log2) },
                        else => {},
                    }
                    return cg.asmBadList(line);
                };
                switch (try cg.asmOperand(r, names, locals, line)) {
                    .vreg => |v| if (v.kind == .v) break :item .{ .reg = v.reg, .arr = v.arr, .log2 = null },
                    else => {},
                }
                return cg.asmBadList(line);
            };
        }
        const from = range[0];
        const through: u32 = if (count == 2) (@as(u32, @backingInt(range[1].reg)) + 32 - @backingInt(from.reg)) % 32 + 1 else 1;
        if (count == 2 and (range[1].arr != from.arr or range[1].log2 != from.log2 or through == 1 or first != null)) return cg.asmBadList(line);
        if (ranged) return cg.asmBadList(line);
        ranged = count == 2;
        if (first) |f| {
            if (@backingInt(from.reg) != (@as(u32, @backingInt(f.reg)) + len) % 32 or from.arr != f.arr or from.log2 != f.log2)
                return cg.asmBadList(line);
        } else first = from;
        len += through;
        if (len > 4) return cg.asmBadList(line);
    }
    const f = first orelse return cg.asmBadList(line);
    // An index names elements, which have a size and no count.
    if (index != null and f.log2 == null and f.arr != null) return cg.asmBadList(line);
    return .{ .vlist = .{
        .first = f.reg,
        .len = @intCast(len),
        .arr = f.arr,
        .elem = if (index) |n| if (f.log2) |log2| .{ .log2 = log2, .index = n } else return cg.fail("bs does not support an indexed register list without the elements' size yet: '{s}'", .{line}) else null,
    } };
}

fn asmBadList(cg: *CodeGen, line: []const u8) Error {
    return cg.fail("inline assembly: a register list is one to four consecutive SIMD registers of one arrangement ('{{v1.16b, v2.16b}}', '{{v1.16b-v4.16b}}'), or one element of each ('{{v1.b, v2.b}}[3]'): '{s}'", .{line});
}

fn asmUnsupported(cg: *CodeGen, line: []const u8) Error {
    return cg.fail("bs does not support this inline assembly instruction yet: '{s}'", .{line});
}

/// The error for operands LLVM calls unpredictable and rejects.
fn asmUnpredictable(cg: *CodeGen, what: []const u8, line: []const u8) Error {
    return cg.fail("inline assembly: {s}, which is unpredictable: '{s}'", .{ what, line });
}

/// Operand `i`, a general register of `width` where register 31 is zr.
fn asmZr(cg: *CodeGen, ops: []const AsmOperand, i: usize, width: Encoder.Width, line: []const u8) Error!Reg {
    if (i >= ops.len or ops[i] != .reg or ops[i].reg.width != width) return cg.asmUnsupported(line);
    return if (ops[i].reg.reg == .sp) cg.asmBadSp(line) else ops[i].reg.reg;
}

fn asmBadZr(cg: *CodeGen, line: []const u8) Error {
    return cg.fail("inline assembly: zr is not a valid operand there (register 31 is sp in that position): '{s}'", .{line});
}

fn asmBadSp(cg: *CodeGen, line: []const u8) Error {
    return cg.fail("inline assembly: sp is not a valid operand there (register 31 is zr in that position): '{s}'", .{line});
}

/// An add or sub `op` (also cmp, cmn, neg and negs) with last operands
/// `ops`. Register 31 is sp as the destination of the immediate and extended
/// forms that set no flags, and as their first source, else zr.
fn asmAdd(cg: *CodeGen, op: Encoder.AddOp, width: Encoder.Width, d: Reg, n: Reg, ops: []const AsmOperand, line: []const u8) Error!void {
    const flags = op == .adds or op == .subs;
    if (d == .sp and flags) return cg.asmBadSp(line);
    // A negative immediate is a positive one of the opposite instruction.
    if (ops.len == 1 and ops[0] == .imm and ops[0].imm < 0 and ops[0].imm > -1 << 24) {
        const opposite: Encoder.AddOp = switch (op) {
            .add => .sub,
            .sub => .add,
            .adds => .subs,
            .subs => .adds,
        };
        return cg.asmAdd(opposite, width, d, n, &.{.{ .imm = -ops[0].imm }}, line);
    }
    const rhs = try cg.asmAddOperand(width, d == .sp or n == .sp, ops, line);
    if (rhs != .reg and (n == .zr or d == .zr and !flags)) return cg.asmBadZr(line);
    return cg.e.addSub(op, width, d, n, rhs);
}

/// The last operand of an add or sub: an immediate below 4096, shifted left
/// by 0 or 12 or written as the shifted value; a register, shifted by lsl, lsr
/// or asr; or a register extended and shifted left by 0 to 4. `width` is
/// the instruction's, `sp` whether it names sp, where `lsl` is `uxtx` (or
/// `uxtw`), as assemblers read it. Errors as upstream's assembler (LLVM)
/// rejects the operand.
fn asmAddOperand(cg: *CodeGen, width: Encoder.Width, sp: bool, ops: []const AsmOperand, line: []const u8) Error!Encoder.AddOperand {
    if (ops.len > 2 or (ops.len == 2 and ops[1] != .modifier)) return cg.asmUnsupported(line);
    const mod = if (ops.len == 2) ops[1].modifier else null;
    switch (ops[0]) {
        .imm => |v| {
            const m = mod orelse {
                if (v < 0 or v >= 1 << 24 or (v >= 4096 and v & 0xfff != 0)) return cg.fail("inline assembly: an add or sub immediate is 0 to 4095, or a multiple of 4096 up to 0xfff000: '{s}'", .{line});
                return .{ .imm = @intCast(v) };
            };
            if (v < 0 or v >= 4096) return cg.asmUnsupported(line);
            if (m.op != .lsl or m.amount == null or (m.amount != 0 and m.amount != 12)) return cg.fail("inline assembly: an add or sub immediate shifts by 'lsl #0' or 'lsl #12': '{s}'", .{line});
            return .{ .imm = @as(u32, @intCast(v)) << @intCast(m.amount.?) };
        },
        .reg => |r| {
            if (r.reg == .sp) return cg.asmBadSp(line);
            const m = mod orelse {
                if (r.width != width) return cg.fail("inline assembly: {s} register among {t} registers needs an extension such as 'uxtw': '{s}'", .{ if (r.width == .x) "an x" else "a w", width, line });
                if (sp) return .{ .extended = .{ .reg = r.reg, .extend = if (width == .x) .uxtx else .uxtw, .amount = 0 } };
                return .r(r.reg);
            };
            const k = @backingInt(m.op);
            if (k < @backingInt(Modifier.uxtb)) {
                if (sp) {
                    // The extended form: lsl is uxtx (uxtw for w registers).
                    if (m.op != .lsl or m.amount == null or m.amount.? > 4 or r.width != width) return cg.fail("inline assembly: with sp, a register shifts by 'lsl' 0 to 4 only: '{s}'", .{line});
                    return .{ .extended = .{ .reg = r.reg, .extend = if (width == .x) .uxtx else .uxtw, .amount = @intCast(m.amount.?) } };
                }
                if (m.op == .ror or m.amount == null or m.amount.? >= width.bits() or r.width != width)
                    return cg.fail("inline assembly: an add or sub register shifts by 'lsl', 'lsr' or 'asr' 0 to {d}: '{s}'", .{ width.bits() - 1, line });
                return .{ .reg = .{ .reg = r.reg, .shift = @fromBackingInt(@intCast(k)), .amount = @intCast(m.amount.?) } };
            }
            const ext: Encoder.Extend = @fromBackingInt(@intCast(k - @backingInt(Modifier.uxtb)));
            // An x register for uxtx and sxtx of x registers, else w.
            const reg_width: Encoder.Width = if (width == .x and (ext == .uxtx or ext == .sxtx)) .x else .w;
            if ((m.amount orelse 0) > 4 or r.width != reg_width) return cg.fail("inline assembly: '{t}' here extends {s} register, shifted left by 0 to 4: '{s}'", .{ m.op, if (reg_width == .x) "an x" else "a w", line });
            return .{ .extended = .{ .reg = r.reg, .extend = ext, .amount = @intCast(m.amount orelse 0) } };
        },
        else => return cg.asmUnsupported(line),
    }
}

/// Whether `v` is a value of a register of `width`, signed or not.
fn asmFits(width: Encoder.Width, v: i64) bool {
    return width == .x or v >> 32 == 0 or v >> 32 == -1;
}

/// A logical instruction `op` (also tst and mvn) with last operands `ops`:
/// a bitmask immediate (inverted for bic, bics, orn and eon, as their
/// aliases of and, ands, orr and eor), or a register shifted by lsl, lsr,
/// asr or ror.
fn asmLogic(cg: *CodeGen, op: Encoder.LogicOp, width: Encoder.Width, d: Reg, n: Reg, ops: []const AsmOperand, line: []const u8) Error!void {
    if (ops.len > 2 or (ops.len == 2 and ops[1] != .modifier)) return cg.asmUnsupported(line);
    // Only the immediate forms other than ands write sp, and none reads it.
    if (n == .sp or (d == .sp and (ops[0] != .imm or op == .ands or op == .bics))) return cg.asmBadSp(line);
    switch (ops[0]) {
        .imm => |v| {
            if (ops.len != 1) return cg.asmUnsupported(line);
            if (d == .zr and op != .ands and op != .bics) return cg.asmBadZr(line);
            const inverts = @backingInt(op) >= 4;
            const bits: u64 = if (inverts) ~@as(u64, @bitCast(v)) else @bitCast(v);
            const imm = if (width == .w) bits & 0xffff_ffff else bits;
            if (!asmFits(width, v) or Encoder.bitmaskImm(width, imm) == null) return cg.asmUnsupported(line);
            return cg.e.logic(if (inverts) @fromBackingInt(@intCast(@backingInt(op) - 4)) else op, width, d, n, .{ .imm = imm });
        },
        .reg => |r| {
            if (r.reg == .sp) return cg.asmBadSp(line);
            const m = if (ops.len == 2) ops[1].modifier else {
                if (r.width != width) return cg.fail("inline assembly: {s} register among {t} registers: '{s}'", .{ if (r.width == .x) "an x" else "a w", width, line });
                return cg.e.logic(op, width, d, n, .r(r.reg));
            };
            const k = @backingInt(m.op);
            if (k >= @backingInt(Modifier.uxtb) or m.amount == null or m.amount.? >= width.bits() or r.width != width)
                return cg.fail("inline assembly: a logical instruction's register shifts by 'lsl', 'lsr', 'asr' or 'ror' 0 to {d}: '{s}'", .{ width.bits() - 1, line });
            return cg.e.logic(op, width, d, n, .{ .reg = .{ .reg = r.reg, .shift = @fromBackingInt(@intCast(k)), .amount = @intCast(m.amount.?) } });
        },
        else => return cg.asmUnsupported(line),
    }
}

fn asmInst(cg: *CodeGen, cpu: *const std.Target.Cpu, mnemonic: []const u8, ops: []const AsmOperand, line: []const u8) Error!void {
    const e = &cg.e;
    const eql = std.mem.eql;
    const System = Encoder.System;
    var assembler: asm_insn.Asm = .{ .cpu = cpu, .line = line };
    const encoded = assembler.encode(mnemonic, ops) catch |err| switch (err) {
        error.AsmUnsupported => return cg.asmUnsupported(line),
        error.AsmInvalid => return cg.fail("{s}", .{assembler.msg}),
    };
    if (encoded) |w| return e.raw(w);
    if (ops.len == 0) {
        const word: ?u32 = if (eql(u8, mnemonic, "nop")) System.nop else if (eql(u8, mnemonic, "yield")) System.yield else if (eql(u8, mnemonic, "wfe")) System.wfe else if (eql(u8, mnemonic, "wfi")) System.wfi else if (eql(u8, mnemonic, "sev")) System.sev else if (eql(u8, mnemonic, "sevl")) System.sevl else if (eql(u8, mnemonic, "isb")) System.isb else if (eql(u8, mnemonic, "clrex")) System.clrex else null;
        if (word) |w| return e.raw(w);
        if (eql(u8, mnemonic, "ret")) return e.ret();
        return cg.asmUnsupported(line);
    }
    // The register operands' and immediates' shapes.
    const reg = struct {
        fn at(o: []const AsmOperand, i: usize) ?ParsedReg {
            return if (i < o.len and o[i] == .reg) o[i].reg else null;
        }
    }.at;
    if (eql(u8, mnemonic, "svc") or eql(u8, mnemonic, "brk") or eql(u8, mnemonic, "udf")) {
        if (ops.len != 1 or ops[0] != .imm) return cg.asmUnsupported(line);
        const imm = std.math.cast(u16, ops[0].imm) orelse return cg.fail("inline assembly: the immediate of '{s}' is 0 to 65535: '{s}'", .{ mnemonic, line });
        if (eql(u8, mnemonic, "svc")) return e.svc(imm);
        if (eql(u8, mnemonic, "brk")) return e.brk(imm);
        return e.udf(imm);
    }
    if (eql(u8, mnemonic, "hint")) {
        if (ops.len != 1 or ops[0] != .imm or ops[0].imm < 0 or ops[0].imm > 127) return cg.asmUnsupported(line);
        return e.raw(System.nop | (@as(u32, @intCast(ops[0].imm)) << 5));
    }
    if (eql(u8, mnemonic, "dmb") or eql(u8, mnemonic, "dsb")) {
        if (ops.len != 1 or ops[0] != .name) return cg.asmUnsupported(line);
        const opt = std.meta.stringToEnum(Encoder.Barrier, ops[0].name) orelse return cg.asmUnsupported(line);
        if (eql(u8, mnemonic, "dmb")) return e.dmb(opt);
        return e.raw(System.dsb | (@as(u32, @backingInt(opt)) << 8));
    }
    if (eql(u8, mnemonic, "isb")) {
        // Its only named option is what it does without one.
        if (ops.len != 1 or ops[0] != .name or !eql(u8, ops[0].name, "sy")) return cg.asmUnsupported(line);
        return e.raw(System.isb);
    }
    if (eql(u8, mnemonic, "mrs")) {
        if (ops.len != 2 or ops[1] != .name) return cg.asmUnsupported(line);
        const base = System.mrs(ops[1].name) orelse return cg.asmUnsupported(line);
        return e.raw(base | (try cg.asmZr(ops, 0, .x, line)).zrEnc());
    }
    if (eql(u8, mnemonic, "msr")) {
        if (ops.len != 2 or ops[0] != .name or !eql(u8, ops[0].name, "tpidr_el0")) return cg.asmUnsupported(line);
        return e.raw(System.msr_tpidr_el0 | (try cg.asmZr(ops, 1, .x, line)).zrEnc());
    }
    if (eql(u8, mnemonic, "ret")) {
        if (ops.len != 1) return cg.asmUnsupported(line);
        return e.raw(System.ret | (try cg.asmZr(ops, 0, .x, line)).zrEnc() << 5);
    }
    if (eql(u8, mnemonic, "br") or eql(u8, mnemonic, "blr")) {
        if (ops.len != 1) return cg.asmUnsupported(line);
        const r = try cg.asmZr(ops, 0, .x, line);
        return if (mnemonic[1] == 'r') e.br(r) else e.blr(r);
    }
    if (eql(u8, mnemonic, "b") or eql(u8, mnemonic, "bl")) {
        if (ops.len != 1) return cg.asmUnsupported(line);
        const target: Encoder.Target = switch (ops[0]) {
            .label => |l| .{ .label = l },
            .sym => |s| if (s.off == 0) .{ .sym = s.key } else return cg.asmUnsupported(line),
            else => return cg.asmUnsupported(line),
        };
        return if (mnemonic.len == 1) e.b(target) else e.bl(target);
    }
    if (asmBranchCond(mnemonic)) |cond| {
        if (ops.len != 1 or ops[0] != .label) return cg.asmUnsupported(line);
        return e.bcond(cond, ops[0].label);
    }
    if (eql(u8, mnemonic, "cbz") or eql(u8, mnemonic, "cbnz")) {
        const r = reg(ops, 0) orelse return cg.asmUnsupported(line);
        if (ops.len != 2 or ops[1] != .label) return cg.asmUnsupported(line);
        if (r.reg == .sp) return cg.asmBadSp(line);
        return e.cbz(mnemonic.len == 4, r.width, r.reg, ops[1].label);
    }
    if (eql(u8, mnemonic, "tbz") or eql(u8, mnemonic, "tbnz")) {
        const r = reg(ops, 0) orelse return cg.asmUnsupported(line);
        if (ops.len != 3 or ops[1] != .imm or ops[2] != .label) return cg.asmUnsupported(line);
        if (r.reg == .sp) return cg.asmBadSp(line);
        if (ops[1].imm < 0 or ops[1].imm >= r.width.bits()) return cg.fail("inline assembly: '{s}' tests bit 0 to {d} of {s} register: '{s}'", .{ mnemonic, r.width.bits() - 1, if (r.width == .x) "an x" else "a w", line });
        return e.tbz(mnemonic.len == 4, r.reg, @intCast(ops[1].imm), ops[2].label);
    }
    if (eql(u8, mnemonic, "dc") or eql(u8, mnemonic, "ic")) {
        if (ops.len != 2 or ops[0] != .name) return cg.asmUnsupported(line);
        const rt = reg(ops, 1) orelse return cg.asmUnsupported(line);
        if (rt.width != .x or rt.reg == .sp) return cg.asmUnsupported(line);
        const base = System.cacheOp(mnemonic, ops[0].name) orelse return cg.asmUnsupported(line);
        return e.raw(base | rt.reg.zrEnc());
    }
    if (eql(u8, mnemonic, "adr")) {
        const r = reg(ops, 0) orelse return cg.asmUnsupported(line);
        if (ops.len != 2 or ops[1] != .label or r.width != .x) return cg.asmUnsupported(line);
        if (r.reg == .sp) return cg.asmBadSp(line);
        return e.adr(r.reg, ops[1].label);
    }
    if (eql(u8, mnemonic, "mov")) {
        const d = reg(ops, 0) orelse return cg.asmUnsupported(line);
        if (ops.len != 2) return cg.asmUnsupported(line);
        switch (ops[1]) {
            .reg => |s| {
                if (s.width != d.width) return cg.fail("inline assembly: 'mov' between an x and a w register: '{s}'", .{line});
                // The one with sp is an add, in which register 31 is sp.
                if ((d.reg == .sp and s.reg == .zr) or (d.reg == .zr and s.reg == .sp)) return cg.asmBadZr(line);
                return e.mov(d.width, d.reg, s.reg);
            },
            .imm => |v| {
                // What one instruction loads, as LLVM takes it: sixteen
                // bits at a multiple of 16 or their inverse (movz, movn),
                // or a bitmask (orr), which alone writes sp.
                const bits: u64 = if (d.width == .w) @as(u64, @bitCast(v)) & 0xffff_ffff else @bitCast(v);
                const inverse = if (d.width == .w) ~bits & 0xffff_ffff else ~bits;
                var wide = false;
                for (0..4) |k| {
                    const field = @as(u64, 0xffff) << @intCast(16 * k);
                    if (bits & ~field == 0 or inverse & ~field == 0) wide = true;
                }
                const mask = asmFits(d.width, v) and Encoder.bitmaskImm(d.width, bits) != null;
                if (d.reg == .sp) {
                    if (!mask) return cg.fail("inline assembly: 'mov' to sp takes a bitmask immediate: '{s}'", .{line});
                    return e.logic(.orr, d.width, .sp, .zr, .{ .imm = bits });
                }
                if (!wide and !mask) return cg.fail("inline assembly: 'mov' takes an immediate that one instruction loads (sixteen bits at a multiple of 16, their inverse, or a bitmask); use 'movz' and 'movk': '{s}'", .{line});
                // The bitmask form writes sp, not zr.
                if (!wide and d.reg == .zr) return cg.asmBadZr(line);
                return e.movImm(d.width, d.reg, bits);
            },
            else => return cg.asmUnsupported(line),
        }
    }
    if (std.mem.startsWith(u8, mnemonic, "crc32")) crc: {
        // crc32{,c}{b,h,w,x} wd, wn, (wm or xm for x)
        if (!cpu.has(.aarch64, .crc)) return cg.fail("inline assembly instruction '{s}' needs the target CPU feature 'crc', as upstream's assembler does", .{line});
        const rest = mnemonic[5..];
        const c = rest.len == 2 and rest[0] == 'c';
        if (rest.len != @as(usize, 1) + @intFromBool(c)) break :crc;
        const sz: u32 = switch (rest[rest.len - 1]) {
            'b' => 0,
            'h' => 1,
            'w' => 2,
            'x' => 3,
            else => break :crc,
        };
        const d = reg(ops, 0) orelse return cg.asmUnsupported(line);
        const n = reg(ops, 1) orelse return cg.asmUnsupported(line);
        const m = reg(ops, 2) orelse return cg.asmUnsupported(line);
        if (ops.len != 3 or d.width != .w or n.width != .w or m.width != (if (sz == 3) Encoder.Width.x else Encoder.Width.w)) return cg.asmUnsupported(line);
        if (d.reg == .sp or n.reg == .sp or m.reg == .sp) return cg.asmBadSp(line);
        const sf: u32 = if (sz == 3) 1 << 31 else 0;
        return e.raw(sf | 0x1ac04000 | @as(u32, @intFromBool(c)) << 12 | sz << 10 | m.reg.zrEnc() << 16 | n.reg.zrEnc() << 5 | d.reg.zrEnc());
    }
    if (eql(u8, mnemonic, "stp") or eql(u8, mnemonic, "ldp")) {
        if (ops.len != 3) return cg.asmUnsupported(line);
        if (ops[0] == .vreg and ops[1] == .vreg) {
            // Two s, d or q registers.
            const v1 = ops[0].vreg;
            const v2 = ops[1].vreg;
            const size = v1.kind.size() orelse return cg.asmUnsupported(line);
            if (v2.kind != v1.kind or size == .b or size == .h or v1.arr != null or v2.arr != null) return cg.asmUnsupported(line);
            if (mnemonic[0] == 'l' and v1.reg == v2.reg) return cg.asmUnpredictable("the two registers loaded are the same", line);
            return e.pairV(size, mnemonic[0] == 'l', v1.reg, v2.reg, try cg.asmMem(ops[2], @backingInt(size), .pair, line));
        }
        const r1 = reg(ops, 0) orelse return cg.asmUnsupported(line);
        const r2 = reg(ops, 1) orelse return cg.asmUnsupported(line);
        if (r1.width != r2.width) return cg.asmUnsupported(line);
        if (r1.reg == .sp or r2.reg == .sp) return cg.asmBadSp(line);
        const size: Size = if (r1.width == .x) .dword else .word;
        const mem = try cg.asmMem(ops[2], @backingInt(size), .pair, line);
        if (mnemonic[0] == 'l' and r1.reg == r2.reg) return cg.asmUnpredictable("the two registers loaded are the same", line);
        if ((mem.offset == .pre or mem.offset == .post) and (mem.base == r1.reg or mem.base == r2.reg)) return cg.asmUnpredictable("the base register written back is also loaded or stored", line);
        return if (mnemonic[0] == 's') e.stp(size, r1.reg, r2.reg, mem) else e.ldp(size, r1.reg, r2.reg, mem);
    }
    const loads_stores = [_]struct { []const u8, ?Size, enum { load, store, load_signed } }{
        .{ "ldr", null, .load },           .{ "str", null, .store },          .{ "ldur", null, .load },
        .{ "stur", null, .store },         .{ "ldrb", .byte, .load },         .{ "strb", .byte, .store },
        .{ "ldrh", .half, .load },         .{ "strh", .half, .store },        .{ "ldrsb", .byte, .load_signed },
        .{ "ldrsh", .half, .load_signed }, .{ "ldrsw", .word, .load_signed },
    };
    for (loads_stores) |ls| if (eql(u8, mnemonic, ls[0])) {
        if (ops.len != 2) return cg.asmUnsupported(line);
        // ldur and stur are the unscaled forms.
        const form: AsmMemForm = if (ls[0].len == 4 and ls[0][2] == 'u') .unscaled else .single;
        if (ops[0] == .vreg and ls[1] == null) {
            // A b, h, s, d or q register.
            const v = ops[0].vreg;
            const size = v.kind.size() orelse return cg.asmUnsupported(line);
            if (v.arr != null) return cg.asmUnsupported(line);
            return e.loadStoreV(size, ls[2] == .load, v.reg, try cg.asmMem(ops[1], @backingInt(size), form, line));
        }
        const r = reg(ops, 0) orelse return cg.asmUnsupported(line);
        if (r.reg == .sp) return cg.asmBadSp(line);
        const size = ls[1] orelse if (r.width == .x) Size.dword else Size.word;
        if (ls[2] == .load_signed and size == .word and r.width == .w) return cg.asmUnsupported(line);
        if (ls[1] != null and ls[2] != .load_signed and r.width == .x) return cg.fail("inline assembly: '{s}' takes a w register: '{s}'", .{ mnemonic, line });
        const mem = try cg.asmMem(ops[1], @backingInt(size), form, line);
        if ((mem.offset == .pre or mem.offset == .post) and mem.base == r.reg) return cg.asmUnpredictable("the base register written back is also loaded or stored", line);
        return switch (ls[2]) {
            .load => e.ldr(size, r.reg, mem),
            .store => e.str(size, r.reg, mem),
            .load_signed => e.ldrs(size, r.width, r.reg, mem),
        };
    };
    const arith = [_]struct { []const u8, Encoder.AddOp }{ .{ "add", .add }, .{ "adds", .adds }, .{ "sub", .sub }, .{ "subs", .subs } };
    for (arith) |a| if (eql(u8, mnemonic, a[0])) {
        const d = reg(ops, 0) orelse return cg.asmUnsupported(line);
        const n = reg(ops, 1) orelse return cg.asmUnsupported(line);
        if (ops.len < 3 or n.width != d.width) return cg.asmUnsupported(line);
        return cg.asmAdd(a[1], d.width, d.reg, n.reg, ops[2..], line);
    };
    if (eql(u8, mnemonic, "cmp") or eql(u8, mnemonic, "cmn")) {
        const n = reg(ops, 0) orelse return cg.asmUnsupported(line);
        if (ops.len < 2) return cg.asmUnsupported(line);
        return cg.asmAdd(if (mnemonic[2] == 'p') .subs else .adds, n.width, .zr, n.reg, ops[1..], line);
    }
    if (eql(u8, mnemonic, "neg") or eql(u8, mnemonic, "negs")) {
        // sub(s) from zr, of a shifted register.
        const d = reg(ops, 0) orelse return cg.asmUnsupported(line);
        if (ops.len < 2 or ops[1] != .reg) return cg.asmUnsupported(line);
        if (d.reg == .sp) return cg.asmBadSp(line);
        return cg.asmAdd(if (mnemonic.len == 3) .sub else .subs, d.width, d.reg, .zr, ops[1..], line);
    }
    if (std.meta.stringToEnum(Encoder.Shift, mnemonic)) |op| {
        const d = reg(ops, 0) orelse return cg.asmUnsupported(line);
        if (ops.len != 3) return cg.asmUnsupported(line);
        if (d.reg == .sp) return cg.asmBadSp(line);
        const n = try cg.asmZr(ops, 1, d.width, line);
        return switch (ops[2]) {
            .reg => e.shiftReg(op, d.width, d.reg, n, try cg.asmZr(ops, 2, d.width, line)),
            .imm => |v| if (v >= 0 and v < d.width.bits()) e.shiftImm(op, d.width, d.reg, n, @intCast(v)) else cg.asmUnsupported(line),
            else => cg.asmUnsupported(line),
        };
    }
    const extends = [_]struct { []const u8, Size, bool }{ .{ "uxtb", .byte, false }, .{ "uxth", .half, false }, .{ "uxtw", .word, false }, .{ "sxtb", .byte, true }, .{ "sxth", .half, true }, .{ "sxtw", .word, true } };
    for (extends) |x| if (eql(u8, mnemonic, x[0])) {
        const d = reg(ops, 0) orelse return cg.asmUnsupported(line);
        if (ops.len != 2) return cg.asmUnsupported(line);
        if (d.reg == .sp) return cg.asmBadSp(line);
        if (x[1] == .word and d.width == .w) return cg.asmUnsupported(line);
        // LLVM reads an x source for the forms whose own operand is one.
        const wide = d.width == .x and (x[2] or x[1] == .word) and ops[1] == .reg and ops[1].reg.width == .x;
        const n = try cg.asmZr(ops, 1, if (wide) .x else .w, line);
        return if (x[2]) e.sxt(x[1], d.width, d.reg, n) else e.uxt(x[1], d.reg, n);
    };
    const logic = [_]struct { []const u8, Encoder.LogicOp }{
        .{ "and", .@"and" }, .{ "orr", .orr }, .{ "eor", .eor }, .{ "ands", .ands },
        .{ "bic", .bic },    .{ "orn", .orn }, .{ "eon", .eon }, .{ "bics", .bics },
    };
    for (logic) |l| if (eql(u8, mnemonic, l[0])) {
        const d = reg(ops, 0) orelse return cg.asmUnsupported(line);
        const n = reg(ops, 1) orelse return cg.asmUnsupported(line);
        if (ops.len < 3 or n.width != d.width) return cg.asmUnsupported(line);
        return cg.asmLogic(l[1], d.width, d.reg, n.reg, ops[2..], line);
    };
    if (eql(u8, mnemonic, "tst")) {
        const n = reg(ops, 0) orelse return cg.asmUnsupported(line);
        if (ops.len < 2) return cg.asmUnsupported(line);
        return cg.asmLogic(.ands, n.width, .zr, n.reg, ops[1..], line);
    }
    if (eql(u8, mnemonic, "mvn")) {
        // orn from zr, of a shifted register.
        const d = reg(ops, 0) orelse return cg.asmUnsupported(line);
        if (ops.len < 2 or ops[1] != .reg) return cg.asmUnsupported(line);
        return cg.asmLogic(.orn, d.width, d.reg, .zr, ops[1..], line);
    }
    return cg.asmUnsupported(line);
}

/// The addressing forms a load or store takes: one register (`ldr`), one
/// register at an unscaled offset (`ldur`), or a pair (`ldp`).
const AsmMemForm = enum { single, unscaled, pair };

/// The memory operand `op` of a load or store of `1 << log2` bytes (per
/// register of a pair), in `form`. Errors where upstream's assembler
/// (LLVM) rejects the operand for that instruction.
fn asmMem(cg: *CodeGen, op: AsmOperand, log2: u3, form: AsmMemForm, line: []const u8) Error!Encoder.Mem {
    if (op != .mem) return cg.asmUnsupported(line);
    const m = op.mem.mem;
    const scale = @as(i32, 1) << log2;
    const pair_ok = struct {
        fn ok(v: i32, s: i32) bool {
            return @rem(v, s) == 0 and v >= -64 * s and v <= 63 * s;
        }
    }.ok;
    switch (m.offset) {
        .imm => |v| switch (form) {
            .single => {
                const scaled = v >= 0 and @rem(v, scale) == 0 and @divExact(v, scale) < 4096;
                if (!scaled and (v < -256 or v > 255)) return cg.fail("inline assembly: the offset is a multiple of {d} from 0 to {d}, or -256 to 255: '{s}'", .{ scale, 4095 * scale, line });
            },
            .unscaled => {
                if (v < -256 or v > 255) return cg.fail("inline assembly: the offset is -256 to 255: '{s}'", .{line});
                return .{ .base = m.base, .offset = .{ .unscaled = v } };
            },
            .pair => if (!pair_ok(v, scale)) return cg.fail("inline assembly: the offset is a multiple of {d} from {d} to {d}: '{s}'", .{ scale, -64 * scale, 63 * scale, line }),
        },
        .pre, .post => |v| switch (form) {
            .single => if (v < -256 or v > 255) return cg.fail("inline assembly: the offset is -256 to 255: '{s}'", .{line}),
            .unscaled => return cg.asmUnsupported(line),
            .pair => if (!pair_ok(v, scale)) return cg.fail("inline assembly: the offset is a multiple of {d} from {d} to {d}: '{s}'", .{ scale, -64 * scale, 63 * scale, line }),
        },
        .index => |i| {
            if (form != .single) return cg.asmUnsupported(line);
            const shift = op.mem.shift orelse 0;
            if (shift != 0 and shift != log2) {
                if (log2 == 0) return cg.fail("inline assembly: the index register of this load or store shifts left by 0 only: '{s}'", .{line});
                return cg.fail("inline assembly: the index register of this load or store shifts left by 0 or {d}: '{s}'", .{ log2, line });
            }
            // A byte access's explicit `#0` sets the scale bit, as LLVM encodes it.
            const scaled = if (log2 == 0) op.mem.shift != null else shift != 0;
            return .{ .base = m.base, .offset = .{ .index = .{ .reg = i.reg, .extend = i.extend, .scaled = scaled } } };
        },
        .unscaled, .page_off, .got_page_off => unreachable,
    }
    return m;
}

// ---------------------------------------------------------------- floats

fn isFloat(cg: *CodeGen, ty: Index) bool {
    return Type.class(cg.ip, ty) == .float;
}

/// The scalar register type of f16, f32, and f64; other floats go through
/// compiler_rt, and so does f16 on a CPU without half-precision
/// arithmetic (FEAT_FP16, which aarch64-linux's baseline lacks).
fn fpType(cg: *CodeGen, ty: Index) ?Float {
    return switch (Type.floatBits(cg.ip, ty)) {
        16 => if (cg.emit.zcu.cpu.has(.aarch64, .fullfp16)) .f16 else null,
        32 => .f32,
        64 => .f64,
        else => null,
    };
}

/// The register type `fcvt` converts floats of `bits` bits to and from.
fn cvtType(bits: u16) ?Float {
    return switch (bits) {
        16 => .f16,
        32 => .f32,
        64 => .f64,
        else => null,
    };
}

/// Loads a float (or a 16-byte value, into a q register) into `v`. Uses
/// x9 and x16.
fn loadFp(cg: *CodeGen, v: VReg, val: Val) Error!void {
    const size = Type.abiSize(cg.ip, val.ty);
    if (val.loc == .vreg) return vector.move(cg, v, val.loc.vreg);
    if (size == 16) return cg.e.ldrQ(v, try cg.access(try cg.valMem(val), 16, .x16));
    const ft: Float = switch (size) {
        2 => .f16,
        4 => .f32,
        8 => .f64,
        else => unreachable,
    };
    if (val.loc == .mem) return cg.e.ldrFp(ft, v, try cg.access(val.loc.mem, @intCast(size), .x16));
    try cg.loadVal(.x9, val);
    // `fmov h, w` needs FEAT_FP16; `fmov s, w` sets the h register too,
    // and moves a 2-byte vector.
    const via: Float = if (ft == .f16 and (!cg.isFloat(val.ty) or cg.fpType(val.ty) == null)) .f32 else ft;
    try cg.e.fmovFromGpr(via, v, if (size == 8) .x else .w, .x9);
}

/// The register holding float `val`: its own, or `scratch` loaded with
/// it.
fn fpUse(cg: *CodeGen, val: Val, scratch: VReg) Error!VReg {
    if (val.loc == .vreg) return val.loc.vreg;
    try cg.loadFp(scratch, val);
    return scratch;
}

/// The register float `inst` is computed in: its own, or `scratch` for
/// `setFpResult` to store.
fn fpResult(cg: *CodeGen, inst: Inst.Index, scratch: VReg) VReg {
    return switch (cg.homes[@backingInt(inst)]) {
        .vreg => |r| r,
        else => scratch,
    };
}

/// Stores float `inst` of type `ty`, computed in `v`, to its slot, or
/// moves it to its register.
fn setFpResult(cg: *CodeGen, inst: Inst.Index, ty: Index, v: VReg) Error!void {
    switch (cg.homes[@backingInt(inst)]) {
        .vreg => |r| if (r != v) try cg.e.fmov(if (Type.abiSize(cg.ip, ty) == 8) .f64 else .f32, r, v),
        else => {
            const m = try cg.resultMem(inst, ty) orelse return;
            try cg.storeFp(m, v, Type.abiSize(cg.ip, ty));
        },
    }
}

/// Stores the low `size` bytes of `v`. Uses x16.
fn storeFp(cg: *CodeGen, dst: Mem, v: VReg, size: u64) Error!void {
    const a = try cg.access(dst, @intCast(size), .x16);
    switch (size) {
        2 => try cg.e.strFp(.f16, v, a),
        4 => try cg.e.strFp(.f32, v, a),
        8 => try cg.e.strFp(.f64, v, a),
        16 => try cg.e.strQ(v, a),
        else => unreachable,
    }
}

/// Loads `n` floats of `size` bytes, back to back at `src`, into v`first`
/// and the registers after it.
fn loadFpRun(cg: *CodeGen, src: Mem, first: u8, n: u8, size: u8) Error!void {
    for (0..n) |k| {
        const v = argVReg(first + @as(u8, @intCast(k)));
        const a = try cg.access(src.plus(@intCast(k * size)), size, .x16);
        if (size == 16) try cg.e.ldrQ(v, a) else try cg.e.ldrFp(switch (size) {
            2 => .f16,
            4 => .f32,
            8 => .f64,
            else => unreachable,
        }, v, a);
    }
}

/// Stores v`first` and the `n - 1` registers after it, floats of `size`
/// bytes, back to back to `dst`.
fn storeFpRun(cg: *CodeGen, dst: Mem, first: u8, n: u8, size: u8) Error!void {
    for (0..n) |k| try cg.storeFp(dst.plus(@intCast(k * size)), argVReg(first + @as(u8, @intCast(k))), size);
}

/// Calls compiler_rt function `name`, declared in `lib/compiler_rt/<file>`,
/// with the C convention.
fn rtCall(cg: *CodeGen, file: []const u8, name: []const u8, args: []const Val, ret_ty: Index, dst: Mem) Error!void {
    const key: SymbolKey = .fromName(try cg.emit.requestCompilerRt(file, name));
    try cg.cCallArgs(.c, args, null, false);
    if (cg.cRetClass(ret_ty) == .indirect) try cg.addrTo(.x8, dst);
    try cg.saveTrace();
    try cg.e.bl(.{ .sym = key });
    try cg.restoreTrace();
    try cg.cCallResult(ret_ty, dst);
}

fn libmCall(cg: *CodeGen, op: []const u8, file: ?[]const u8, ty: Index, args: []const Val, dst: Mem) Error!void {
    const f = file orelse try cg.emit.allocator().print("{s}.zig", .{op});
    try cg.rtCall(f, try cg.libmName(op, Type.floatBits(cg.ip, ty)), args, ty, dst);
}

/// The instruction of a float arithmetic tag.
fn fpOp(tag: Inst.Tag) Encoder.FpOp {
    return switch (tag) {
        .add_float => .add,
        .sub_float => .sub,
        .mul_float => .mul,
        .div_float => .div,
        .min_float => .minnm,
        .max_float => .maxnm,
        else => unreachable,
    };
}

fn floatArith(cg: *CodeGen, tag: Inst.Tag, ty: Index, lhs: Val, rhs: Val, dst: Mem) Error!void {
    if (cg.fpType(ty)) |ft| {
        try cg.loadFp(.v0, lhs);
        try cg.loadFp(.v1, rhs);
        try cg.e.fp(fpOp(tag), ft, .v0, .v0, .v1);
        return cg.storeFp(dst, .v0, Type.abiSize(cg.ip, ty));
    }
    const bits = Type.floatBits(cg.ip, ty);
    if (tag == .min_float or tag == .max_float) return cg.libmCall(if (tag == .min_float) "fmin" else "fmax", null, ty, &.{ lhs, rhs }, dst);
    const op: []const u8, const file: []const u8 = switch (tag) {
        .add_float => .{ "add", "addf3.zig" },
        .sub_float => .{ "sub", "addf3.zig" },
        .mul_float => .{ "mul", "mulf3.zig" },
        .div_float => .{ "div", switch (bits) {
            16 => "divsf3.zig",
            80 => "divxf3.zig",
            else => "divtf3.zig",
        } },
        else => unreachable,
    };
    const name = try cg.emit.allocator().print("__{s}{s}3", .{ op, rtFloatAbbrev(bits) });
    try cg.rtCall(file, name, &.{ lhs, rhs }, ty, dst);
}

/// A rounding of the float at `m` in place: native frint, else compiler_rt.
fn floatRound(cg: *CodeGen, op: []const u8, ty: Index, m: Mem) Error!void {
    if (cg.fpType(ty)) |ft| {
        try cg.loadFp(.v0, memVal(ty, m));
        try cg.e.fpUnary(if (std.mem.eql(u8, op, "trunc")) .rintz else if (std.mem.eql(u8, op, "floor")) .rintm else if (std.mem.eql(u8, op, "ceil")) .rintp else .rinta, ft, .v0, .v0);
        return cg.storeFp(m, .v0, Type.abiSize(cg.ip, ty));
    }
    const file: ?[]const u8 = if (std.mem.eql(u8, op, "floor") or std.mem.eql(u8, op, "ceil")) "floor_ceil.zig" else null;
    try cg.libmCall(op, file, ty, &.{memVal(ty, m)}, m);
}

/// Instructions on floats.
fn genFloat(cg: *CodeGen, inst: Inst.Index, tag: Inst.Tag, data: Inst.Data) Error!void {
    const ip = cg.ip;
    const e = &cg.e;
    switch (tag) {
        .add_float, .sub_float, .mul_float, .div_float, .min_float, .max_float => {
            const ty = cg.typeOf(data.bin_op.lhs);
            if (cg.fpType(ty)) |ft| {
                const l = try cg.fpUse(try cg.valOf(data.bin_op.lhs), .v0);
                const r = try cg.fpUse(try cg.valOf(data.bin_op.rhs), .v1);
                const d = cg.fpResult(inst, .v0);
                try e.fp(fpOp(tag), ft, d, l, r);
                return cg.setFpResult(inst, ty, d);
            }
            const dst = try cg.resultMem(inst, ty) orelse return;
            try cg.floatArith(tag, ty, try cg.valOf(data.bin_op.lhs), try cg.valOf(data.bin_op.rhs), dst);
        },
        .div_trunc, .div_floor, .div_ceil => {
            const ty = cg.typeOf(data.bin_op.lhs);
            const dst = try cg.resultMem(inst, ty) orelse return;
            try cg.floatArith(.div_float, ty, try cg.valOf(data.bin_op.lhs), try cg.valOf(data.bin_op.rhs), dst);
            try cg.floatRound(switch (tag) {
                .div_trunc => "trunc",
                .div_floor => "floor",
                else => "ceil",
            }, ty, dst);
        },
        .rem, .mod => {
            const ty = cg.typeOf(data.bin_op.lhs);
            const dst = try cg.resultMem(inst, ty) orelse return;
            const lhs = try cg.valOf(data.bin_op.lhs);
            const rhs = try cg.valOf(data.bin_op.rhs);
            try cg.libmCall("fmod", null, ty, &.{ lhs, rhs }, dst);
            if (tag == .rem) return;
            // As upstream, whose aarch64 code is LLVM's: the remainder of a
            // negative dividend gets the divisor added and is taken again.
            const done = try e.newLabel();
            const lhs_m = try cg.valMem(lhs);
            const bits = Type.floatBits(ip, ty);
            try cg.loadMem(.x9, lhs_m.plus((bits - 1) / 8), .u8_type);
            try e.tbz(false, .x9, 7, done);
            // Zero of either sign: every bit but the sign is clear.
            switch (bits) {
                16, 32, 64 => {
                    try cg.loadMem(.x9, lhs_m, switch (bits) {
                        16 => .u16_type,
                        32 => .u32_type,
                        else => .u64_type,
                    });
                    try e.shiftImm(.lsl, .x, .x9, .x9, @intCast(65 - bits));
                },
                else => {
                    // f80: the 15 exponent bits above the sign in bytes
                    // 8-9 (padding follows); f128: the high limb's.
                    if (bits == 80) {
                        try cg.loadMem(.x9, lhs_m.plus(8), .u16_type);
                        try e.shiftImm(.lsl, .x, .x9, .x9, 49);
                    } else {
                        try cg.loadMem(.x9, lhs_m.plus(8), .u64_type);
                        try e.shiftImm(.lsl, .x, .x9, .x9, 1);
                    }
                    try cg.loadMem(.x10, lhs_m, .u64_type);
                    try e.logic(.orr, .x, .x9, .x9, .r(.x10));
                },
            }
            try e.cbz(false, .x, .x9, done);
            try cg.floatArith(.add_float, ty, memVal(ty, dst), rhs, dst);
            try cg.libmCall("fmod", null, ty, &.{ memVal(ty, dst), rhs }, dst);
            e.bind(done);
        },
        .neg_float, .abs_float => {
            const ty = cg.typeOf(data.un_op);
            if (cg.fpType(ty)) |ft| {
                const s = try cg.fpUse(try cg.valOf(data.un_op), .v0);
                const d = cg.fpResult(inst, .v0);
                try e.fpUnary(if (tag == .neg_float) .neg else .abs, ft, d, s);
                return cg.setFpResult(inst, ty, d);
            }
            const dst = try cg.resultMem(inst, ty) orelse return;
            try cg.copyTo(dst, data.un_op);
            const top = dst.plus((Type.floatBits(ip, ty) - 1) / 8);
            try cg.loadMem(.x9, top, .u8_type);
            if (tag == .neg_float) {
                try e.logic(.eor, .x, .x9, .x9, .{ .imm = 0x80 });
            } else {
                try e.logic(.@"and", .x, .x9, .x9, .{ .imm = 0x7f });
            }
            try cg.storeReg(top, .x9, 1);
        },
        .sqrt, .sin, .cos, .tan, .exp, .exp2, .log, .log2, .log10, .floor, .ceil, .round, .trunc_float => {
            const ty = cg.typeOf(data.un_op);
            const operand = try cg.valOf(data.un_op);
            if (cg.fpType(ty)) |ft| {
                const op: ?Encoder.FpUnaryOp = switch (tag) {
                    .sqrt => .sqrt,
                    .floor => .rintm,
                    .ceil => .rintp,
                    .round => .rinta,
                    .trunc_float => .rintz,
                    else => null,
                };
                if (op) |o| {
                    const s = try cg.fpUse(operand, .v0);
                    const d = cg.fpResult(inst, .v0);
                    try e.fpUnary(o, ft, d, s);
                    return cg.setFpResult(inst, ty, d);
                }
            }
            const dst = try cg.resultMem(inst, ty) orelse return;
            switch (tag) {
                .floor, .ceil, .round, .trunc_float => {
                    try cg.copyVal(dst, operand);
                    return cg.floatRound(if (tag == .trunc_float) "trunc" else @tagName(tag), ty, dst);
                },
                else => {},
            }
            try cg.libmCall(@tagName(tag), null, ty, &.{operand}, dst);
        },
        .mul_add => {
            const ty = cg.typeOf(data.pl_op.operand);
            const bin = cg.ir.extraData(Ir.Bin, data.pl_op.payload).data;
            if (cg.fpType(ty)) |ft| {
                const a = try cg.fpUse(try cg.valOf(bin.lhs), .v0);
                const b = try cg.fpUse(try cg.valOf(bin.rhs), .v1);
                const c = try cg.fpUse(try cg.valOf(data.pl_op.operand), .v2);
                const d = cg.fpResult(inst, .v0);
                try e.fma(.madd, ft, d, a, b, c);
                return cg.setFpResult(inst, ty, d);
            }
            const dst = try cg.resultMem(inst, ty) orelse return;
            try cg.libmCall("fma", null, ty, &.{ try cg.valOf(bin.lhs), try cg.valOf(bin.rhs), try cg.valOf(data.pl_op.operand) }, dst);
        },
        .cmp_lt, .cmp_lte, .cmp_eq, .cmp_gte, .cmp_gt, .cmp_neq => {
            const ty = cg.typeOf(data.bin_op.lhs);
            const lhs = try cg.valOf(data.bin_op.lhs);
            const rhs = try cg.valOf(data.bin_op.rhs);
            if (cg.fpType(ty)) |ft| {
                try e.fcmp(ft, try cg.fpUse(lhs, .v0), try cg.fpUse(rhs, .v1));
                const d = cg.resultReg(inst, .x9);
                // Unordered sets C and V: these are all false for NaN but
                // `ne`.
                try e.cset(.x, d, switch (tag) {
                    .cmp_lt => .mi,
                    .cmp_lte => .ls,
                    .cmp_eq => .eq,
                    .cmp_gte => .ge,
                    .cmp_gt => .gt,
                    .cmp_neq => .ne,
                    else => unreachable,
                });
                return cg.setResult(inst, .bool_type, d);
            }
            const dst = try cg.resultMem(inst, .bool_type) orelse return;
            // `__cmp*f2` is 1 for unordered operands and `__ge*f2` is -1, so
            // each comparison is false for NaN.
            const bits = Type.floatBits(ip, ty);
            const ge = tag == .cmp_gt or tag == .cmp_gte;
            const name = try cg.emit.allocator().print("__{s}{s}2", .{ if (ge) "ge" else "cmp", rtFloatAbbrev(bits) });
            const res = try cg.allocSlot(4, 4);
            try cg.rtCall("comparef.zig", name, &.{ lhs, rhs }, .i32_type, res);
            try cg.loadMem(.x9, res, .i32_type);
            try e.cmp(.x, .x9, .{ .imm = 0 });
            try e.cset(.x, .x9, switch (tag) {
                .cmp_lt => .lt,
                .cmp_lte => .le,
                .cmp_eq => .eq,
                .cmp_neq => .ne,
                .cmp_gt => .gt,
                .cmp_gte => .ge,
                else => unreachable,
            });
            try cg.storeReg(dst, .x9, 1);
        },
        .float_cast => {
            const ty = data.ty_op.ty;
            const src_ty = cg.typeOf(data.ty_op.operand);
            const operand = try cg.valOf(data.ty_op.operand);
            const from = Type.floatBits(ip, src_ty);
            const to = Type.floatBits(ip, ty);
            // fcvt converts halves without FEAT_FP16.
            if (from != to and cvtType(to) != null and cvtType(from) != null) {
                const s = try cg.fpUse(operand, .v0);
                const d = cg.fpResult(inst, .v0);
                try e.fcvt(cvtType(to).?, d, cvtType(from).?, s);
                return cg.setFpResult(inst, ty, d);
            }
            const dst = try cg.resultMem(inst, ty) orelse return;
            if (from == to) return cg.copyTo(dst, data.ty_op.operand);
            const widen = to > from;
            const name = try cg.emit.allocator().print("__{s}{s}{s}2", .{ if (widen) "extend" else "trunc", rtFloatAbbrev(from), rtFloatAbbrev(to) });
            try cg.rtCall(if (widen) "extendf.zig" else "truncf.zig", name, &.{operand}, ty, dst);
        },
        .float_from_int => {
            const ty = data.ty_op.ty;
            const info = Type.intInfo(ip, cg.typeOf(data.ty_op.operand));
            const operand = try cg.valOf(data.ty_op.operand);
            if (cg.fpType(ty)) |ft| if (info.bits <= 64) {
                // The operand is extended to 64 bits.
                const s = try cg.use(data.ty_op.operand, .x9);
                const d = cg.fpResult(inst, .v0);
                try e.cvtf(info.signedness == .signed, ft, d, .x, s);
                return cg.setFpResult(inst, ty, d);
            };
            const dst = try cg.resultMem(inst, ty) orelse return;
            const abbrev = if (info.bits <= 32) "si" else if (info.bits <= 64) "di" else if (info.bits <= 128) "ti" else "ei";
            const name = try cg.emit.allocator().print("__float{s}{s}{s}", .{ if (info.signedness == .unsigned) "un" else "", abbrev, rtFloatAbbrev(Type.floatBits(ip, ty)) });
            // `__floateisf(a, bits)` and friends read the integer from memory.
            if (info.bits > 128) return cg.rtCall("float_from_int.zig", name, &.{ .{ .ty = .usize_type, .loc = .{ .addr = try cg.valMem(operand) } }, .{ .ty = .usize_type, .loc = .{ .imm = info.bits } } }, ty, dst);
            try cg.rtCall("float_from_int.zig", name, &.{operand}, ty, dst);
        },
        .int_from_float => {
            const ty = data.ty_op.ty;
            const float_ty = cg.typeOf(data.ty_op.operand);
            const info = Type.intInfo(ip, ty);
            const operand = try cg.valOf(data.ty_op.operand);
            const size = Type.abiSize(ip, ty);
            if (cg.fpType(float_ty)) |ft| if (info.bits <= 64) {
                // Safety checks before this keep the value in range.
                const d = cg.resultReg(inst, .x9);
                try e.fcvtz(info.signedness == .signed, .x, d, ft, try cg.fpUse(operand, .v0));
                return cg.setResult(inst, ty, d);
            };
            const dst = try cg.resultMem(inst, ty) orelse return;
            const abbrev = if (info.bits <= 32) "si" else if (info.bits <= 64) "di" else if (info.bits <= 128) "ti" else "ei";
            const name = try cg.emit.allocator().print("__fix{s}{s}{s}", .{ if (info.signedness == .unsigned) "uns" else "", rtFloatAbbrev(Type.floatBits(ip, float_ty)), abbrev });
            // `__fixsfei(r, bits, a)` and friends write the integer, of its ABI
            // size, to memory.
            if (info.bits > 128) return cg.rtCall("int_from_float.zig", name, &.{ .{ .ty = .usize_type, .loc = .{ .addr = dst } }, .{ .ty = .usize_type, .loc = .{ .imm = info.bits } }, operand }, .void_type, dst);
            const s = info.signedness == .signed;
            const rt_ty: Index = if (info.bits <= 32) (if (s) .i32_type else .u32_type) else if (info.bits <= 64) (if (s) .i64_type else .u64_type) else if (s) .i128_type else .u128_type;
            if (Type.abiSize(ip, rt_ty) == size) return cg.rtCall("int_from_float.zig", name, &.{operand}, rt_ty, dst);
            const tmp = try cg.allocSlot(Type.abiSize(ip, rt_ty), Type.abiAlignment(ip, rt_ty));
            try cg.rtCall("int_from_float.zig", name, &.{operand}, rt_ty, tmp);
            try cg.copyMem(dst, tmp, size);
        },
        else => unreachable,
    }
}

// ---------------------------------------------------------------- wide integers

/// Whether a value of type `ty` read from memory is not simply its bytes:
/// a wide integer that does not fill its limbs, which `loadMem` says may
/// have been written as another type.
pub fn extendsWide(cg: *CodeGen, ty: Index) bool {
    return cg.isWideInt(ty) and Type.intInfo(cg.ip, ty).bits != 8 * Type.abiSize(cg.ip, ty);
}

/// `loadMem` for a value that lives in memory: loads it from `src` to
/// `dst`, as `copyMem` does.
fn copyLoaded(cg: *CodeGen, dst: Mem, src: Mem, ty: Index) Error!void {
    try cg.copyMem(dst, src, Type.abiSize(cg.ip, ty));
    if (cg.extendsWide(ty)) try cg.normalizeWide(dst, ty);
}

fn isWideInt(cg: *CodeGen, ty: Index) bool {
    // An enum is its integer tag.
    const c = Type.class(cg.ip, ty);
    return (c == .int or c == .@"enum") and Type.abiSize(cg.ip, ty) > 8;
}

fn limbCount(cg: *CodeGen, ty: Index) u32 {
    return @intCast(Type.abiSize(cg.ip, ty) / 8);
}

fn limb(m: Mem, i: u32) Mem {
    return m.plus(@as(u64, i) * 8);
}

/// Loads limb `i` of integer `v` into `reg`; limbs past `v`'s own are its
/// extension. Changes no flags.
fn loadLimb(cg: *CodeGen, reg: Reg, v: Val, i: u32) Error!void {
    const n = if (cg.passInRegs(v.ty)) 1 else cg.limbCount(v.ty);
    if (i < n) {
        if (n == 1) return cg.loadVal(reg, v);
        return cg.e.ldr(.dword, reg, try cg.access(limb(v.loc.mem, i), 8, reg));
    }
    if (!cg.signed(v.ty)) return cg.e.movImm(.x, reg, 0);
    try cg.loadLimb(reg, v, n - 1);
    try cg.e.shiftImm(.asr, .x, reg, reg, 63);
}

/// Loads limb `i` of the wide integer at `m`. Changes no flags.
pub fn ldrLimb(cg: *CodeGen, reg: Reg, m: Mem, i: u32) Error!void {
    try cg.e.ldr(.dword, reg, try cg.access(limb(m, i), 8, reg));
}

/// Stores `reg` to limb `i` of the wide integer at `m`. Changes no flags.
fn strLimb(cg: *CodeGen, m: Mem, i: u32, reg: Reg) Error!void {
    try cg.storeReg(limb(m, i), reg, 8);
}

/// The fast path of a 2-limb `@mulWithOverflow(lhs, rhs)` into the tuple
/// at `dst`, whose bit is at `flag`: when both operands are 64-bit values
/// extended (a constant one is checked here), their product is `mul` and
/// `smulh`/`umulh`, exact in 128 bits, which overflows `ty` only when
/// `ty` is narrower than that; then branches to `end`. Otherwise falls
/// through to the general product after it. Uses x9 to x11.
fn wideMulFast(cg: *CodeGen, ty: Index, lhs: Mem, rhs: Mem, lhs_ref: Ref, rhs_ref: Ref, dst: Mem, flag: Mem, end: Encoder.Label) Error!void {
    const e = &cg.e;
    const s = cg.signed(ty);
    const ops = [2]struct { m: Mem, ref: Ref }{ .{ .m = lhs, .ref = lhs_ref }, .{ .m = rhs, .ref = rhs_ref } };
    for (ops) |op| if (op.ref.toInterned()) |v| {
        if ((if (s) cg.ip.intValue(i64, v) == null else cg.ip.intValue(u64, v) == null)) return;
    };
    const slow = try e.newLabel();
    for (ops) |op| if (op.ref.toInterned() == null) {
        try cg.ldrLimb(.x10, op.m, 1);
        if (s) {
            try cg.ldrLimb(.x9, op.m, 0);
            try e.cmp(.x, .x10, .{ .reg = .{ .reg = .x9, .shift = .asr, .amount = 63 } });
            try e.bcond(.ne, slow);
        } else try e.cbz(true, .x, .x10, slow);
    };
    try cg.ldrLimb(.x9, lhs, 0);
    try cg.ldrLimb(.x10, rhs, 0);
    try e.mulHigh(s, .x11, .x9, .x10);
    try e.mul(.x, .x9, .x9, .x10);
    try cg.strLimb(dst, 0, .x9);
    try cg.strLimb(dst, 1, .x11);
    if (Type.intInfo(cg.ip, ty).bits == 128) {
        try cg.storeReg(flag, .zr, 1);
    } else {
        // Overflowed iff normalizing to `ty` changes the high limb.
        try cg.normalizeWide(dst, ty);
        try cg.ldrLimb(.x10, dst, 1);
        try e.cmp(.x, .x10, .r(.x11));
        try e.cset(.x, .x9, .ne);
        try cg.storeReg(flag, .x9, 1);
    }
    try e.b(.{ .label = end });
    e.bind(slow);
}

/// The fast path of a 2-limb division `lhs op rhs` into `dst`: when both
/// operands fit in 64 bits (and, signed, the divisor is not -1, whose
/// quotient of `minInt(i64)` does not), divides them as 64-bit integers
/// and branches to `end`; otherwise falls through to the compiler_rt call
/// after it. A constant divisor is checked here and divided by without a
/// divide where it can be. Uses x9, x10, x11, x13, and x14.
fn wideDivFast(cg: *CodeGen, tag: Inst.Tag, s: bool, lhs: Mem, rhs: Mem, rhs_ref: Ref, dst: Mem, end: Encoder.Label) Error!void {
    const e = &cg.e;
    const d: ?u64 = if (rhs_ref.toInterned()) |v| blk: {
        const d = if (s) @as(u64, @bitCast(cg.ip.intValue(i64, v) orelse return)) else cg.ip.intValue(u64, v) orelse return;
        if (d == 0 or (s and d == std.math.maxInt(u64))) return;
        break :blk d;
    } else null;
    const slow = try e.newLabel();
    const sign_of_x9: Encoder.AddOperand = .{ .reg = .{ .reg = .x9, .shift = .asr, .amount = 63 } };
    if (s) {
        try cg.ldrLimb(.x9, lhs, 0);
        try cg.ldrLimb(.x10, lhs, 1);
        try e.cmp(.x, .x10, sign_of_x9);
        try e.bcond(.ne, slow);
        if (d == null) {
            try cg.ldrLimb(.x10, rhs, 0);
            try cg.ldrLimb(.x11, rhs, 1);
            try e.cmp(.x, .x11, .{ .reg = .{ .reg = .x10, .shift = .asr, .amount = 63 } });
            try e.bcond(.ne, slow);
            // Divisors -1 and 0 (unsigned x10 + 1 <= 1) take the call.
            try e.addSub(.add, .x, .x11, .x10, .{ .imm = 1 });
            try e.cmp(.x, .x11, .{ .imm = 1 });
            try e.bcond(.ls, slow);
        }
    } else {
        try cg.ldrLimb(.x10, lhs, 1);
        if (d == null) {
            try cg.ldrLimb(.x11, rhs, 1);
            try e.logic(.orr, .x, .x10, .x10, .r(.x11));
        }
        try e.cbz(true, .x, .x10, slow);
        try cg.ldrLimb(.x9, lhs, 0);
        if (d == null) try cg.ldrLimb(.x10, rhs, 0);
    }
    if (d) |c| {
        if (!s) {
            try cg.divConst(tag, .x9, c, 64, .x9);
        } else if (@as(i64, @bitCast(c)) >= 1 and tag != .div_ceil) {
            try cg.divConstSigned(tag, .x9, c, 64, .x9);
        } else {
            try e.movImm(.x, .x10, c);
            try cg.divide(tag, s, .x9, .x10, .x9);
        }
    } else try cg.divide(tag, s, .x9, .x10, .x9);
    try cg.strLimb(dst, 0, .x9);
    if (s) {
        try e.shiftImm(.asr, .x, .x9, .x9, 63);
        try cg.strLimb(dst, 1, .x9);
    } else try cg.strLimb(dst, 1, .zr);
    try e.b(.{ .label = end });
    e.bind(slow);
}

/// Sets x9 to zero when wide integers `a` and `b` of the same type are
/// equal: the OR of every limb's XOR. Uses x10.
fn wideEq(cg: *CodeGen, a_ref: Ref, b_ref: Ref) Error!void {
    const a = (try cg.wideVal(a_ref)).loc.mem;
    const b = (try cg.wideVal(b_ref)).loc.mem;
    try cg.ldrLimb(.x9, a, 0);
    try cg.ldrLimb(.x10, b, 0);
    try cg.e.logic(.eor, .x, .x9, .x9, .r(.x10));
    for (1..cg.limbCount(cg.typeOf(a_ref))) |i| {
        try cg.ldrLimb(.x10, a, @intCast(i));
        try cg.e.logic(.eor, .x, .x10, .x10, .r(.x9));
        try cg.ldrLimb(.x9, b, @intCast(i));
        try cg.e.logic(.eor, .x, .x9, .x9, .r(.x10));
    }
    // x9 now holds a ^ b's limbs folded with XOR, which can cancel: redo
    // it with OR.
    try cg.ldrLimb(.x9, a, 0);
    try cg.ldrLimb(.x10, b, 0);
    try cg.e.logic(.eor, .x, .x9, .x9, .r(.x10));
    for (1..cg.limbCount(cg.typeOf(a_ref))) |i| {
        try cg.ldrLimb(.x10, a, @intCast(i));
        try cg.ldrLimb(.x11, b, @intCast(i));
        try cg.e.logic(.eor, .x, .x10, .x10, .r(.x11));
        try cg.e.logic(.orr, .x, .x9, .x9, .r(.x10));
    }
}

/// `v` with a wide integer in memory (materializing a constant).
fn wideVal(cg: *CodeGen, ref: Ref) Error!Val {
    const v = try cg.valOf(ref);
    if (v.loc == .mem or cg.passInRegs(v.ty)) return v;
    return memVal(v.ty, try cg.valMem(v));
}

/// Re-normalizes the wide integer of type `ty` at `m` after an operation
/// that may have changed the bits above its width. Uses x9.
fn normalizeWide(cg: *CodeGen, m: Mem, ty: Index) Error!void {
    const info = Type.intInfo(cg.ip, ty);
    const n = cg.limbCount(ty);
    const top: u32 = (info.bits - 1) / 64;
    const r: u8 = @intCast(info.bits % 64);
    const s = info.signedness == .signed;
    if (r == 0 and top == n - 1) return;
    try cg.ldrLimb(.x9, m, top);
    if (r != 0) {
        try cg.e.bitfield(if (s) .sbfm else .ubfm, .x, .x9, .x9, 0, @intCast(r - 1));
        try cg.strLimb(m, top, .x9);
    }
    if (top + 1 == n) return;
    if (s) try cg.e.shiftImm(.asr, .x, .x9, .x9, 63) else try cg.e.movImm(.x, .x9, 0);
    for (top + 1..n) |i| try cg.strLimb(m, @intCast(i), .x9);
}

/// Integer `v` converted to integer type `ty` at `dst`: truncated or
/// extended.
fn wideCast(cg: *CodeGen, dst: Mem, ty: Index, v: Val) Error!void {
    if (!Type.isInt(cg.ip, v.ty)) {
        // A float's or a vector's bits.
        try cg.copyMem(dst, try cg.valMem(v), @min(Type.abiSize(cg.ip, ty), Type.abiSize(cg.ip, v.ty)));
        return cg.normalizeWide(dst, ty);
    }
    if (cg.passInRegs(ty)) {
        try cg.loadLimb(.x9, v, 0);
        try cg.normalize(.x9, ty);
        return cg.storeReg(dst, .x9, Type.abiSize(cg.ip, ty));
    }
    for (0..cg.limbCount(ty)) |i| {
        try cg.loadLimb(.x9, v, @intCast(i));
        try cg.strLimb(dst, @intCast(i), .x9);
    }
    try cg.normalizeWide(dst, ty);
}

/// `dst = lhs * rhs` over `n` limbs, wrapping. `dst` must not overlap the
/// operands. Uses x0-x7 and x9-x14 past 4 limbs.
fn mulLimbs(cg: *CodeGen, dst: Mem, lhs: Mem, rhs: Mem, n: u32) Error!void {
    const e = &cg.e;
    for (0..n) |i| try cg.strLimb(dst, @intCast(i), .zr);
    // Unrolled, the schoolbook product is n^2/2 multiply steps of code;
    // past a few limbs, loop over the columns instead.
    if (n > 4) return cg.mulLimbsLoop(dst, lhs, rhs, n);
    for (0..n) |i| {
        // x14 carries the high half into the next column.
        try e.movImm(.x, .x14, 0);
        for (0..n - i) |j| {
            const k: u32 = @intCast(i + j);
            try cg.ldrLimb(.x9, lhs, @intCast(i));
            try cg.ldrLimb(.x10, rhs, @intCast(j));
            try e.mul(.x, .x11, .x9, .x10);
            try cg.ldrLimb(.x13, dst, k);
            if (k == n - 1) {
                // The last column keeps only the low half.
                try e.addSub(.add, .x, .x11, .x11, .r(.x14));
                try e.addSub(.add, .x, .x13, .x13, .r(.x11));
                try cg.strLimb(dst, k, .x13);
                continue;
            }
            try e.mulHigh(false, .x12, .x9, .x10);
            try e.addSub(.adds, .x, .x11, .x11, .r(.x14));
            try e.carry(.adc, .x, .x12, .x12, .zr);
            try e.addSub(.adds, .x, .x13, .x13, .r(.x11));
            try e.carry(.adc, .x, .x14, .x12, .zr);
            try cg.strLimb(dst, k, .x13);
        }
    }
}

/// How a factor of a two-limb product extends its low limb into the high
/// one: with zeros, with its sign, or both, when the low limb's top bit is
/// clear. `imm` is the low limb of a constant.
pub const Ext = struct { zero: bool, sign: bool, imm: ?u64 = null };

/// The extension of product factor `ref`, when it is a constant or a
/// widened integer of at most 64 bits.
pub fn factorExt(cg: *CodeGen, ref: Ref) ?Ext {
    const ip = cg.ip;
    const ir = cg.ir;
    if (ref.toInterned()) |v| {
        if (ip.keyTag(v) != .int) return null;
        return switch (ip.keyPayload(.int, v).storage) {
            .u64 => |u| .{ .zero = true, .sign = u >> 63 == 0, .imm = u },
            .i64 => |i| .{ .zero = i >= 0, .sign = true, .imm = @bitCast(i) },
            .big => null,
        };
    }
    const i = ref.toIndex().?;
    if (ir.instructions.items(.tag)[@backingInt(i)] != .intcast) return null;
    const src_ty = cg.typeOf(ir.instructions.items(.data)[@backingInt(i)].ty_op.operand);
    if (Type.class(ip, src_ty) != .int) return null;
    const info = Type.intInfo(ip, src_ty);
    if (info.bits > 64) return null;
    if (info.signedness == .signed) return .{ .zero = false, .sign = true };
    return .{ .zero = true, .sign = info.bits < 64 };
}

/// `dst = lhs * rhs` for a two-limb product whose factors are extended
/// 64-bit values (`factorExt`): one `mul` and one `umulh` or `smulh`, plus
/// a correction of the high half when one factor is a zero-extended value
/// with its top bit set and the other a sign-extended one. False, with
/// nothing emitted, for other products. Uses x9-x13.
fn mulWide(cg: *CodeGen, dst: Mem, lhs: Ref, rhs: Ref) Error!bool {
    const e = &cg.e;
    if (cg.limbCount(cg.typeOf(lhs)) != 2) return false;
    const a = cg.factorExt(lhs) orelse return false;
    const b = cg.factorExt(rhs) orelse return false;
    for ([_]Reg{ .x9, .x10 }, [_]Ref{ lhs, rhs }, [_]Ext{ a, b }) |reg, ref, x| {
        if (x.imm) |imm| try e.movImm(.x, reg, imm) else try cg.loadLimb(reg, try cg.wideVal(ref), 0);
    }
    try cg.mulExt(.x11, .x12, .x9, .x10, a, b);
    try cg.strLimb(dst, 0, .x11);
    try cg.strLimb(dst, 1, .x12);
    return true;
}

/// `hi:lo = x * y` for factors `x` and `y`, the low limbs of values
/// extended as `a` and `b` say (`factorExt`): one `mul` and one `umulh`
/// or `smulh`, plus a correction of the high half when one factor is a
/// zero-extended value with its top bit set and the other a sign-extended
/// one. Writes `hi` first, then `lo`; uses x13 (none of the others).
pub fn mulExt(cg: *CodeGen, lo: Reg, hi: Reg, x: Reg, y: Reg, a: Ext, b: Ext) Error!void {
    const e = &cg.e;
    const unsigned = a.zero and b.zero;
    try e.mulHigh(!unsigned and a.sign and b.sign, hi, x, y);
    if (!unsigned and !(a.sign and b.sign)) {
        // One factor is u (zero-extended, its top bit set or not), the
        // other s (sign-extended): u * s is umulh(u, s) less u << 64 when
        // s is negative.
        const u: Reg, const s: Reg = if (a.zero) .{ x, y } else .{ y, x };
        try e.logic(.@"and", .x, .x13, u, .{ .reg = .{ .reg = s, .shift = .asr, .amount = 63 } });
        try e.addSub(.sub, .x, hi, hi, .r(.x13));
    }
    try e.mul(.x, lo, x, y);
}

/// Shifts the wide integer `v` of type `ty` by the constant `k`, less
/// than its width, into `dst`: each result limb combines at most two of
/// `v`'s, or its extension past them. Uses x9 and x10.
fn shiftWideConst(cg: *CodeGen, left: bool, dst: Mem, ty: Index, v: Val, k: u32) Error!void {
    const e = &cg.e;
    const n = cg.limbCount(ty);
    const q = k / 64;
    const r: u6 = @intCast(k % 64);
    const s = cg.signed(ty);
    for (0..n) |j| {
        // Left shifts write the high limbs first and right shifts the low
        // ones, so `dst` may be `v`'s memory.
        const i: u32 = @intCast(if (left) n - 1 - j else j);
        if (left) {
            // (v[i-q] << r) | (v[i-q-1] >> (64 - r))
            if (i < q) {
                try cg.strLimb(dst, i, .zr);
                continue;
            }
            try cg.loadLimb(.x9, v, i - q);
            if (r != 0) {
                try e.shiftImm(.lsl, .x, .x9, .x9, r);
                if (i > q) {
                    try cg.loadLimb(.x10, v, i - q - 1);
                    try e.logic(.orr, .x, .x9, .x9, .{ .reg = .{ .reg = .x10, .shift = .lsr, .amount = @intCast(64 - @as(u7, r)) } });
                }
            }
        } else {
            // (v[i+q] >> r) | (v[i+q+1] << (64 - r)), limbs past n the
            // extension.
            if (i + q >= n and !s) {
                try cg.strLimb(dst, i, .zr);
                continue;
            }
            try cg.loadLimb(.x9, v, i + q);
            if (r != 0) {
                if (i + q + 1 < n or s) {
                    try cg.loadLimb(.x10, v, i + q + 1);
                    try e.shiftImm(.lsr, .x, .x9, .x9, r);
                    try e.logic(.orr, .x, .x9, .x9, .{ .reg = .{ .reg = .x10, .shift = .lsl, .amount = @intCast(64 - @as(u7, r)) } });
                } else {
                    try e.shiftImm(.lsr, .x, .x9, .x9, r);
                }
            }
        }
        try cg.strLimb(dst, i, .x9);
    }
    try cg.normalizeWide(dst, ty);
}

fn mulLimbsLoop(cg: *CodeGen, dst: Mem, lhs: Mem, rhs: Mem, n: u32) Error!void {
    const e = &cg.e;
    const indexed = struct {
        fn f(base: Reg, index: Reg) Encoder.Mem {
            return .{ .base = base, .offset = .{ .index = .{ .reg = index, .scaled = true } } };
        }
    }.f;
    // x0, x1, x2 address lhs, rhs, and dst; x3 = i (lhs limb), x5 = j
    // (rhs limb), x4 = carry, x6 = n - 1 - i (the column that keeps only
    // the low half), x7 = i + j.
    try cg.addrTo(.x0, lhs);
    try cg.addrTo(.x1, rhs);
    try cg.addrTo(.x2, dst);
    const outer = try e.newLabel();
    const inner = try e.newLabel();
    const last = try e.newLabel();
    try e.movImm(.x, .x3, 0);
    e.bind(outer);
    try e.movImm(.x, .x4, 0);
    try e.movImm(.x, .x5, 0);
    try e.movImm(.x, .x6, n - 1);
    try e.addSub(.sub, .x, .x6, .x6, .r(.x3));
    e.bind(inner);
    try e.cmp(.x, .x5, .r(.x6));
    try e.bcond(.hs, last);
    try e.ldr(.dword, .x9, indexed(.x0, .x3));
    try e.ldr(.dword, .x10, indexed(.x1, .x5));
    try e.mul(.x, .x11, .x9, .x10);
    try e.mulHigh(false, .x12, .x9, .x10);
    try e.addSub(.adds, .x, .x11, .x11, .r(.x4));
    try e.carry(.adc, .x, .x12, .x12, .zr);
    try e.addSub(.add, .x, .x7, .x3, .r(.x5));
    try e.ldr(.dword, .x13, indexed(.x2, .x7));
    try e.addSub(.adds, .x, .x13, .x13, .r(.x11));
    try e.carry(.adc, .x, .x4, .x12, .zr);
    try e.str(.dword, .x13, indexed(.x2, .x7));
    try e.addSub(.add, .x, .x5, .x5, .{ .imm = 1 });
    try e.b(.{ .label = inner });
    e.bind(last);
    try e.ldr(.dword, .x9, indexed(.x0, .x3));
    try e.ldr(.dword, .x10, indexed(.x1, .x5));
    try e.mulAdd(.madd, .x, .x11, .x9, .x10, .x4);
    try e.addSub(.add, .x, .x7, .x3, .r(.x5));
    try e.ldr(.dword, .x13, indexed(.x2, .x7));
    try e.addSub(.add, .x, .x13, .x13, .r(.x11));
    try e.str(.dword, .x13, indexed(.x2, .x7));
    try e.addSub(.add, .x, .x3, .x3, .{ .imm = 1 });
    try e.movImm(.x, .x9, n);
    try e.cmp(.x, .x3, .r(.x9));
    try e.bcond(.lo, outer);
}

/// Shifts the wide integer `v` of type `ty` by `amount` (less than its
/// width) into `dst`, through a buffer that pads it with zeros (left) or
/// its extension (right), so that each result limb combines two limbs.
fn shiftWide(cg: *CodeGen, left: bool, dst: Mem, ty: Index, v: Val, amount: Val) Error!void {
    const e = &cg.e;
    const n = cg.limbCount(ty);
    const buf = try cg.allocSlot(@as(u64, n) * 16, 8);
    const src_half = if (left) limb(buf, n) else buf;
    const pad_half = if (left) buf else limb(buf, n);
    try cg.copyMem(src_half, v.loc.mem, @as(u64, n) * 8);
    if (left) try e.movImm(.x, .x9, 0) else try cg.loadLimb(.x9, v, n);
    for (0..n) |i| try cg.strLimb(pad_half, @intCast(i), .x9);
    // x12 = the limb the result starts from; x10 = the bit shift, x11 =
    // 63 - x10.
    try cg.loadVal(.x10, amount);
    try e.shiftImm(.lsr, .x, .x13, .x10, 6);
    try cg.addrTo(.x12, src_half);
    try e.addSub(if (left) .sub else .add, .x, .x12, .x12, .{ .reg = .{ .reg = .x13, .amount = 3 } });
    try e.logic(.@"and", .x, .x10, .x10, .{ .imm = 63 });
    try e.logic(.eor, .x, .x11, .x10, .{ .imm = 63 });
    for (0..n) |i| {
        const d: i32 = @intCast(i * 8);
        // left: (a << c) | ((b >> 1) >> (63 - c)), b the limb below;
        // right: (a >> c) | ((b << 1) << (63 - c)), b the limb above.
        try e.ldr(.dword, .x9, .at(.x12, d));
        try e.ldr(.dword, .x13, .at(.x12, if (left) d - 8 else d + 8));
        try e.shiftReg(if (left) .lsl else .lsr, .x, .x9, .x9, .x10);
        try e.shiftImm(if (left) .lsr else .lsl, .x, .x13, .x13, 1);
        try e.shiftReg(if (left) .lsr else .lsl, .x, .x13, .x13, .x11);
        try e.logic(.orr, .x, .x9, .x9, .r(.x13));
        try cg.strLimb(dst, @intCast(i), .x9);
    }
    try cg.normalizeWide(dst, ty);
}

/// Calls `name(dst, u, v, bits)`, one of compiler_rt's division helpers for
/// integers of `ty`. The signed helpers clobber `u` and `v`, so they get
/// copies.
fn divEi4(cg: *CodeGen, file: []const u8, name: []const u8, dst: Mem, u: Mem, v: Mem, ty: Index) Error!void {
    const key: SymbolKey = .fromName(try cg.emit.requestCompilerRt(file, name));
    var u_arg = u;
    var v_arg = v;
    if (cg.signed(ty)) {
        const size = Type.abiSize(cg.ip, ty);
        u_arg = try cg.allocSlot(size, 16);
        v_arg = try cg.allocSlot(size, 16);
        try cg.copyMem(u_arg, u, size);
        try cg.copyMem(v_arg, v, size);
    }
    try cg.addrTo(.x0, dst);
    try cg.addrTo(.x1, u_arg);
    try cg.addrTo(.x2, v_arg);
    try cg.e.movImm(.x, .x3, Type.intInfo(cg.ip, ty).bits);
    try cg.saveTrace();
    try cg.e.bl(.{ .sym = key });
    try cg.restoreTrace();
}

/// Instructions on wide integers.
fn genWide(cg: *CodeGen, inst: Inst.Index, tag: Inst.Tag, data: Inst.Data) Error!void {
    if (int128.lowers(cg, inst) != null) return int128.gen(cg, inst, tag, data);
    const ip = cg.ip;
    const e = &cg.e;
    switch (tag) {
        .add_wrap, .sub_wrap, .bit_and, .bit_or, .xor => {
            const ty = cg.typeOf(data.bin_op.lhs);
            const dst = try cg.resultMem(inst, ty) orelse return;
            const lhs = (try cg.wideVal(data.bin_op.lhs)).loc.mem;
            const rhs = (try cg.wideVal(data.bin_op.rhs)).loc.mem;
            for (0..cg.limbCount(ty)) |i_| {
                const i: u32 = @intCast(i_);
                try cg.ldrLimb(.x9, lhs, i);
                try cg.ldrLimb(.x10, rhs, i);
                switch (tag) {
                    .add_wrap => if (i == 0) try e.addSub(.adds, .x, .x9, .x9, .r(.x10)) else try e.carry(.adcs, .x, .x9, .x9, .x10),
                    .sub_wrap => if (i == 0) try e.addSub(.subs, .x, .x9, .x9, .r(.x10)) else try e.carry(.sbcs, .x, .x9, .x9, .x10),
                    .bit_and => try e.logic(.@"and", .x, .x9, .x9, .r(.x10)),
                    .bit_or => try e.logic(.orr, .x, .x9, .x9, .r(.x10)),
                    else => try e.logic(.eor, .x, .x9, .x9, .r(.x10)),
                }
                try cg.strLimb(dst, i, .x9);
            }
            if (tag == .add_wrap or tag == .sub_wrap) try cg.normalizeWide(dst, ty);
        },
        .mul_wrap => {
            const ty = cg.typeOf(data.bin_op.lhs);
            const dst = try cg.resultMem(inst, ty) orelse return;
            if (!try cg.mulWide(dst, data.bin_op.lhs, data.bin_op.rhs)) {
                try cg.mulLimbs(dst, (try cg.wideVal(data.bin_op.lhs)).loc.mem, (try cg.wideVal(data.bin_op.rhs)).loc.mem, cg.limbCount(ty));
            }
            try cg.normalizeWide(dst, ty);
        },
        .shl, .shr => {
            const ty = cg.typeOf(data.bin_op.lhs);
            const dst = try cg.resultMem(inst, ty) orelse return;
            const v = try cg.wideVal(data.bin_op.lhs);
            if (data.bin_op.rhs.toInterned()) |k| if (ip.keyTag(k) == .int) return cg.shiftWideConst(tag == .shl, dst, ty, v, @intCast(intBits(ip, k)));
            try cg.shiftWide(tag == .shl, dst, ty, v, try cg.valOf(data.bin_op.rhs));
        },
        .not => {
            const ty = data.ty_op.ty;
            const dst = try cg.resultMem(inst, ty) orelse return;
            const src = (try cg.wideVal(data.ty_op.operand)).loc.mem;
            for (0..cg.limbCount(ty)) |i| {
                try cg.ldrLimb(.x9, src, @intCast(i));
                try e.mvn(.x, .x9, .x9);
                try cg.strLimb(dst, @intCast(i), .x9);
            }
            try cg.normalizeWide(dst, ty);
        },
        .cmp_lt, .cmp_lte, .cmp_eq, .cmp_gte, .cmp_gt, .cmp_neq => {
            const dst = try cg.resultMem(inst, .bool_type) orelse return;
            const ty = cg.typeOf(data.bin_op.lhs);
            const n = cg.limbCount(ty);
            if (tag == .cmp_eq or tag == .cmp_neq) {
                try cg.wideEq(data.bin_op.lhs, data.bin_op.rhs);
                try e.cmp(.x, .x9, .{ .imm = 0 });
                try e.cset(.x, .x9, if (tag == .cmp_eq) .eq else .ne);
                return cg.storeReg(dst, .x9, 1);
            }
            var a = (try cg.wideVal(data.bin_op.lhs)).loc.mem;
            var b = (try cg.wideVal(data.bin_op.rhs)).loc.mem;
            // The flags of `a - b` over all limbs: `>` and `<=` swap.
            if (tag == .cmp_gt or tag == .cmp_lte) std.mem.swap(Mem, &a, &b);
            for (0..n) |i| {
                try cg.ldrLimb(.x9, a, @intCast(i));
                try cg.ldrLimb(.x10, b, @intCast(i));
                if (i == 0) try e.cmp(.x, .x9, .r(.x10)) else try e.carry(.sbcs, .x, .zr, .x9, .x10);
            }
            const s = cg.signed(ty);
            try e.cset(.x, .x9, switch (tag) {
                .cmp_lt, .cmp_gt => if (s) .lt else .lo,
                else => if (s) .ge else .hs,
            });
            try cg.storeReg(dst, .x9, 1);
        },
        .intcast, .trunc, .bitcast => {
            const ty = data.ty_op.ty;
            const dst = try cg.resultMem(inst, ty) orelse return;
            try cg.wideCast(dst, ty, try cg.wideVal(data.ty_op.operand));
        },
        .div_trunc, .div_floor, .div_ceil, .rem, .mod => {
            const ty = cg.typeOf(data.bin_op.lhs);
            const dst = try cg.resultMem(inst, ty) orelse return;
            const n = cg.limbCount(ty);
            const lhs = try cg.wideVal(data.bin_op.lhs);
            const rhs = try cg.wideVal(data.bin_op.rhs);
            const s = cg.signed(ty);
            const want_q = tag == .div_trunc or tag == .div_floor or tag == .div_ceil;
            const adjust = tag == .div_ceil or (s and (tag == .div_floor or tag == .mod));
            const rem = if (want_q and adjust) try cg.allocSlot(@as(u64, n) * 8, 16) else dst;
            const end = try e.newLabel();
            if (n == 2) {
                try cg.wideDivFast(tag, s, lhs.loc.mem, rhs.loc.mem, data.bin_op.rhs, dst, end);
                const rt_ty: Index = if (s) .i128_type else .u128_type;
                const l: Val = .{ .ty = rt_ty, .loc = lhs.loc };
                const r: Val = .{ .ty = rt_ty, .loc = rhs.loc };
                if (want_q and adjust and s) {
                    // One call for the quotient; the remainder is `a - q * b`
                    // (`__divmodti4` would bring in all of int.zig).
                    try cg.rtCall("udivmod.zig", "__divti3", &.{ l, r }, rt_ty, dst);
                    try cg.mulLimbs(rem, dst, rhs.loc.mem, 2);
                    try cg.ldrLimb(.x9, lhs.loc.mem, 0);
                    try cg.ldrLimb(.x10, rem, 0);
                    try e.addSub(.subs, .x, .x9, .x9, .r(.x10));
                    try cg.strLimb(rem, 0, .x9);
                    try cg.ldrLimb(.x9, lhs.loc.mem, 1);
                    try cg.ldrLimb(.x10, rem, 1);
                    try e.carry(.sbcs, .x, .x9, .x9, .x10);
                    try cg.strLimb(rem, 1, .x9);
                } else if (want_q and adjust) {
                    // One call for both the quotient and the remainder.
                    const rem_ptr: Val = .{ .ty = .usize_type, .loc = .{ .addr = rem } };
                    try cg.rtCall("udivmod.zig", "__udivmodti4", &.{ l, r, rem_ptr }, rt_ty, dst);
                } else if (want_q) {
                    try cg.rtCall("udivmod.zig", if (s) "__divti3" else "__udivti3", &.{ l, r }, rt_ty, dst);
                } else try cg.rtCall("udivmod.zig", if (s) "__modti3" else "__umodti3", &.{ l, r }, rt_ty, rem);
            } else {
                const file = if (s) "divmodei4.zig" else "udivmodei4.zig";
                const q_name = if (s) "__divei4" else "__udivei4";
                const r_name = if (s) "__modei4" else "__umodei4";
                if (adjust or !want_q) try cg.divEi4(file, r_name, rem, lhs.loc.mem, rhs.loc.mem, ty);
                if (want_q) try cg.divEi4(file, q_name, dst, lhs.loc.mem, rhs.loc.mem, ty);
            }
            if (!adjust) return e.bind(end);
            // Adjust when the remainder is non-zero and, for floor and mod,
            // its sign differs from the divisor's; for ceil, when the exact
            // quotient is positive.
            const done = try e.newLabel();
            try cg.ldrLimb(.x9, rem, 0);
            for (1..n) |i| {
                try cg.ldrLimb(.x10, rem, @intCast(i));
                try e.logic(.orr, .x, .x9, .x9, .r(.x10));
            }
            try e.cbz(false, .x, .x9, done);
            if (s) {
                try cg.ldrLimb(.x9, rem, n - 1);
                try cg.ldrLimb(.x10, rhs.loc.mem, n - 1);
                try e.logic(.eor, .x, .x9, .x9, .r(.x10));
                try e.tbz(tag == .div_ceil, .x9, 63, done);
            }
            for (0..n) |i_| {
                const i: u32 = @intCast(i_);
                try cg.ldrLimb(.x9, dst, i);
                switch (tag) {
                    .div_floor => if (i == 0) try e.addSub(.subs, .x, .x9, .x9, .{ .imm = 1 }) else try e.carry(.sbcs, .x, .x9, .x9, .zr),
                    .div_ceil => if (i == 0) try e.addSub(.adds, .x, .x9, .x9, .{ .imm = 1 }) else try e.carry(.adcs, .x, .x9, .x9, .zr),
                    else => {
                        try cg.ldrLimb(.x10, rhs.loc.mem, i);
                        if (i == 0) try e.addSub(.adds, .x, .x9, .x9, .r(.x10)) else try e.carry(.adcs, .x, .x9, .x9, .x10);
                    },
                }
                try cg.strLimb(dst, i, .x9);
            }
            e.bind(done);
            e.bind(end);
        },
        .add_with_overflow, .sub_with_overflow, .mul_with_overflow => {
            const bin = cg.ir.extraData(Ir.Bin, data.ty_pl.payload).data;
            const tuple_ty = data.ty_pl.ty;
            const ty = cg.typeOf(bin.lhs);
            const dst = try cg.resultMem(inst, tuple_ty) orelse return;
            const flag = dst.plus(Type.fieldOffset(ip, tuple_ty, 1));
            const n = cg.limbCount(ty);
            const lhs = try cg.wideVal(bin.lhs);
            const rhs = try cg.wideVal(bin.rhs);
            const info = Type.intInfo(ip, ty);
            const s = info.signedness == .signed;
            // The exact result, in `n` limbs (add, sub) or `2n` (mul).
            const wide_n = if (tag == .mul_with_overflow) 2 * n else n;
            const raw = try cg.allocSlot(@as(u64, wide_n) * 8, 8);
            const end = try e.newLabel();
            defer e.bind(end);
            if (tag == .mul_with_overflow and n == 2) try cg.wideMulFast(ty, lhs.loc.mem, rhs.loc.mem, bin.lhs, bin.rhs, dst, flag, end);
            if (tag == .mul_with_overflow) {
                // Products of the operands extended to 2n limbs are exact.
                const a = try cg.allocSlot(@as(u64, wide_n) * 8, 8);
                const b = try cg.allocSlot(@as(u64, wide_n) * 8, 8);
                for (0..wide_n) |i| {
                    try cg.loadLimb(.x9, lhs, @intCast(i));
                    try cg.strLimb(a, @intCast(i), .x9);
                    try cg.loadLimb(.x9, rhs, @intCast(i));
                    try cg.strLimb(b, @intCast(i), .x9);
                }
                try cg.mulLimbs(raw, a, b, wide_n);
            } else {
                const add = tag == .add_with_overflow;
                for (0..n) |i_| {
                    const i: u32 = @intCast(i_);
                    try cg.ldrLimb(.x9, lhs.loc.mem, i);
                    try cg.ldrLimb(.x10, rhs.loc.mem, i);
                    if (i == 0) {
                        try e.addSub(if (add) .adds else .subs, .x, .x9, .x9, .r(.x10));
                    } else {
                        try e.carry(if (add) .adcs else .sbcs, .x, .x9, .x9, .x10);
                    }
                    try cg.strLimb(raw, i, .x9);
                }
                if (info.bits == 64 * n) {
                    // Full limbs: the carry or overflow flag of the top limb.
                    try e.cset(.x, .x9, if (s) .vs else if (add) .hs else .lo);
                    try cg.storeReg(flag, .x9, 1);
                    return cg.copyMem(dst, raw, @as(u64, n) * 8);
                }
            }
            // Overflowed iff the exact result differs from the truncated
            // result extended back.
            try cg.copyMem(dst, raw, @as(u64, n) * 8);
            try cg.normalizeWide(dst, ty);
            try e.movImm(.x, .x11, 0);
            const res: Val = memVal(ty, dst);
            for (0..wide_n) |i| {
                try cg.loadLimb(.x9, res, @intCast(i));
                try cg.ldrLimb(.x10, raw, @intCast(i));
                try e.logic(.eor, .x, .x9, .x9, .r(.x10));
                try e.logic(.orr, .x, .x11, .x11, .r(.x9));
            }
            try e.cmp(.x, .x11, .{ .imm = 0 });
            try e.cset(.x, .x9, .ne);
            try cg.storeReg(flag, .x9, 1);
        },
        else => unreachable,
    }
}

/// `@clz`, `@ctz`, `@popCount`, `@byteSwap`, and `@bitReverse` of a wide
/// integer, limb by limb.
fn wideBitOp(cg: *CodeGen, inst: Inst.Index, tag: Inst.Tag, data: Inst.Data) Error!void {
    const e = &cg.e;
    const ty = data.ty_op.ty;
    const dst = try cg.resultMem(inst, ty) orelse return;
    const src_ty = cg.typeOf(data.ty_op.operand);
    const src = (try cg.wideVal(data.ty_op.operand)).loc.mem;
    const bits = Type.intInfo(cg.ip, src_ty).bits;
    // Limbs holding the operand's bits, and the bits of the top one.
    const n: u32 = (bits + 63) / 64;
    const r: u8 = @intCast(bits - (n - 1) * 64);
    switch (tag) {
        .clz, .ctz => {
            // x9 = the count so far; stop at the first limb with a set bit.
            const done = try e.newLabel();
            try e.movImm(.x, .x9, 0);
            for (0..n) |k| {
                const i: u32 = @intCast(if (tag == .clz) n - 1 - k else k);
                try cg.ldrLimb(.x10, src, i);
                const own: u8 = if (i == n - 1) r else 64;
                if (tag == .clz) {
                    // The top limb's bits, at the top of the register.
                    if (own != 64) try e.shiftImm(.lsl, .x, .x10, .x10, @intCast(64 - own));
                    try e.bitOp(.clz, .x, .x11, .x10);
                } else {
                    if (own != 64) try e.bitfield(.ubfm, .x, .x10, .x10, 0, @intCast(own - 1));
                    try e.bitOp(.rbit, .x, .x11, .x10);
                    try e.bitOp(.clz, .x, .x11, .x11);
                }
                if (own != 64) {
                    // An empty top limb counts its own bits only.
                    try e.movImm(.x, .x12, own);
                    try e.cmp(.x, .x10, .{ .imm = 0 });
                    try e.csel(.csel, .x, .x11, .x12, .x11, .eq);
                }
                try e.addSub(.add, .x, .x9, .x9, .r(.x11));
                try e.cbz(true, .x, .x10, done);
            }
            e.bind(done);
            try cg.storeReg(dst, .x9, Type.abiSize(cg.ip, ty));
        },
        .popcount => {
            try e.movImm(.x, .x9, 0);
            for (0..n) |i| {
                try cg.ldrLimb(.x10, src, @intCast(i));
                if (i == n - 1 and r != 64) try e.bitfield(.ubfm, .x, .x10, .x10, 0, @intCast(r - 1));
                try e.fmovFromGpr(.f64, .v0, .x, .x10);
                try e.cnt(.v0, .v0);
                try e.addv(.v0, .v0);
                try e.fmovToGpr(.w, .x10, .f32, .v0);
                try e.addSub(.add, .x, .x9, .x9, .r(.x10));
            }
            try cg.storeReg(dst, .x9, Type.abiSize(cg.ip, ty));
        },
        .byte_swap, .bit_reverse => {
            // Reverse the n limbs, each reversed in itself, then shift the
            // result down by the bits above the operand's width.
            for (0..n) |i| {
                try cg.ldrLimb(.x9, src, @intCast(n - 1 - i));
                try e.bitOp(if (tag == .byte_swap) .rev else .rbit, .x, .x9, .x9);
                try cg.strLimb(dst, @intCast(i), .x9);
            }
            if (r != 64) {
                const sh: u6 = @intCast(64 - r);
                for (0..n) |i| {
                    try cg.ldrLimb(.x9, dst, @intCast(i));
                    try e.shiftImm(.lsr, .x, .x9, .x9, sh);
                    if (i + 1 < n) {
                        try cg.ldrLimb(.x10, dst, @intCast(i + 1));
                        try e.logic(.orr, .x, .x9, .x9, .{ .reg = .{ .reg = .x10, .amount = @intCast(64 - @as(u7, sh)) } });
                    }
                    try cg.strLimb(dst, @intCast(i), .x9);
                }
            }
            try cg.normalizeWide(dst, ty);
        },
        else => unreachable,
    }
}

const FmtType = struct {
    ip: *const InternPool,
    ty: Index,
    pub fn format(f: FmtType, w: *Io.Writer) Io.Writer.Error!void {
        try IrPrint.printType(f.ip, f.ty, w);
    }
};

fn fmtType(cg: *CodeGen, ty: Index) FmtType {
    return .{ .ip = cg.ip, .ty = ty };
}
