/* Calls back into Zig, which panics, and smashes its stack. */
int c_apply(int (*f)(int), int x) {
    return f(x) + 1;
}
void c_smash(const char *s) {
    char b[8];
    for (int i = 0; s[i]; i++) ((volatile char *)b)[i] = s[i];
}
