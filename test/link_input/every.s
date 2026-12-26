# One of each kind of section, symbol and relocation that ElfInput reads,
# for its test of damaged objects.
	.section .text.once,"axG",@progbits,once,comdat
	.weak once
	.type once,@function
once:
	.cfi_startproc
	ret
	.cfi_endproc
	.text
	.globl entry
	.type entry,@function
entry:
	.cfi_startproc
	.cfi_personality 3, personality
	call once
	call external@PLT
	movq external@GOTPCREL(%rip), %rax
	call *once@GOTPCREL(%rip)
	leaq .Lwide(%rip), %rdi
	movl $.Lname, %esi
	movq .Leight(%rip), %rdx
	movq %fs:local@tpoff, %rcx
	movq local@gottpoff(%rip), %rcx
	.byte 0x66
	leaq local@tlsgd(%rip), %rdi
	.value 0x6666
	rex64
	call __tls_get_addr@PLT
	leaq local@tlsdesc(%rip), %rax
	call *local@tlscall(%rax)
	movq absolute, %rax
	ret
	.cfi_endproc
	.size entry, .-entry
	.globl absolute
absolute = 0x1234
	.reloc ., R_X86_64_NONE, once
	.section .rodata.str1.1,"aMS",@progbits,1
.Lname:	.asciz "name"
	.asciz "another"
	.section .rodata.str4.4,"aMS",@progbits,4
	.balign 4
.Lwide:	.long 1, 2, 0
	.section kept_strings,"aMS",@progbits,1
.Lkept:	.asciz "kept"
	.section .note.every,"a",@note
	.balign 4
	.long 4, 4, 1
	.asciz "abc"
.Lnote:	.long 42
	.section .rodata.cst8,"aM",@progbits,8
	.balign 8
.Leight: .quad 8
	.section .rodata.cst16,"aM",@progbits,16
	.balign 16
	.quad entry, once
	.section .tdata,"awT",@progbits
	.balign 8
local:	.quad 1
	.section .tbss,"awT",@nobits
	.zero 8
	.section .init_array.5,"aw",@init_array
	.balign 8
	.quad entry
	.section kept,"aw",@progbits
	.quad entry
	.data
	.weak undefined
	.quad undefined, .Lname + 1, shared, .Lkept, .Lnote
	.bss
	.zero 64
	.hidden shared
	.comm shared, 16, 8
	.section .note.GNU-stack,"",@progbits
