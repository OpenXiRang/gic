package Gic;

import Vector::*;
import ConfigReg::*;
import RegIf::*;
import GicRegs::*;

typedef struct {
  String version;
  Bool   msi;
} GicCfg;

interface GicPins#(numeric type sources);
  (* always_ready, always_enabled, prefix = "" *)
  method Action irqSrc((* port = "irq_in" *) Bit#(sources) v);
endinterface

interface GicIfc#(numeric type aw, numeric type dw, numeric type sources, numeric type cpus);
  interface RegIf#(aw, dw) regs;
  interface GicPins#(sources) pins;
  (* always_ready *) method Bit#(cpus) irq;
endinterface

module mkGic#(GicCfg cfg)(GicIfc#(aw, dw, sources, cpus))
    provisos (Mul#(TDiv#(dw, 8), 8, dw), Add#(_a, 12, aw),
              Add#(_w0, 1, dw), Add#(_w1, 8, dw), Add#(_w2, 32, dw),
              Add#(_s0, sources, 32), Add#(_c0, cpus, 8));

  GicRegsIfc#(aw, dw) r <- mkGicRegs(GicRegsCfg { msi: cfg.msi });

  Integer nSrc  = valueOf(sources);
  Integer nCpus = valueOf(cpus);

  Wire#(Bit#(sources)) srcIn <- mkDWire(0);
  Reg#(Bit#(32)) enR      <- mkConfigReg(0);
  Reg#(Bit#(32)) pendR    <- mkConfigReg(0);
  Reg#(Bit#(32)) actR     <- mkConfigReg(0);
  Reg#(Bit#(cpus)) sgiCpuR <- mkConfigReg(0);

  function Bit#(8) srcPrio(Integer i);
    if (i < 4) return r.gicd_iprio0[(i * 8 + 7) : (i * 8)];
    else if (i < 8) return r.gicd_iprio1[((i - 4) * 8 + 7) : ((i - 4) * 8)];
    else if (i < 12) return r.gicd_iprio2[((i - 8) * 8 + 7) : ((i - 8) * 8)];
    else if (i < 16) return r.gicd_iprio3[((i - 12) * 8 + 7) : ((i - 12) * 8)];
    else return 8'h10;
  endfunction

  Bit#(32) srcMask = (nSrc == 32) ? 32'hFFFF_FFFF : ((32'h1 << nSrc) - 1);
  Bit#(32) hwSrc32 = zeroExtend(srcIn) & srcMask;
  Bit#(32) effPend = (pendR | hwSrc32) & srcMask;
  Bit#(32) eligible = effPend & enR & ~actR;

  Bool gicOn = (r.gicd_ctlr[0] == 1'b1 || r.gicd_ctlr[1] == 1'b1) && (r.gicc_ctlr_en == 1'b1);
  Bool isV3 = (cfg.version == "v3");
  Bool awake = !isV3 || (r.gicr_waker_sleep == 1'b0);

  // Arbitrate lowest numeric priority value among eligible sources
  Bit#(10) bestId = 10'd1023;
  Bit#(8)  bestPrio = r.gicc_pmr_prio;
  Bool     hasBest = False;
  for (Integer i = 0; i < nSrc; i = i + 1) begin
    Bit#(8) p = srcPrio(i);
    if (gicOn && awake && eligible[i] == 1'b1 && (p < bestPrio)) begin
      bestId   = fromInteger(i);
      bestPrio = p;
      hasBest  = True;
    end
  end

  Bit#(8) runPrio = 8'hFF;
  for (Integer i = 0; i < nSrc; i = i + 1) begin
    if (actR[i] == 1'b1 && srcPrio(i) < runPrio) runPrio = srcPrio(i);
  end

  Bit#(cpus) outIrq = (hasBest) ? ((nCpus == 1) ? 1 : (sgiCpuR == 0 ? 1 : sgiCpuR)) : 0;

  (* no_implicit_conditions, fire_when_enabled *)
  rule drive_regs;
    Bit#(8) s8 = fromInteger(nSrc);
    Bit#(8) c8 = fromInteger(nCpus);
    Bit#(3) cpuF = fromInteger(nCpus - 1);
    Bit#(5) itLines = fromInteger((nSrc / 32) > 0 ? (nSrc / 32 - 1) : 0);
    r.arch_id_in(32'h0600_0051);
    r.cap_in({ 14'b0, pack(isV3), pack(cfg.msi), c8, s8 });
    r.version_in(isV3 ? 32'h0003_0000 : 32'h0002_0000);
    r.gicd_typer_in({ 24'b0, cpuF, itLines });
    r.gicd_iidr_in(32'h0200_143B);
    r.gicd_enable_in(enR);
    r.gicd_pend_in(effPend);
    r.gicd_active_in(actR);
    r.gicc_iar_in(zeroExtend(bestId));
    r.gicc_rpr_in({ 24'b0, runPrio });
    r.gicc_hppir_in(zeroExtend(bestId));
    r.gicr_sts_in(isV3 ? { 29'b0, r.gicr_waker_sleep, 2'b0 } : 0);
  endrule

  interface RegIf regs;
    method ActionValue#(RegRsp#(dw)) access(RegReq#(aw, dw) req);
      Bit#(12) a = truncate(req.addr);
      Bit#(32) nxEn   = enR;
      Bit#(32) nxPend = pendR;
      Bit#(32) nxAct  = actR;
      Bit#(cpus) nxSgi = sgiCpuR;

      if (req.write) begin
        Bit#(32) v = truncate(req.wdata);
        if (a == 12'h100) nxEn = nxEn | v;
        else if (a == 12'h180) nxEn = nxEn & ~v;
        else if (a == 12'h200) nxPend = nxPend | v;
        else if (a == 12'h280) nxPend = nxPend & ~v;
        else if (a == 12'h300) nxAct = nxAct | v;
        else if (a == 12'h380) nxAct = nxAct & ~v;
        else if (a == 12'hF00) begin
          Bit#(5) sid = zeroExtend(v[3:0]);
          nxPend = nxPend | (32'h1 << sid);
          nxSgi  = truncate(v[23:16]);
        end else if (cfg.msi && a == 12'h940) begin
          Bit#(5) mid = v[4:0];
          Bit#(32) mid32 = zeroExtend(mid);
          if (mid32 < fromInteger(nSrc)) nxPend = nxPend | (32'h1 << mid);
        end else if (a == 12'h810) begin
          Bit#(10) eid = v[9:0];
          if (eid < fromInteger(nSrc)) begin
            nxAct = nxAct & ~(32'h1 << eid[4:0]);
            nxSgi = 0;
          end
        end
      end else if (a == 12'h80C && hasBest) begin
        Bit#(5) cid = truncate(bestId);
        nxPend = nxPend & ~(32'h1 << cid);
        nxAct  = nxAct | (32'h1 << cid);
      end

      enR     <= nxEn & srcMask;
      pendR   <= nxPend & srcMask;
      actR    <= nxAct & srcMask;
      sgiCpuR <= nxSgi;
      let rsp <- r.regs.access(req);
      return rsp;
    endmethod
  endinterface
  interface GicPins pins;
    method Action irqSrc(Bit#(sources) v); srcIn <= v; endmethod
  endinterface
  method Bit#(cpus) irq = outIrq;
endmodule

endpackage
