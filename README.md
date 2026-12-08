# gic

ARM Generic Interrupt Controller (GICv2 / GICv3 / ITS MSI) IP (`RegIf` APB4 slave).

## Features

- Distributor (`GICD_CTLR`, `GICD_TYPER`, `GICD_IIDR`, `ISENABLER`/`ICENABLER`, `ISPENDR`/`ICPENDR`, `ISACTIVER`/`ICACTIVER`, `IPRIORITYR0..3`, `SGIR`).
- CPU Interface (`GICC_CTLR`, `GICC_PMR`, atomic claim `GICC_IAR` returning spurious `1023` when empty, `GICC_EOIR`, `GICC_RPR`, `GICC_HPPIR`).
- Optional GICv3 redistributor wake (`GICR_WAKER`/`GICR_STS` when `version: v3`) and MSI translater (`GITS_TRANSLATER` when `msi: true`).
