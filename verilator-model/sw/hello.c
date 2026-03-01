// =============================================================
// MNIST INT8: CPU vs NPU-16 (Strided DMA) on RI5CY
// =============================================================
#include <stdio.h>
#include <stdint.h>
#include "mnist_weights_int8.h"

// ── Strided DMA register map ──────────────────────────────────
#define NPU_BASE       0x200

#define DMA_W_BASE     (*((volatile uint32_t*)(NPU_BASE + 0x00)))
#define DMA_W_STRIDE   (*((volatile uint32_t*)(NPU_BASE + 0x04)))
#define DMA_A_BASE     (*((volatile uint32_t*)(NPU_BASE + 0x08)))
#define DMA_SIGNED_ACT (*((volatile uint32_t*)(NPU_BASE + 0x0C)))
#define DMA_TILE_RS    (*((volatile uint32_t*)(NPU_BASE + 0x10)))
#define DMA_TILE_CS    (*((volatile uint32_t*)(NPU_BASE + 0x14)))
#define DMA_CTRL       (*((volatile uint32_t*)(NPU_BASE + 0x18)))
#define DMA_STATUS     (*((volatile uint32_t*)(NPU_BASE + 0x1C)))
#define NPU16_OUT(r)   (*((volatile int32_t *)(NPU_BASE + 0x20 + (r)*4)))

#define CYCLE_CTR      (*((volatile uint32_t*)0x300))
static inline uint32_t read_cycles(void) { return CYCLE_CTR; }

// ── Scratchpad ────────────────────────────────────────────────
static int32_t hidden_acc[HIDDEN_SIZE];
static int8_t  hidden_act[HIDDEN_SIZE] __attribute__((aligned(4)));
static int32_t output_acc[OUTPUT_SIZE];

// ── Strided matrix-vector multiply via DMA ────────────────────
// W[rows x cols] in RAM, inp[cols] in RAM.
// CPU only writes 4 regs per tile (RS, CS, CTRL, then poll+read).
static void npu16_mv(const int8_t *W, const void *inp,
                     int32_t *out, int rows, int cols, int signed_act) {
    // Set layer-level registers once
    DMA_W_BASE     = (uint32_t)(uintptr_t)W;
    DMA_W_STRIDE   = (uint32_t)cols;          // bytes per row
    DMA_A_BASE     = (uint32_t)(uintptr_t)inp;
    DMA_SIGNED_ACT = (uint32_t)signed_act;

    for (int r = 0; r < rows; r++) out[r] = 0;

    // Tile loop: CPU only writes RS, CS, CTRL per tile
    for (int cs = 0; cs < cols; cs += 16) {
        DMA_TILE_CS = (uint32_t)cs;
        for (int rs = 0; rs < rows; rs += 16) {
            DMA_TILE_RS = (uint32_t)rs;
            DMA_CTRL    = 1u;               // start
            while (DMA_STATUS & 1u);        // ~139 cycles

            for (int r = 0; r < 16; r++) {
                int ri = rs + r;
                if (ri < rows) out[ri] += NPU16_OUT(r);
            }
        }
    }
}

// ── CPU reference ─────────────────────────────────────────────
static void cpu_mv_u8(const int8_t *W, const uint8_t *inp,
                      int32_t *out, int rows, int cols) {
    for (int r = 0; r < rows; r++) {
        int32_t acc = 0;
        for (int c = 0; c < cols; c++)
            acc += (int32_t)W[r*cols+c] * (int32_t)inp[c];
        out[r] = acc;
    }
}

static void cpu_mv_i8(const int8_t *W, const int8_t *inp,
                      int32_t *out, int rows, int cols) {
    for (int r = 0; r < rows; r++) {
        int32_t acc = 0;
        for (int c = 0; c < cols; c++)
            acc += (int32_t)W[r*cols+c] * (int32_t)inp[c];
        out[r] = acc;
    }
}

static int argmax(const int32_t *a, int n) {
    int best = 0;
    for (int i = 1; i < n; i++)
        if (a[i] > a[best]) best = i;
    return best;
}

static int infer_npu16(const uint8_t *img) {
    npu16_mv(w1_int8, img, hidden_acc, HIDDEN_SIZE, INPUT_SIZE, 0);
    for (int i = 0; i < HIDDEN_SIZE; i++) {
        int32_t v = hidden_acc[i] + b1_int32[i];
        if (v < 0) v = 0;
        v /= H_DIV;
        hidden_act[i] = (v > 127) ? (int8_t)127 : (int8_t)v;
    }
    npu16_mv(w2_int8, hidden_act, output_acc, OUTPUT_SIZE, HIDDEN_SIZE, 1);
    for (int i = 0; i < OUTPUT_SIZE; i++)
        output_acc[i] += b2_int32[i];
    return argmax(output_acc, OUTPUT_SIZE);
}

static int infer_cpu(const uint8_t *img) {
    cpu_mv_u8(w1_int8, img, hidden_acc, HIDDEN_SIZE, INPUT_SIZE);
    for (int i = 0; i < HIDDEN_SIZE; i++) {
        int32_t v = hidden_acc[i] + b1_int32[i];
        if (v < 0) v = 0;
        v /= H_DIV;
        hidden_act[i] = (v > 127) ? (int8_t)127 : (int8_t)v;
    }
    cpu_mv_i8(w2_int8, hidden_act, output_acc, OUTPUT_SIZE, HIDDEN_SIZE);
    for (int i = 0; i < OUTPUT_SIZE; i++)
        output_acc[i] += b2_int32[i];
    return argmax(output_acc, OUTPUT_SIZE);
}

int main(void) {
    printf("\n");
    printf("=====================================================\n");
    printf("   MNIST INT8: CPU vs NPU-16 Strided DMA on RI5CY\n");
    printf("   Network : %d -> %d -> %d\n", INPUT_SIZE, HIDDEN_SIZE, OUTPUT_SIZE);
    printf("   NPU     : 16x16 MAC + Strided DMA (no staging)\n");
    printf("   H_DIV   = %d\n", H_DIV);
    printf("=====================================================\n\n");

    uint32_t total_cpu = 0, total_npu = 0;
    int cpu_ok = 0, npu_ok = 0;

    printf("%-5s %-10s %-10s %-8s %s\n",
           "Digit","CPU_cyc","NPU_cyc","Speedup","CPU/NPU");
    printf("-----------------------------------------------------\n");

    for (int d = 0; d < NUM_TEST_IMAGES; d++) {
        int label = (int)test_labels[d];

        uint32_t t0 = read_cycles();
        int cp = infer_cpu(test_images[d]);
        uint32_t cc = read_cycles() - t0;

        t0 = read_cycles();
        int np = infer_npu16(test_images[d]);
        uint32_t nc = read_cycles() - t0;

        total_cpu += cc;
        total_npu += nc;
        if (cp == label) cpu_ok++;
        if (np == label) npu_ok++;

        uint32_t spd = (nc > 0) ? (cc * 100 / nc) : 0;
        printf("  %d    %-10u %-10u %3u.%02ux  %d/%d %s\n",
               d, cc, nc, spd/100, spd%100, cp, np,
               (cp==label && np==label) ? "OK" :
               (cp==label) ? "npu-err" : "cpu-err");
    }

    printf("-----------------------------------------------------\n\n");

    uint32_t ac = total_cpu / NUM_TEST_IMAGES;
    uint32_t an = total_npu / NUM_TEST_IMAGES;
    uint32_t as_ = (an > 0) ? (ac * 100 / an) : 0;

    printf("=====================================================\n");
    printf("  CPU accuracy : %d/%d\n", cpu_ok, NUM_TEST_IMAGES);
    printf("  NPU accuracy : %d/%d\n", npu_ok, NUM_TEST_IMAGES);
    printf("  Avg CPU cyc  : %u\n", ac);
    printf("  Avg NPU cyc  : %u\n", an);
    printf("  Avg speedup  : %u.%02ux\n", as_/100, as_%100);
    printf("=====================================================\n\n");

    while(1);
    return 0;
}
