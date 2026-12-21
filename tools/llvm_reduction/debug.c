#include <assert.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <sys/wait.h>
#include <unistd.h>
#define FN(k) extern uint64_t k(const uint8_t *, const uint8_t *, uint16_t)
FN(kernel);
FN(checked);
FN(unchecked);
FN(flags);
FN(proved);
FN(exact);
FN(over);
FN(trapmul);
FN(trapadd);
static uint8_t a[65537], b[65537];
static void check(const uint8_t *x, const uint8_t *y, uint16_t n) {
  __uint128_t dot = 0;
  for (int j = n; j > 0; j--)
    dot += x[j - 1] * y[j - 1];
  assert(dot == kernel(x, y, n));
  assert(dot == checked(x, y, n));
  assert(dot == unchecked(x, y, n));
  assert(dot == flags(x, y, n));
  assert(dot == proved(x, y, n));
  assert(dot + 512u * n == exact(x, y, n));
  assert(dot + 513u * n == over(x, y, n));
}
int main(void) {
  unsigned seed = 713;
  for (int i = 0; i < 65537; i++) {
    seed = seed * 1664525u + 1013904223u;
    a[i] = seed >> 24;
    b[i] = seed >> 9;
  }
  for (int n = 0; n <= 257; n++)
    check(a + 1, b, n);
  for (int i = 0; i < 128; i++)
    check(a, a + 1, (i * 7919u) & 65535);
  check(a, b, 65534);
  check(a, b, 65535);
  for (int i = 0; i < 65535; i++)
    a[i] = 255;
  check(a, a, 65535);
  assert(trapadd(b, b, 0) == 0);
  b[0] = b[1] = 0;
  assert(trapadd(b, b, 1) == UINT64_MAX);
  for (int i = 0; i < 3; i++) {
    pid_t pid = fork();
    assert(pid >= 0);
    if (!pid) {
      if (i == 0)
        trapmul(a, a, 1);
      if (i == 1)
        trapadd(a, a, 1);
      if (i == 2)
        trapadd(b, b, 2);
      _exit(1);
    }
    int status;
    assert(waitpid(pid, &status, 0) == pid);
    assert(WIFSIGNALED(status) && WTERMSIG(status) == SIGILL);
  }
  puts("389 inputs x 7 kernels, 2 overflow controls, 3 traps "
       "passed");
}
