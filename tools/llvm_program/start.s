.text
.globl _start
_start:
    call entry
    mov %rax, %rdi
    mov $60, %eax
    syscall
    ud2
.section .note.GNU-stack,"",@progbits
