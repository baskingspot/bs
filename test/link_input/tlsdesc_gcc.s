# GCC 14.2's code for tlsdesc.c (-O1 -fPIC -mtls-dialect=gnu2, its names
# prefixed), whose sequences differ from Clang's: the link relaxes both.
	.file	"tlsdesc.c"
	.text
	.globl	gcc_desc_get
	.type	gcc_desc_get, @function
gcc_desc_get:
	subq	$8, %rsp
	leaq	gcc_desc@TLSDESC(%rip), %rax
	call	*gcc_desc@TLSCALL(%rax)
	imull	$100, %fs:(%rax), %edx
	leaq	gcc_local@TLSDESC(%rip), %rax
	call	*gcc_local@TLSCALL(%rax)
	addl	%fs:(%rax), %edx
	movl	%edx, %eax
	addq	$8, %rsp
	ret
	.size	gcc_desc_get, .-gcc_desc_get
	.globl	gcc_desc_set
	.type	gcc_desc_set, @function
gcc_desc_set:
	subq	$8, %rsp
	leaq	gcc_desc@TLSDESC(%rip), %rax
	call	*gcc_desc@TLSCALL(%rax)
	movl	%edi, %fs:(%rax)
	leaq	gcc_local@TLSDESC(%rip), %rax
	call	*gcc_local@TLSCALL(%rax)
	addl	$1, %edi
	movl	%edi, %fs:(%rax)
	addq	$8, %rsp
	ret
	.size	gcc_desc_set, .-gcc_desc_set
	.globl	gcc_get_z
	.type	gcc_get_z, @function
gcc_get_z:
	subq	$8, %rsp
	leaq	gcc_z_tls@TLSDESC(%rip), %rax
	call	*gcc_z_tls@TLSCALL(%rax)
	movl	%fs:(%rax), %eax
	addq	$8, %rsp
	ret
	.size	gcc_get_z, .-gcc_get_z
	.globl	gcc_set_z
	.type	gcc_set_z, @function
gcc_set_z:
	subq	$8, %rsp
	leaq	gcc_z_tls@TLSDESC(%rip), %rax
	call	*gcc_z_tls@TLSCALL(%rax)
	movl	%edi, %fs:(%rax)
	addq	$8, %rsp
	ret
	.size	gcc_set_z, .-gcc_set_z
	.globl	gcc_addr
	.type	gcc_addr, @function
gcc_addr:
	subq	$8, %rsp
	leaq	gcc_desc@TLSDESC(%rip), %rax
	call	*gcc_desc@TLSCALL(%rax)
	addq	%fs:0, %rax
	addq	$8, %rsp
	ret
	.size	gcc_addr, .-gcc_addr
	.section	.tdata,"awT",@progbits
	.align 4
	.type	gcc_local, @object
	.size	gcc_local, 4
gcc_local:
	.long	7
	.globl	gcc_desc
	.align 4
	.type	gcc_desc, @object
	.size	gcc_desc, 4
gcc_desc:
	.long	5
	.section	.note.GNU-stack,"",@progbits
