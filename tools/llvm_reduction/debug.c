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
#define ROW(k) extern uint64_t k(const uint8_t *, const uint8_t *, size_t)
ROW(ssd_zig);
ROW(ssd_checked);
ROW(ssd_unchecked);
ROW(ssd_flags);
ROW(ssd_proved);
static uint8_t a[66053], b[66053];
static void distance(const uint8_t *x, const uint8_t *y, size_t n) {
  __uint128_t sum = 0;
  for (size_t i = n; i > 0; --i) {
    unsigned l = x[i - 1], r = y[i - 1];
    unsigned diff = l < r ? r - l : l - r;
    sum += diff * diff;
  }
  assert(sum == ssd_zig(x, y, n));
  assert(sum == ssd_checked(x, y, n));
  assert(sum == ssd_unchecked(x, y, n));
  assert(sum == ssd_flags(x, y, n));
  assert(sum == ssd_proved(x, y, n));
}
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
  for (size_t i = 0; i < sizeof a; i++) {
    seed = seed * 1664525u + 1013904223u;
    a[i] = seed >> 24;
    b[i] = seed >> 9;
  }
  for (int n = 0; n <= 257; n++) {
    check(a + 1, b, n);
    distance(a + 1, b, n);
  }
  distance(a, a + 1, 66052);
  distance(b, b, 66051);
  for (unsigned l = 0; l <= 255; ++l)
    for (unsigned r = 0; r <= 255; ++r) {
      uint8_t x = l, y = r;
      distance(&x, &y, 1);
    }
  for (int i = 0; i < 128; i++)
    check(a, a + 1, (i * 7919u) & 65535);
  check(a, b, 65534);
  check(a, b, 65535);
  for (size_t i = 0; i < sizeof a; i++) {
    a[i] = 255;
    b[i] = 0;
  }
  distance(a, b, 66051);
  distance(b, a, 66052);
  check(a, a, 65535);
  assert(trapadd(b, b, 0) == 0);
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
  puts("389 dot inputs x 7 kernels, 65798 distance inputs x 5 kernels, "
       "2 overflow controls, 3 traps passed");
}
