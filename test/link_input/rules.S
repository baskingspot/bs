/* Three kinds of object for rules_main.zig: this one, the one with SECOND,
 * which shares its names, and the one with SAME, linked twice. */
	.section .note.GNU-stack,"",@progbits
#ifdef SAME
	.section .init_array,"aw",@init_array
	.balign 8
	.quad rules_ctor
	.text
rules_ctor:
	incl rules_ctors(%rip)
	ret
#else
/* A group that is not a COMDAT one: each object's is kept. */
	.section .text.rules_group,"axG",@progbits,rules_group
#ifdef SECOND
	.globl rules_second
rules_second:
#else
	.globl rules_first
rules_first:
#endif
	ret
/* Entries that the program finds between the section's bounds. */
	.section rules_set,"aw",@progbits
#ifdef SECOND
	.balign 8
	.long 30
#else
	.long 1, 2
	.byte 4
#endif
/* What GCC makes of a static in a C++ inline function. */
	.section .data.rules_unique,"awG",@progbits,rules_unique,comdat
	.type rules_unique,@gnu_unique_object
	.balign 4
rules_unique:
	.long 5
	.text
#ifdef SECOND
	.globl rules_unique2
rules_unique2:
#else
	.globl rules_unique1
rules_unique1:
#endif
	leaq rules_unique(%rip), %rax
	ret
/* A call graph profile, whose relocations LLVM writes as REL. */
#ifdef SECOND
	.cg_profile rules_unique2, rules_first, 10
#endif
/* A weak definition and a COMMON symbol, in both orders. */
	.data
	.balign 4
#ifdef SECOND
	.comm rules_common1,4,4
	.weak rules_common2
rules_common2:
	.long 7
#else
	.globl rules_ctors
rules_ctors:
	.long 0
	.weak rules_common1
rules_common1:
	.long 7
	.comm rules_common2,4,4
#endif
#endif
