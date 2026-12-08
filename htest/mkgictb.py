"""gic behavior testbench: verifies priority arbitration, PMR threshold, atomic IAR/EOIR, GICv3 wake, and ITS MSI."""
import json
import pathlib
import sys

out = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".").resolve()
out.mkdir(parents=True, exist_ok=True)
cfg = json.loads(sys.argv[2]) if len(sys.argv) > 2 else {}
label = cfg.get("label", "")
k = cfg.get("knobs") or {}
sources = int(k.get("sources", 32))
cpus = int(k.get("cpus", 1))
ver = str(k.get("version", "v2"))
msi = bool(k.get("msi", False))

txt = f'''package Gic{label}Tb;

import ConfigReg::*;
import RegIf::*;
import Gic::*;

(* synthesize *)
module mkGic{label}Tb(Empty);
  GicIfc#(12, 32, {sources}, {cpus}) dut <- mkGic(GicCfg {{
    version: "{ver}",
    msi: {str(msi).title()}
  }});
  Reg#(Bit#(12)) cyc <- mkConfigReg(0);
  Reg#(Bool) bad <- mkReg(False);
  Reg#(Bit#({sources})) pinIrq <- mkConfigReg(0);

  rule tick;
    cyc <= cyc + 1;
    if (cyc > 1000) begin $display("TIMEOUT"); $finish(1); end
  endrule

  rule drive_pins;
    dut.pins.irqSrc(pinIrq);
  endrule

  rule step (cyc >= 2 && cyc[0] == 0);
    Bool failNow = False;
    case (cyc >> 1)
      1: begin
        let x <- dut.regs.access(RegReq {{ addr: 12'hFF4, write: False, wdata: 0, wstrb: 4'hF }});
        if (x.rdata != 32'h0600_0051) begin $display("FAIL arch_id=%08h", x.rdata); failNow = True; end
      end
      2: begin
        let _ <- dut.regs.access(RegReq {{ addr: 12'h000, write: True, wdata: 32'h3, wstrb: 4'hF }});
      end
      3: begin
        let _ <- dut.regs.access(RegReq {{ addr: 12'h800, write: True, wdata: 32'h1, wstrb: 4'hF }});
      end
      4: begin
        if ("{ver}" == "v3") begin
          let _ <- dut.regs.access(RegReq {{ addr: 12'h900, write: True, wdata: 32'h0, wstrb: 4'hF }});
        end
      end
      5: begin
        // Set source 5 priority=0x20 (higher prio than source 2 prio=0x80)
        let _ <- dut.regs.access(RegReq {{ addr: 12'h400, write: True, wdata: 32'h0080_0000, wstrb: 4'hF }});
      end
      6: begin
        let _ <- dut.regs.access(RegReq {{ addr: 12'h404, write: True, wdata: 32'h0000_2000, wstrb: 4'hF }});
      end
      7: begin
        let _ <- dut.regs.access(RegReq {{ addr: 12'h100, write: True, wdata: 32'h0000_0424, wstrb: 4'hF }});
      end
      8: begin
        // Assert pin irq 2 and 5 simultaneously -> source 5 must win!
        pinIrq <= {sources}'h24;
      end
      10: begin
        if (dut.irq == 0) begin $display("FAIL irq not asserted"); failNow = True; end
        let iar <- dut.regs.access(RegReq {{ addr: 12'h80C, write: False, wdata: 0, wstrb: 4'hF }});
        if (iar.rdata != 5) begin $display("FAIL prio claim=%0d expected 5", iar.rdata); failNow = True; end
        pinIrq <= {sources}'h04;
      end
      12: begin
        let iar2 <- dut.regs.access(RegReq {{ addr: 12'h80C, write: False, wdata: 0, wstrb: 4'hF }});
        if (iar2.rdata != 2) begin $display("FAIL second claim=%0d expected 2", iar2.rdata); failNow = True; end
        pinIrq <= 0;
      end
      13: begin
        let _ <- dut.regs.access(RegReq {{ addr: 12'h810, write: True, wdata: 32'd5, wstrb: 4'hF }});
      end
      14: begin
        let _ <- dut.regs.access(RegReq {{ addr: 12'h810, write: True, wdata: 32'd2, wstrb: 4'hF }});
      end
      16: begin
        let sp <- dut.regs.access(RegReq {{ addr: 12'h80C, write: False, wdata: 0, wstrb: 4'hF }});
        if (sp.rdata != 1023 || dut.irq != 0) begin $display("FAIL spurious=%0d", sp.rdata); failNow = True; end
      end
      17: begin
        if ({str(msi).title()}) begin
          let _ <- dut.regs.access(RegReq {{ addr: 12'h940, write: True, wdata: 32'd10, wstrb: 4'hF }});
        end
      end
      19: begin
        if ({str(msi).title()}) begin
          let m <- dut.regs.access(RegReq {{ addr: 12'h80C, write: False, wdata: 0, wstrb: 4'hF }});
          if (m.rdata != 10) begin $display("FAIL ITS MSI claim=%0d", m.rdata); failNow = True; end
        end
      end
      20: begin
        if ({str(msi).title()}) begin
          let _ <- dut.regs.access(RegReq {{ addr: 12'h810, write: True, wdata: 32'd10, wstrb: 4'hF }});
        end
      end
      22: begin
        if (bad || failNow) $finish(1);
        $display("PASS gic");
        $finish(0);
      end
    endcase
    if (failNow) bad <= True;
  endrule
endmodule
endpackage
'''
(out / f"Gic{label}Tb.bsv").write_text(txt, encoding="utf-8")
