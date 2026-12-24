/* A C object's export, versioned by so_version.map's wildcard, which
 * reaches a function the script makes local through a data pointer: the
 * loader must not bind it to another module (a RELATIVE record, not a
 * symbolic one). */
int c_local_fn(void) { return 4; }
int (*const c_local_ptr)(void) = c_local_fn;
/* Two versions of one function, which .symver places, not the script. */
int c_two_old(void) { return 5; }
int c_two_new(void) { return 6; }
__asm__(".symver c_two_old, ver_two@VER_1.0\n.symver c_two_new, ver_two@@VER_1.1");
int ver_c_one(void) { return c_local_ptr() - 1; }
