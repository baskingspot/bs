#include <stdint.h>
extern int16_t update(int16_t *, uint8_t, uint8_t, uint8_t, uint8_t, uint8_t, const int16_t *);
int16_t relay(int16_t *p, const int16_t *a, const int16_t *b, uint8_t c, uint8_t d, uint8_t e, const int16_t *q) {
    if (p != q || *q != -7 || a != b) return 0;
    *p += 13;
    int16_t seen = update(p, 1, 2, c, d, e, q);
    *p += 9;
    return *a == -7 ? seen : 0;
}
extern void update_scaled(uint16_t *);
void scale(uint16_t *p, uint16_t factor) { *p *= factor; }
uint16_t check_scaled(void) {
    static uint16_t x = 12;
    update_scaled(&x);
    return x;
}
