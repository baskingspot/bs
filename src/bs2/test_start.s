# Called once by the ELF entry stub, which only uses the returned AL.
# No external relocations: test_start.zig appends frames and rel32 jumps.
.text
    push %rcx                      # preserve the borrowed environment for every setup
    push %rdx
    mov $1, %ecx                   # skip argv[0] in the borrowed slice (rdi, rsi)
    sub $40, %rsp                  # aligned calls; result and request scratch
    lea .Lmetadata(%rip), %r12
    mov 4(%r12), %r13d
    add $8, %r13                   # complete metadata frame length
    lea (%r12,%r13), %r14          # jump table
.Larg:
    cmp %rsi, %rcx
    jae .Lstandalone
    mov (%rdi,%rcx,8), %r8
    inc %rcx
    lea .Llisten(%rip), %rdx
.Lcompare:
    mov (%rdx), %al
    cmp (%r8), %al
    jne .Larg
    inc %rdx
    inc %r8
    test %al, %al
    jne .Lcompare

    lea .Lgreeting(%rip), %rsi
    mov $14, %edx
    call .Lwrite
.Lcommand:
    lea 24(%rsp), %rsi
    mov $8, %edx
    call .Lread
    mov 24(%rsp), %rax
    cmp .Lexit(%rip), %rax
    je .Lreturn
    cmp .Lquery(%rip), %rax
    jne .Lrun
    mov %r12, %rsi
    mov %r13, %rdx
    call .Lwrite
    jmp .Lcommand
.Lrun:
    cmp .Lrequest(%rip), %rax
    jne .Lbad
    lea .Lresult(%rip), %rsi
    mov %rsp, %rdi
    mov $5, %ecx
    rep movsl
    lea 8(%rsp), %rsi              # read index directly into the result
    mov $4, %edx
    call .Lread
    mov 8(%rsp), %ebx
    cmp 12(%r12), %ebx
    jae .Lbad
    lea .Lstarted(%rip), %rsi
    mov $8, %edx
    call .Lwrite
    lea (%rbx,%rbx,4), %rax
    add %r14, %rax
    call .Ltest
    mov $0x3fffffff, %edi         # TestResults.Flags.log_err_count: u30 at bit 3
    cmp %rdi, %rcx
    cmova %rdi, %rcx
    mov $0x7fffffff, %edi         # leak_count: u31 at bit 33
    cmp %rdi, %rdx
    cmova %rdi, %rdx
    shl $33, %rdx
    lea (%rdx,%rcx,8), %rdx
    or %al, %dl
    mov %rdx, 12(%rsp)
    mov %rsp, %rsi
    mov $20, %edx
    call .Lwrite
    jmp .Lcommand

.Lstandalone:
    movl $1, 16(%rsp)             # bare images still report on stdout
    cmp $2, %rsi
    jne .Lbegin
    mov 8(%rdi), %r8
    lea .Lfd(%rip), %rdx
.Lprefix:
    mov (%rdx), %al
    cmp (%r8), %al
    jne .Lbegin
    inc %rdx
    inc %r8
    cmp $'=', %al
    jne .Lprefix
    xor %eax, %eax
.Ldigit:
    movzbl (%r8), %ecx
    sub $'0', %ecx
    cmp $9, %ecx
    ja .Lbad
    imul $10, %eax, %eax
    jo .Lbad
    add %ecx, %eax
    jo .Lbad
    inc %r8
    cmpb $0, (%r8)
    jne .Ldigit
    cmp $3, %eax
    jb .Lbad
    mov %eax, 16(%rsp)
    mov %eax, %edi                # don't keep the channel open across exec
    mov $72, %eax                 # fcntl(fd, F_SETFD, FD_CLOEXEC)
    mov $2, %esi
    mov $1, %edx
    syscall
    test %rax, %rax
    jne .Lbad
.Lbegin:
    xor %ebx, %ebx
    xor %r13d, %r13d              # standalone doesn't need metadata length
.Lnext:
    cmp 12(%r12), %ebx
    jae .Ldone
    mov 16(%rsp), %edi
    cmp $1, %edi
    je .Lcall
    mov %rsp, %rsi                # wait until the driver printed the test name
    mov $1, %edx
    call .Lreceive
.Lcall:
    mov %r14, %rax
    call .Ltest
    or %rcx, %rdx                 # standalone has only one status byte
    jz .Lreport
    mov $1, %al
.Lreport:
    mov %al, (%rsp)
    or %al, %r13b                 # only failure (1) sets bit zero
    mov 16(%rsp), %edi
    mov %rsp, %rsi
    mov $1, %edx
    call .Lsend
    add $5, %r14
    inc %ebx
    jmp .Lnext
.Ldone:
    mov %r13b, %al
    and $1, %al
.Lreturn:
    add $56, %rsp
    ret
.Lbad:
    mov $1, %al
    jmp .Lreturn

.Lread:
    xor %edi, %edi
.Lreceive:
    xor %r9d, %r9d
    jmp .Ltransfer
.Lwrite:
    mov $1, %edi
.Lsend:
    mov $1, %r9d
.Ltransfer:
    mov %r9d, %eax
    syscall
    cmp $-4, %rax                 # EINTR
    je .Ltransfer
    test %rax, %rax
    jle .Lio_error
    add %rax, %rsi
    sub %rax, %rdx
    jne .Ltransfer
    ret
.Lio_error:
    add $8, %rsp                  # discard transfer return address
    mov $2, %al
    jmp .Lreturn

.Lfd: .ascii "--bs2-fd="
.Llisten: .asciz "--listen=-"
# A test can mutate the entire StackTrace. Reuse _start's storage, but
# restore the header before each invocation, including repeated requests.
.Ltest:
    movq $0, (%r15)
    lea 24(%r15), %rdx
    mov %rdx, 8(%r15)
    movq $32, 16(%r15)
    push %rax                     # aligned calls; save target, then status
    mov 56(%rsp), %rdi            # envp after scratch, return address and target
    mov 64(%rsp), %rsi            # envc
    call .Lsetup
    call *(%rsp)
    mov %al, (%rsp)
    call .Lteardown
    mov %rax, %rdx
    pop %rax
    xor %ecx, %ecx
    .space 7, 0x90                # optional xchg %rcx, log_err_count(%rip)
    ret
# Last two five-byte slots become rel32 jumps for allocator users.
.Lsetup:
    ret
    .space 4
.Lteardown:
    xor %eax, %eax
    ret
    .space 2
.Lexit:
.set .Lquery, .Lexit + 8
.set .Lrequest, .Lquery + 8
.set .Lgreeting, .Lrequest + 8
.set .Lstarted, .Lgreeting + 14
.set .Lresult, .Lstarted + 8
.set .Lmetadata, .Lresult + 20
