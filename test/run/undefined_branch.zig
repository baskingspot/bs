//! exit: 0
// A branch on a bool reads its low bit, as upstream's backends do, so an
// undefined one, the byte 0xaa, is false. Projects rely on it without
// knowing: a struct left `undefined` but for the fields a test needs. An
// undefined optional is not null, whether or not it fits a register.
const S = struct { flag: bool, other: bool, set: bool, small: ?u8, medium: ?u16, large: ?u64 };
noinline fn branch(s: *const S) u8 {
    if (s.flag) return 1;
    if (s.flag or s.other) return 2;
    if (!s.set) return 3;
    while (s.other) return 4;
    if (s.small == null or s.medium == null or s.large == null) return 7;
    if (s.flag == true or true == s.flag or s.flag != false) return 8;
    if (s.flag == false and false == s.flag and s.flag != true) {} else return 9;
    return if (s.flag and s.set) 5 else 0;
}
pub fn main() u8 {
    var s: S = undefined;
    s.set = true;
    const p: *volatile S = &s;
    if (@as(*const volatile u8, @ptrCast(&p.flag)).* != 0xaa) return 6;
    return branch(&s);
}
