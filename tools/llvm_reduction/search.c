#include <stdint.h>
#include <stdio.h>
#include <time.h>
#ifdef SSD
typedef size_t length_t;
enum { nearest = 1 };
#else
typedef uint16_t length_t;
enum { nearest = 0 };
#endif
extern uint64_t kernel(const uint8_t *, const uint8_t *, length_t);
enum { rows = 4096, dims = 256, queries = 256 };
static uint8_t catalog[rows][dims], query[queries][dims];
static uint32_t seed = 91827;
static void fill(uint8_t *p, size_t n) {
  while (n--) {
    seed = 1664525u * seed + 1013904223u;
    *p++ = seed >> 24;
  }
}
int main(void) {
  fill((void *)catalog, sizeof catalog);
  fill((void *)query, sizeof query);
  uint64_t digest = 0;
  struct timespec a, b;
  clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &a);
  for (int q = 0; q < queries; q++) {
    uint64_t best = nearest ? UINT64_MAX : 0;
    int id = 0;
    for (int i = 0; i < rows; i++) {
      uint64_t score = kernel(query[q], catalog[i], dims);
      if (nearest ? score < best : score > best) {
        best = score;
        id = i;
      }
    }
    digest = digest * 31 + best * rows + id;
  }
  clock_gettime(CLOCK_PROCESS_CPUTIME_ID, &b);
  printf("%.5f %lu\n",
         1000. * (b.tv_sec - a.tv_sec) + (b.tv_nsec - a.tv_nsec) / 1e6, digest);
}
