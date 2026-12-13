/* ABI transport only. The Zig controller sends words and checks every result.
 * Narrow values use the low 32 bits of each little-endian x86-64 word. */
#include <stdint.h>
#include <stdio.h>
#include <string.h>

static double d(uint64_t word) { double x; memcpy(&x, &word, 8); return x; }
static float f(uint32_t word) { float x; memcpy(&x, &word, 4); return x; }
static uint64_t bits64(double x) { uint64_t word; memcpy(&word, &x, 8); return word; }
static uint32_t bits32(float x) { uint32_t word; memcpy(&word, &x, 4); return word; }

#if defined(CANCELLATION)
extern double fast_cancel64(double), fast_commute64(double), fast_sub_add64(double);
extern double fast_shared64(double, double *), strict_cancel64(double);
extern double strict_inner64(double), partial_outer64(double);
extern float fast_cancel32(float), strict_cancel32(float);
enum { IN = 2, OUT = 10 };
static void call(const uint64_t *in, uint64_t *out) {
    double x = d(in[0]), snapshot = d(UINT64_C(0x7ff8000000000000));
    float y = f(in[1]);
    out[0] = bits64(fast_cancel64(x));
    out[1] = bits64(fast_commute64(x));
    out[2] = bits64(fast_sub_add64(x));
    out[3] = bits64(fast_shared64(x, &snapshot));
    out[4] = bits64(snapshot);
    out[5] = bits64(strict_cancel64(x));
    out[6] = bits64(strict_inner64(x));
    out[7] = bits64(partial_outer64(x));
    out[8] = bits32(fast_cancel32(y));
    out[9] = bits32(strict_cancel32(y));
}
#elif defined(CONVERSIONS)
extern float narrow64(double), signed_to_float(int32_t);
extern double widen32(float);
extern int32_t float_to_signed(float);
enum { IN = 4, OUT = 4 };
static void call(const uint64_t *in, uint64_t *out) {
    out[0] = bits32(narrow64(d(in[0])));
    out[1] = bits64(widen32(f(in[1])));
    out[2] = bits32(signed_to_float((int32_t)in[2]));
    out[3] = (uint32_t)float_to_signed(f(in[3]));
}
#elif defined(FMA_INTRINSICS)
extern double fused64(double, double, double), separate64(double, double, double);
extern float fused32(float, float, float), separate32(float, float, float);
enum { IN = 6, OUT = 4 };
static void call(const uint64_t *in, uint64_t *out) {
    out[0] = bits64(fused64(d(in[0]), d(in[1]), d(in[2])));
    out[1] = bits64(separate64(d(in[0]), d(in[1]), d(in[2])));
    out[2] = bits32(fused32(f(in[3]), f(in[4]), f(in[5])));
    out[3] = bits32(separate32(f(in[3]), f(in[4]), f(in[5])));
}
#elif defined(FMA_FROZEN)
extern double frozen(double, double, double) __asm__("compiler_rt.fma.fma");
enum { IN = 3, OUT = 1 };
static void call(const uint64_t *in, uint64_t *out) {
    out[0] = bits64(frozen(d(in[0]), d(in[1]), d(in[2])));
}
#else
#error choose a floating-point fixture
#endif

int main(void) {
    uint64_t in[IN], out[OUT];
    size_t count;
    while ((count = fread(in, 1, sizeof in, stdin))) {
        if (count != sizeof in) return 2;
        call(in, out);
        if (fwrite(out, 1, sizeof out, stdout) != sizeof out) return 3;
    }
    return ferror(stdin) || fflush(stdout) ? 4 : 0;
}
