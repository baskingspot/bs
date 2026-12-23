// Thread-locals through TLS descriptors (-mtls-dialect=gnu2): C's own, a
// static one through _TLS_MODULE_BASE_, and Zig's.
_Thread_local int desc_tls = 5;
static _Thread_local int c_local = 7;
extern _Thread_local int z_tls;
int desc_get(void) { return desc_tls * 100 + c_local; }
void desc_set(int v) { desc_tls = v; c_local = v + 1; }
int c_get_z(void) { return z_tls; }
void c_set_z(int v) { z_tls = v; }
int *c_addr(void) { return &desc_tls; }
