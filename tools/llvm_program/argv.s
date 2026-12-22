.text
.globl _start
_start:
    mov (%rsp), %rdi
    lea 8(%rsp), %rsi
    call entry
    mov %rax, %rdi
    mov $60, %eax
    syscall
    ud2
.section .note.GNU-stack,"",@progbits
