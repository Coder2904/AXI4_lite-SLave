# AXI4-Lite Slave: generic register shim

![Verilog-2005](https://img.shields.io/badge/RTL-Verilog--2005-blue)
![Simulator](https://img.shields.io/badge/sim-Icarus%20Verilog-informational)
![Tests](https://img.shields.io/badge/tests-44%2C083%20checks%2C%200%20errors-brightgreen)
![Mutation](https://img.shields.io/badge/mutation%20testing-25%2F25%20killed-brightgreen)
![Synthesis](https://img.shields.io/badge/Yosys-no%20latches-brightgreen)

A parameterised, synthesisable **AXI4-Lite slave** with a small internal "shim" interface. Any peripheral's register logic plugs in behind the shim, and the AXI protocol code never has to change.

The slave handles the five AXI channels (AW, W, B, AR, R) with independent handshakes, all three write-arrival orderings, byte-lane writes, and `SLVERR` for out-of-range addresses. It is verified by a self-checking testbench with a protocol monitor, a scoreboard, functional coverage, a multi-configuration regression, and mutation testing.

---

## Features

- **Five independent channels**, each with its own `VALID`/`READY` handshake.
- **Write ordering handled explicitly**: address-first, data-first and simultaneous all work through two independent holding registers (`do_write = aw_got & w_got`).
- **Byte-lane writes** via `WSTRB`, passed through to the peripheral (zero strobe is legal and changes nothing).
- **OKAY / SLVERR** responses. Out-of-range accesses return `SLVERR`, read data is a deterministic `0`, and the access is never forwarded to the peripheral.
- **Response stability**: `BVALID`/`RVALID` and their payloads are registered and held until `READY`.
- **State-only READY**: no combinational `VALID`->`READY` path.
- **Read/write independent**: a read and a write can be in flight together; the write wins the shared shim address bus and a read waits at most one cycle.
- **Parameterised**: `ADDR_WIDTH`, `DATA_WIDTH`, `NUM_REGS`.
- **Plain Verilog-2005.** Yosys synthesis shows no latches, about 139 flip-flops and 295 generic cells at the defaults.

## Repository layout

```
.
├── rtl/
│   ├── axi4_lite_slave.v      # the slave (ADDR_WIDTH, DATA_WIDTH, NUM_REGS)
│   └── axi4_lite_regfile.v    # demo peripheral: slave + NUM_REGS read/write registers
├── tb/
│   └── tb_axi4_lite_slave.v   # master BFM, protocol monitor, scoreboard, coverage, T1..T11
├── scripts/
│   ├── run_all.sh             # regression: 5 configurations x several seeds
│   └── mutation_test.sh       # injects 25 deliberate bugs
├── docs/
│   └── DOCUMENTATION.md       # full design + verification documentation
├── sim/                       # logs from the last runs (build output is git-ignorable)
└── Makefile
```

## Quick start

```bash
sudo apt install iverilog gtkwave      # Ubuntu / WSL (verilator, yosys optional)

make sim        # default config (32-bit, 16 regs)  ->  "RESULT: ALL TESTS PASSED"
make regress    # 5 configurations x several seeds
make mutate     # 25 injected bugs, all must be detected
make lint       # Verilator -Wall lint (needs verilator)
make wave       # open sim/axi4_lite_slave.vcd in GTKWave
make clean
```

One-off run with another width or seed:

```bash
iverilog -g2005 -Ptb_axi4_lite_slave.DATA_WIDTH=64 -o sim/t.vvp rtl/*.v tb/tb_axi4_lite_slave.v
vvp sim/t.vvp +seed=123
```

## Interface

```verilog
axi4_lite_slave #(.ADDR_WIDTH(32), .DATA_WIDTH(32), .NUM_REGS(16)) u_slave (
    .aclk, .aresetn,
    .awaddr, .awvalid, .awready,             // write address
    .wdata, .wstrb, .wvalid, .wready,        // write data
    .bresp, .bvalid, .bready,                // write response
    .araddr, .arvalid, .arready,             // read address
    .rdata, .rresp, .rvalid, .rready,        // read data
    .addr, .wdata_internal, .wstrb_internal, .wen,   // shim: write side
    .rdata_internal, .ren                            // shim: read side
);
```

| Parameter | Default | Meaning |
|---|---|---|
| `ADDR_WIDTH` | 32 | Width of `awaddr`, `araddr`, `addr` |
| `DATA_WIDTH` | 32 | Width of `wdata` / `rdata`; multiple of 8 |
| `NUM_REGS` | 16 | Number of valid register words; valid byte addresses are `0 .. NUM_REGS*DATA_WIDTH/8 - 1` |

Shim contract in brief:

- `wen` and `ren` are one-cycle strobes and are never high together.
- They never fire for an out-of-range address.
- `rdata_internal` must be a **combinational** function of `addr` (valid in the cycle `ren` is high).
- `wstrb_internal` carries the byte-lane enables; the peripheral applies them lane by lane.

## Plugging in your own peripheral

1. Set `NUM_REGS` to the number of register words you decode.
2. Instantiate `axi4_lite_slave` and wire `addr`, `wdata_internal`, `wstrb_internal`, `wen`, `ren`, `rdata_internal` to your registers. `rtl/axi4_lite_regfile.v` is a complete worked example (about 30 lines of logic).
3. Update a register only when `wen` is high, honouring `wstrb_internal` per byte lane.
4. Drive `rdata_internal` combinationally from `addr`.

## Behaviour at a glance

| Measure | Value |
|---|---|
| Write: handshake to `wen` | 1 cycle |
| Write: handshake to `bvalid` | 2 cycles |
| Write: handshake to next AW/W accepted (BREADY high) | 3 cycles |
| Read: handshake to `ren` | 1 cycle |
| Read: handshake to `rvalid` + data | 2 cycles |
| Read: handshake to next AR accepted (RREADY high) | 3 cycles |
| Response codes | `OKAY = 2'b00`, `SLVERR = 2'b10` |
| Outstanding transactions | 1 per direction |

## Verification summary

| Item | Result |
|---|---|
| Directed + random tests | T1..T11 all pass |
| Default config (32-bit, 16 regs, seed 1) | 44,083 checks, 0 errors |
| Functional coverage | every bin hit (the run fails if any bin is empty) |
| Regression | 15 runs, 5 configurations (8/16/32/64-bit data, 1 to 16 registers): all pass |
| Mutation testing | 25 / 25 injected bugs detected |
| Static checks | Verilator `-Wall` lint clean, Yosys synthesis with no latches (139 flip-flops, 295 cells) |

Details, cycle-accurate traces from simulation and the design rationale are in [`docs/DOCUMENTATION.md`](docs/DOCUMENTATION.md).

## Limitations

- One outstanding transaction per direction.
- `rdata_internal` must be combinational (zero-wait reads).
- Only a contiguous register range `0 .. NUM_REGS-1` is known; holes inside it are the peripheral's responsibility.
- No `AWPROT`/`ARPROT`, IDs or exclusive access.
- Sub-word byte offsets alias to their word.
- Verified by simulation, lint and synthesis only; no timing closure, gate-level or formal proof.

## License

Add a `LICENSE` file of your choice and name it here.
