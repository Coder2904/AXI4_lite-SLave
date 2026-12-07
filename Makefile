#   make sim      compile + run the default configuration (32-bit, 16 regs)
#   make regress  5 configurations x several seeds
#   make mutate   inject 25 deliberate bugs, confirm the testbench catches each
#   make lint     Verilator lint of the RTL (optional, needs verilator)
#   make wave     open the VCD in GTKWave (after make sim)
#   make clean

IVERILOG ?= iverilog
VVP      ?= vvp
RTL       = rtl/axi4_lite_slave.v rtl/axi4_lite_regfile.v
TB        = tb/tb_axi4_lite_slave.v

.PHONY: sim regress mutate lint wave clean

sim: sim/tb.vvp
	$(VVP) sim/tb.vvp | tee sim/results.log

sim/tb.vvp: $(RTL) $(TB)
	@mkdir -p sim
	$(IVERILOG) -g2005 -o $@ $(RTL) $(TB)

regress:
	scripts/run_all.sh | tee sim/regression.log

mutate:
	scripts/mutation_test.sh | tee sim/mutation.log

lint:
	verilator --lint-only -Wall --top-module axi4_lite_regfile $(RTL)

wave: sim/axi4_lite_slave.vcd
	gtkwave sim/axi4_lite_slave.vcd &

sim/axi4_lite_slave.vcd: sim/tb.vvp
	$(VVP) sim/tb.vvp > /dev/null

clean:
	rm -rf sim/*.vvp sim/mutants sim/*.vcd
