# GCC 14.2's code for tls.c (-O1 -fPIC, its names prefixed), whose sequences
# differ from Clang's: the link relaxes both. gcc_tls_noplt has those of
# -fno-plt.
	.file	"tls.c"
	.text
	.globl	gcc_tls
	.type	gcc_tls, @function
gcc_tls:
	pushq	%rbp
	pushq	%rbx
	subq	$8, %rsp
	leaq	tls_ld@tlsld(%rip), %rdi
	call	__tls_get_addr@PLT
	movq	%rax, %rbp
	movl	tls_ld@dtpoff(%rax), %eax
	leal	1(%rax), %ebx
	movl	%ebx, tls_ld@dtpoff(%rbp)
	data16	leaq	gcc_gd@tlsgd(%rip), %rdi
	.value	0x6666
	rex64
	call	__tls_get_addr@PLT
	imull	$100, (%rax), %eax
	addl	%ebx, %eax
	addq	$8, %rsp
	popq	%rbx
	popq	%rbp
	ret
	.size	gcc_tls, .-gcc_tls
	.globl	gcc_tls_noplt
	.type	gcc_tls_noplt, @function
gcc_tls_noplt:
	pushq	%rbx
	data16	leaq	gcc_ie_var@tlsgd(%rip), %rdi
	.byte	0x66
	rex64
	call	*__tls_get_addr@GOTPCREL(%rip)
	imull	$100, (%rax), %ebx
	leaq	tls_ld@tlsld(%rip), %rdi
	call	*__tls_get_addr@GOTPCREL(%rip)
	addl	tls_ld@dtpoff(%rax), %ebx
	movl	%ebx, %eax
	popq	%rbx
	ret
	.size	gcc_tls_noplt, .-gcc_tls_noplt
	.globl	gcc_ie_var
	.section	.tdata,"awT",@progbits
	.align 4
	.type	gcc_ie_var, @object
	.size	gcc_ie_var, 4
gcc_ie_var:
	.long	3
	.align 4
	.type	tls_ld, @object
	.size	tls_ld, 4
tls_ld:
	.long	11
	.globl	gcc_gd
	.align 4
	.type	gcc_gd, @object
	.size	gcc_gd, 4
gcc_gd:
	.long	7
	.section	.note.GNU-stack,"",@progbits
