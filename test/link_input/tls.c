__thread int tls_gd = 7;
static __thread int tls_ld = 11;
extern __thread int tls_ie_var;
__thread int tls_ie_var __attribute__((tls_model("initial-exec"))) = 3;
static __thread int tls_ie_local __attribute__((tls_model("initial-exec"))) = 4;
int c_tls(void) { tls_ld += 1; return tls_gd * 100 + tls_ld; }
int c_tls_ie(void) { tls_ie_local += 1; return tls_ie_var * 100 + tls_ie_local; }
