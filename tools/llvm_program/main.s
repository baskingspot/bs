# Static Linux x86-64 startup for --main. Borrow argv, envp and auxv from
# the kernel stack. The generated wrapper selects the Session entry ABI.
.text
.globl _start
.type _start,@function
_start:
    xor %ebp, %ebp
    mov (%rsp), %rax
    lea 16(%rsp,%rax,8), %r12
    mov %r12, %r13
.Lenv:
    add $8, %r13
    cmpq $0, -8(%r13)
    jne .Lenv

    # Find PT_TLS from AT_PHDR and AT_PHNUM (fixed-address ELF64).
    mov %r13, %rax
    xor %ebx, %ebx
    xor %ecx, %ecx
.Laux:
    cmpq $3, (%rax)
    cmove 8(%rax), %rbx
    cmpq $5, (%rax)
    cmove 8(%rax), %rcx
    add $16, %rax
    cmpq $0, -16(%rax)
    jne .Laux
.Lphdr:
    test %rcx, %rcx
    jz .Lmain
    cmpl $7, (%rbx)
    je .Ltls
    add $56, %rbx
    dec %rcx
    jmp .Lphdr

.Ltls:
    # Variant II: align the image size up to p_align. The self pointer
    # follows the image; anonymous pages supply the zero-filled tail.
    mov 48(%rbx), %r14
    mov 40(%rbx), %r15
    lea -1(%r15,%r14), %r15
    mov %r14, %rax
    neg %rax
    and %rax, %r15
    mov __bs_tls_desc(%rip), %rdi
    test %rdi, %rdi
    jz .Lmap
    # std.os.linux.tls.area_desc for threads created by std.Thread.
    lea 32(%r15), %rax
    mov %rax, (%rdi)
    mov %r14, 8(%rdi)
    lea 16(%r15), %rax
    mov %rax, 16(%rdi)
    mov %r15, 24(%rdi)
    mov 16(%rbx), %rax
    mov %rax, 32(%rdi)
    mov 32(%rbx), %rax
    mov %rax, 40(%rdi)
    movq $0, 48(%rdi)
    mov 40(%rbx), %rax
    mov %rax, 56(%rdi)
    movq $0, 64(%rdi)
.Lmap:
    mov $9, %eax
    xor %edi, %edi
    lea 32(%r15,%r14), %rsi
    mov $3, %edx
    mov $0x22, %r10d
    mov $-1, %r8
    xor %r9d, %r9d
    syscall
    test %rax, %rax
    js .Lfail
    lea -1(%rax,%r14), %rdi
    neg %r14
    and %r14, %rdi
    add %rdi, %r15
    mov 16(%rbx), %rsi
    mov 32(%rbx), %rcx
    rep movsb
    mov %r15, (%r15)
    mov %r15, %rsi
    mov $0x1002, %edi
    mov $158, %eax
    syscall
    test %rax, %rax
    jne .Lfail
.Lmain:
    lea 8(%rsp), %rdi
    mov (%rsp), %rsi
    mov %r12, %rdx
    lea -8(%r13), %rcx
    sub %r12, %rcx
    shr $3, %rcx
    mov %r13, %r8
    call __bs_main
    movzbl %al, %edi
    jmp .Lexit
.Lfail:
    mov $127, %edi
.Lexit:
    mov $231, %eax
    syscall
    ud2
.size _start, .-_start
.section .note.GNU-stack,"",@progbits
