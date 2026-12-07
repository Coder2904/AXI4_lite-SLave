#!/usr/bin/env bash
# Run every configuration x seed and print a one-line verdict for each.
# Usage: scripts/run_all.sh        (from the project root)
set -u
cd "$(dirname "$0")/.."
mkdir -p sim
RTL="rtl/axi4_lite_slave.v rtl/axi4_lite_regfile.v tb/tb_axi4_lite_slave.v"
T=tb_axi4_lite_slave
fail=0

run_cfg () {            # name  "iverilog -P args"  "seeds"
  local name=$1 pargs=$2 seeds=$3
  # shellcheck disable=SC2086
  iverilog -g2005 $pargs -o sim/cfg_$name.vvp $RTL 2>&1 | grep -v "sensitive to all" || true
  for s in $seeds; do
    out=$(vvp sim/cfg_$name.vvp +seed=$s 2>&1)
    n=$(echo "$out" | sed -n 's/.*checks executed : *//p')
    if echo "$out" | grep -q "ALL TESTS PASSED"; then
      printf "  PASS  %-34s seed=%-7s checks=%s\n" "$name" "$s" "$n"
    else
      printf "  FAIL  %-34s seed=%-7s\n" "$name" "$s"; fail=1
      echo "$out" | grep FAIL | head -5
    fi
  done
}

echo "== AXI4-Lite slave regression =="
run_cfg "A_32b_32addr_16regs"     ""                                                             "1 7 42 1234 99999 314159"
run_cfg "B_64b_16addr_10regs"     "-P$T.ADDR_WIDTH=16 -P$T.DATA_WIDTH=64 -P$T.NUM_REGS=10"       "1 7 42"
run_cfg "C_32b_12addr_1reg"       "-P$T.ADDR_WIDTH=12 -P$T.NUM_REGS=1"                           "1 7"
run_cfg "D_16b_8addr_5regs"       "-P$T.ADDR_WIDTH=8 -P$T.DATA_WIDTH=16 -P$T.NUM_REGS=5"         "1 7"
run_cfg "E_8b_8addr_7regs"        "-P$T.ADDR_WIDTH=8 -P$T.DATA_WIDTH=8 -P$T.NUM_REGS=7"          "1 7"
[ $fail -eq 0 ] && echo "== ALL CONFIGURATIONS PASSED ==" || echo "== FAILURES ABOVE =="
exit $fail
