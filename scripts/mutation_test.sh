#!/usr/bin/env bash
# Mutation test: inject one deliberate bug at a time into a COPY of the RTL and
# check that the testbench notices (run does not print "ALL TESTS PASSED").
# A mutant that survives would mean a hole in the testbench.
# Usage: scripts/mutation_test.sh      (from the project root)
set -u
cd "$(dirname "$0")/.."
W=sim/mutants
rm -rf "$W"; mkdir -p "$W"

SLAVE=rtl/axi4_lite_slave.v
REGF=rtl/axi4_lite_regfile.v
TB=tb/tb_axi4_lite_slave.v

killed=0; survived=0; total=0

# mutate  <id> <file> <description> <perl substitution>
mutate () {
  local id=$1 file=$2 desc=$3 expr=$4
  local d="$W/$id"; mkdir -p "$d"
  cp "$SLAVE" "$d/slave.v"; cp "$REGF" "$d/regfile.v"
  local target="$d/slave.v"; [ "$file" = regfile ] && target="$d/regfile.v"
  perl -0pi -e "$expr" "$target"
  if cmp -s "$target" "$([ "$file" = regfile ] && echo $REGF || echo $SLAVE)"; then
    printf "  %-4s NOT-APPLIED  %s\n" "$id" "$desc"; return
  fi
  total=$((total+1))
  if ! iverilog -g2005 -o "$d/sim.vvp" "$d/slave.v" "$d/regfile.v" "$TB" >"$d/compile.log" 2>&1; then
    printf "  %-4s COMPILE-ERR  %s\n" "$id" "$desc"; return
  fi
  out=$(cd "$d" && mkdir -p sim && timeout 120 vvp -n sim.vvp +seed=1 2>&1)
  if echo "$out" | grep -q "ALL TESTS PASSED"; then
    printf "  %-4s SURVIVED     %s\n" "$id" "$desc"; survived=$((survived+1))
  else
    first=$(echo "$out" | grep -m1 "FAIL" | sed 's/^\[[0-9]*\] //' | cut -c1-62)
    [ -z "$first" ] && first="(no FAIL line - timeout)"
    printf "  %-4s killed       %-46s <- %s\n" "$id" "$desc" "$first"; killed=$((killed+1))
  fi
}

echo "== mutation testing (each line = one injected bug) =="
mutate M01 slave   "write data not held until both halves arrive (AW||W fires)" 's/wire do_write = aw_got && w_got && !bvalid;/wire do_write = (aw_got || w_got) && !bvalid;/'
mutate M02 slave   "early W dropped if AW has not arrived yet"                  's/if \(w_hs\) begin/if (w_hs && aw_got) begin/'
mutate M03 slave   "early AW dropped if W has not arrived yet"                  's/if \(aw_hs\) begin/if (aw_hs && w_got) begin/'
mutate M04 slave   "BRESP always OKAY (decode error swallowed)"                 's/bresp  <= wr_addr_ok \? RESP_OKAY : RESP_SLVERR;/bresp <= RESP_OKAY;/'
mutate M05 slave   "RRESP always OKAY"                                          's/rresp  <= rd_addr_ok \? RESP_OKAY : RESP_SLVERR;/rresp <= RESP_OKAY;/'
mutate M06 slave   "bad-address read returns garbage instead of 0"              's/rdata  <= rd_addr_ok \? rdata_internal : \{DATA_WIDTH\{1.b0\}\};/rdata <= rdata_internal;/'
mutate M07 slave   "out-of-range write forwarded to the shim (wen)"             's/assign wen            = do_write && wr_addr_ok;/assign wen = do_write;/'
mutate M08 slave   "out-of-range read forwarded to the shim (ren)"              's/assign ren            = do_read  && rd_addr_ok;/assign ren = do_read;/'
mutate M09 slave   "write decode off-by-one (<= instead of <)"                  's/\(aw_addr_q\[ADDR_WIDTH-1:ADDR_LSB\] < NUM_REGS\)/(aw_addr_q[ADDR_WIDTH-1:ADDR_LSB] <= NUM_REGS)/'
mutate M10 slave   "read decode off-by-one (<= instead of <)"                   's/\(ar_addr_q\[ADDR_WIDTH-1:ADDR_LSB\] < NUM_REGS\)/(ar_addr_q[ADDR_WIDTH-1:ADDR_LSB] <= NUM_REGS)/'
mutate M11 slave   "BVALID dropped without waiting for BREADY"                  's/end else if \(bvalid && bready\) begin/end else if (bvalid) begin/'
mutate M12 slave   "RVALID dropped without waiting for RREADY"                  's/end else if \(rvalid && rready\) begin/end else if (rvalid) begin/'
mutate M13 slave   "read does not yield to a write on shared addr bus"          's/wire do_read  = ar_got && !rvalid && !do_write;/wire do_read  = ar_got \&\& !rvalid;/'
mutate M14 slave   "wstrb taken live from the bus, not the latched copy"        's/assign wstrb_internal = w_strb_q;/assign wstrb_internal = wstrb;/'
mutate M15 slave   "write address taken live from the bus, not latched"         's/assign addr           = do_write \? aw_addr_q : ar_addr_q;/assign addr = do_write ? awaddr : ar_addr_q;/'
mutate M16 slave   "read address taken live from the bus, not latched"          's/assign addr           = do_write \? aw_addr_q : ar_addr_q;/assign addr = do_write ? aw_addr_q : araddr;/'
mutate M17 slave   "AWREADY waits for AWVALID (legal AXI, breaks this design's rule)"                 's/assign awready = !aw_got && !bvalid;/assign awready = !aw_got \&\& !bvalid \&\& awvalid;/'
mutate M18 slave   "reset does not clear BVALID"                                's/bvalid    <= 1.b0;/bvalid <= bvalid;/'
mutate M19 slave   "AWREADY ignores holding reg (2nd AW overwrites a held AW)" 's/assign awready = !aw_got && !bvalid;/assign awready = !bvalid;/'
mutate M20 slave   "RDATA tracks shim live while RVALID is stalled"             's/end else if \(rvalid && rready\) begin/end else if (rvalid \&\& rready) begin rdata <= rdata; end else if (rvalid) begin rdata <= rdata_internal; end if (0) begin/'
mutate M21 slave   "BRESP flips to SLVERR after first stalled cycle"            's/end else if \(bvalid && bready\) begin/end else if (bvalid \&\& bready) begin bvalid <= 1\x27b0; end else if (bvalid) begin bresp <= RESP_SLVERR; end if (0) begin/'
mutate M22 regfile "WSTRB ignored: all byte lanes always written"               's/if \(shim_wstrb\[b\]\)/if (1\x27b1)/'
mutate M23 regfile "WSTRB lanes reversed"                                       's/if \(shim_wstrb\[b\]\)/if (shim_wstrb[STRB_W-1-b])/'
mutate M24 regfile "write lands on neighbouring register"                       's/regs\[idx\] <= merged;/regs[idx+1] <= merged;/'
mutate M25 regfile "reset does not clear registers"                             's/regs\[i\] <= \{DATA_WIDTH\{1.b0\}\};/regs[i] <= regs[i];/'

echo "----------------------------------------------------------------"
echo " mutants run: $total   killed: $killed   survived: $survived"
[ "$survived" -eq 0 ] && echo " MUTATION SCORE: 100% (every injected bug was detected)" \
                      || echo " MUTATION SCORE: $((100*killed/total))%  -> testbench has holes"
[ "$survived" -eq 0 ]
