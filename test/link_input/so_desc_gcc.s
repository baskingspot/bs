# GCC 14.2.0's code for so_desc.c (-O1 -fPIC -mtls-dialect=gnu2), which reaches its static
# thread-local by a descriptor of its own; Clang's goes through the module's.
	.file	"so_desc.c"
	.text
	.globl	d_bump
	.type	d_bump, @function
d_bump:
	subq	$8, %rsp
	leaq	d_tls@TLSDESC(%rip), %rax
	call	*d_tls@TLSCALL(%rax)
	addq	%fs:0, %rax
	movl	%edi, %edx
	addl	(%rax), %edx
	movl	%edx, (%rax)
	leaq	d_local@TLSDESC(%rip), %rax
	call	*d_local@TLSCALL(%rax)
	addq	%fs:0, %rax
	addl	(%rax), %edi
	movl	%edi, (%rax)
	imull	$100, %edx, %eax
	addl	%edi, %eax
	addq	$8, %rsp
	ret
	.size	d_bump, .-d_bump
	.section	.tdata,"awT",@progbits
	.align 4
	.type	d_local, @object
	.size	d_local, 4
d_local:
	.long	7
	.globl	d_tls
	.align 4
	.type	d_tls, @object
	.size	d_tls, 4
d_tls:
	.long	5
	.section	.note.GNU-stack,"",@progbits
