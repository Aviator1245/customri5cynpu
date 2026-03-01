# RI5CY + NPU-16: RISC-V Edge AI Inference Accelerator

A tightly-coupled 16×16 MAC coprocessor with strided DMA, integrated with the RI5CY RISC-V core for accelerated INT8 neural network inference. Built for the **SanDisk Hackathon 2026**.

---

## Overview

General-purpose RISC-V cores execute matrix-vector multiplications sequentially, making inference latency bounded by scalar CPU throughput. This project offloads the dominant MAC kernel to a custom NPU coprocessor, reducing inference latency by **9.79×** on a 784→32→10 MNIST INT8 network with identical numerical accuracy.

| Mode | Avg Cycles | Accuracy |
|------|-----------|----------|
| CPU (baseline) | 255,747 | 8/10 |
| NPU (accelerated) | 26,102 | 8/10 |
| **Speedup** | **9.79×** | **matched** |

---

## Architecture

```
┌─────────────────────────────────────────────────────────────┐
│                        top.sv                               │
│                                                             │
│  ┌──────────┐    ┌────────────┐    ┌─────────────────────┐ │
│  │  RI5CY   │    │   Address  │    │   Triple-Port RAM   │ │
│  │  RV32IMC │───▶│  Decoder   │───▶│  Port A: Instr 128b │ │
│  │ 4-stage  │    │            │    │  Port B: CPU   32b  │ │
│  └──────────┘    └────────────┘    │  Port C: DMA   128b │ │
│                        │           └─────────────────────┘ │
│                        ▼                      ▲             │
│              ┌─────────────────────┐          │ 128-bit     │
│              │   NPU Coprocessor   │          │             │
│              │  ┌───────────────┐  │          │             │
│              │  │  Strided DMA  │──┼──────────┘             │
│              │  │  npu_dma.sv   │  │                        │
│              │  └───────┬───────┘  │                        │
│              │          │          │                        │
│              │  ┌───────▼───────┐  │                        │
│              │  │  MAC 16×16    │  │                        │
│              │  │ combinational │  │                        │
│              │  └───────────────┘  │                        │
│              └─────────────────────┘                        │
└─────────────────────────────────────────────────────────────┘
```

### Memory Map

| Address | Peripheral |
|---------|-----------|
| `0x000–0x0FF` | RAM (code + data) |
| `0x100` | UART (write-only, testbench stdout) |
| `0x200–0x25F` | NPU registers |
| `0x300` | Cycle counter (read-only) |

### NPU Register Map

| Offset | Register | Description |
|--------|----------|-------------|
| `+0x00` | W_BASE | Weight matrix base address |
| `+0x04` | W_STRIDE | Bytes per weight row (num cols) |
| `+0x08` | A_BASE | Activation vector base address |
| `+0x0C` | SIGNED_ACT | 0=UINT8, 1=INT8 activations |
| `+0x10` | TILE_RS | Row tile start index |
| `+0x14` | TILE_CS | Col tile start index |
| `+0x18` | CTRL | Write 1 to start DMA |
| `+0x1C` | STATUS | Bit[0]=busy, poll until 0 |
| `+0x20–0x5C` | NPU16_OUT[0..15] | INT32 MAC results (read-only) |

---

## Components

### `npu_coprocessor.sv`
Top-level NPU wrapper. Decodes CPU register accesses, instantiates the DMA engine and MAC array, and muxes results back to the CPU data bus.

### `npu_dma.sv`
Strided DMA engine. On CTRL=1, runs FSM: `IDLE → FETCH_A → FETCH_W → DONE`. Issues 128-bit reads to RAM Port C — one read for all 16 activations, sixteen reads for the weight tile rows using the address formula `W_BASE + (TILE_RS + row) × W_STRIDE + TILE_CS`. Writes data directly into MAC input registers with no intermediate buffer.

### `mac_array_16x16.sv`
Fully combinational 16×16 asymmetric MAC array. Computes `results[r] = Σ w[r][c] × act[c]` for all 16 rows in one clock cycle. Weights always signed INT8; activations unsigned UINT8 (layer 1) or signed INT8 (layer 2) per `signed_act`.

### `dp_ram.sv` / `ram.sv`
Custom triple-port RAM. Port A (128-bit instruction fetch), Port B (32-bit CPU data R/W), Port C (128-bit DMA read-only, dedicated — no CPU arbitration). All three ports operate independently and simultaneously.

### `top.sv`
System integration. Wires RI5CY core, NPU, RAM, UART stub, and cycle counter. Combinational address decoder routes CPU accesses to the correct peripheral.

---

## Building

### Prerequisites
- Verilator ≥ 3.905
- RISC-V GCC toolchain (`riscv32-unknown-elf-gcc`)
- GNU Make

### Build & Run

```bash
# Build firmware
cd sw
make

# Build Verilator model and run simulation
cd ../verilator-model
make clean && make
./obj_dir/Vtop
```

### Expected Output

```
=====================================================
   MNIST INT8: CPU vs NPU-16 Strided DMA on RI5CY
   Network : 784 -> 32 -> 10
   Avg CPU cyc  : 255,747
   Avg NPU cyc  :  26,102
   Avg speedup  :    9.79x
=====================================================
```

---

## Firmware (`sw/hello.c`)

The firmware runs both CPU and NPU inference on the same 10 MNIST test images and prints a cycle-accurate comparison. The NPU inference path tiles the weight matrices into 16×16 blocks and calls the hardware accelerator for each tile, accumulating partial sums in software. ReLU, INT8 quantisation, bias addition, and argmax are applied by the CPU between layers.

---

## About RI5CY

RI5CY is a 4-stage in-order RV32IMC pipeline developed as part of the [PULP Platform](http://pulp.ethz.ch/) at ETH Zürich and the University of Bologna for energy-efficient computing. It features hardware loop support, compressed instruction handling, and a 128-bit instruction fetch interface.

The original RI5CY core is licensed under the **SolderPad License v0.51**.
Verilator modeling modifications are licensed under **GNU GPL v3.0**.
NPU coprocessor and system integration code are original work developed for the SanDisk Hackathon 2026.

---

## License

| Component | License |
|-----------|---------|
| RI5CY core (`riscv_core.sv` and related) | SolderPad License v0.51 |
| Verilator model modifications | GNU GPL v3.0 |
| NPU coprocessor, DMA, MAC array, top-level | SanDisk Hackathon 2026 — All Rights Reserved |
