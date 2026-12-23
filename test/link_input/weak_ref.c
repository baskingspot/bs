/* A weak reference to a member of a2.c's archive, which does not pull it. */
extern int unused_member_fn(void) __attribute__((weak));
int c_has_member(void) { return unused_member_fn ? 1 : 0; }
