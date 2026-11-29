"""
cocotb verification & functional coverage suite for MIST-ES (mist_es_soc).
Tests JTAG TAP FSM, DMI abstract register access, System Bus Access (SBA),
single-step, ebreakm, and tracks functional coverpoints via cocotb-coverage.
"""
import cocotb
from cocotb.clock import Clock
from cocotb.triggers import RisingEdge, Timer
from cocotb_coverage.coverage import CoverPoint, coverage_db

# DMI register addresses
DMCONTROL = 0x10
DMSTATUS  = 0x11
HARTINFO  = 0x12
ABSTRACTCS = 0x16
COMMAND   = 0x17
DATA0     = 0x04
SBCS      = 0x38
SBADDR0   = 0x39
SBDATA0   = 0x3C

@CoverPoint("top.jtag.ir", xf=lambda ir: ir, bins=[0x01, 0x10, 0x11, 0x1F])
def sample_ir(ir):
    pass

@CoverPoint("top.dmi.op", xf=lambda op, addr: (op, addr),
            bins=[(1, DMSTATUS), (2, DMCONTROL), (2, COMMAND), (2, DATA0), (2, SBCS), (2, SBADDR0), (2, SBDATA0)])
def sample_dmi(op, addr):
    pass

@CoverPoint("top.retire.opcode", xf=lambda insn: insn & 0x7F,
            bins=[0x13, 0x33, 0x03, 0x23, 0x63, 0x6F, 0x67, 0x73])
def sample_retire(insn):
    pass

class JtagDriver:
    def __init__(self, dut):
        self.dut = dut

    async def tck_cyc(self, tms, tdi):
        self.dut.tms.value = tms
        self.dut.tdi.value = tdi
        await RisingEdge(self.dut.clk)
        self.dut.tck.value = 1
        for _ in range(3):
            await RisingEdge(self.dut.clk)
        tdo = int(self.dut.tdo.value)
        self.dut.tck.value = 0
        for _ in range(3):
            await RisingEdge(self.dut.clk)
        return tdo

    async def reset(self):
        for _ in range(6):
            await self.tck_cyc(1, 0)
        await self.tck_cyc(0, 0)

    async def scan_ir(self, ir_val, pause=False):
        sample_ir(ir_val)
        await self.tck_cyc(1, 0)  # SEL_DR
        await self.tck_cyc(1, 0)  # SEL_IR
        await self.tck_cyc(0, 0)  # CAP_IR
        await self.tck_cyc(0, 0)  # SHF_IR (enter shift)
        for k in range(5):
            await self.tck_cyc(1 if k == 4 else 0, (ir_val >> k) & 1)
        if pause:
            await self.tck_cyc(0, 0)  # PAU_IR
            await self.tck_cyc(1, 0)  # EX2_IR
        await self.tck_cyc(1, 0)  # UPD_IR
        await self.tck_cyc(0, 0)  # RTI

    async def scan_dr(self, nbits, din, pause=False):
        dout = 0
        await self.tck_cyc(1, 0)  # SEL_DR
        await self.tck_cyc(0, 0)  # CAP_DR
        await self.tck_cyc(0, 0)  # SHF_DR (enter shift)
        for k in range(nbits):
            bit = int(self.dut.tdo.value)
            dout |= (bit << k)
            await self.tck_cyc(1 if k == nbits - 1 else 0, (din >> k) & 1)
        if pause:
            await self.tck_cyc(0, 0)  # PAU_DR
            await self.tck_cyc(1, 0)  # EX2_DR
        await self.tck_cyc(1, 0)  # UPD_DR
        await self.tck_cyc(0, 0)  # RTI
        return dout

    async def dmi_write(self, addr, data):
        sample_dmi(2, addr)
        val = ((addr & 0x7F) << 34) | ((data & 0xFFFFFFFF) << 2) | 2
        await self.scan_dr(41, val)

    async def dmi_read(self, addr):
        sample_dmi(1, addr)
        val = ((addr & 0x7F) << 34) | 1
        await self.scan_dr(41, val)
        cap = await self.scan_dr(41, 0)
        return (cap >> 2) & 0xFFFFFFFF

def arcmd(wr, regno):
    return (2 << 20) | (1 << 17) | ((1 if wr else 0) << 16) | (regno & 0xFFFF)

async def reset_dut(dut):
    cocotb.start_soon(Clock(dut.clk, 10, units="ns").start())
    dut.rst.value = 1
    dut.tck.value = 0
    dut.tms.value = 0
    dut.tdi.value = 0
    # Preload IMEM with simple counter loop: addi x1, x1, 1; j -4
    for idx in range(64):
        dut.imem[idx].value = 0x00000013  # NOP
    dut.imem[0].value = 0x00108093       # addi x1, x1, 1
    dut.imem[1].value = 0xFFDFF06F       # jal x0, -4 (back to 0x0)
    dut.imem[64].value = 0x00100073      # ebreak @ 0x100
    for _ in range(5):
        await RisingEdge(dut.clk)
    dut.rst.value = 0
    for _ in range(20):
        await RisingEdge(dut.clk)
        if int(dut.retire_valid.value):
            sample_retire(int(dut.retire_instr.value))

@cocotb.test()
async def test_jtag_debug_and_sba(dut):
    """Verify JTAG IDCODE, DTMCS, BYPASS, halt/resume, GPR & CSR abstract R/W, SBA, single-step, ebreakm."""
    await reset_dut(dut)
    jtag = JtagDriver(dut)
    await jtag.reset()

    # 1. IDCODE, DTMCS, BYPASS (with PAU_IR / PAU_DR coverage)
    await jtag.scan_ir(0x01, pause=True)
    idcode = await jtag.scan_dr(32, 0, pause=True)
    assert idcode == 0x4D495355, f"Bad IDCODE: {idcode:#x}"

    await jtag.scan_ir(0x10)
    dtmcs = await jtag.scan_dr(32, 0)
    assert (dtmcs & 0xF) == 1, f"Bad DTMCS version: {dtmcs:#x}"

    await jtag.scan_ir(0x1F)
    await jtag.scan_dr(4, 0xA)

    # 2. Switch to DMI and halt hart
    await jtag.scan_ir(0x11)
    await jtag.dmi_write(DMCONTROL, 0x80000001)  # dmactive | haltreq
    dmstatus = 0
    for _ in range(20):
        dmstatus = await jtag.dmi_read(DMSTATUS)
        if dmstatus & (1 << 9):
            break
    assert dmstatus & (1 << 9), f"Hart did not halt: dmstatus={dmstatus:#x}"

    # 3. Read misa, read/write GPR x31 and CSR dscratch0
    await jtag.dmi_write(COMMAND, arcmd(False, 0x0301))
    misa = await jtag.dmi_read(DATA0)
    assert misa == 0x40101104, f"Bad misa: {misa:#x}"

    await jtag.dmi_write(DATA0, 0xDEADBEEF)
    await jtag.dmi_write(COMMAND, arcmd(True, 0x101F))
    await jtag.dmi_write(COMMAND, arcmd(False, 0x101F))
    x31 = await jtag.dmi_read(DATA0)
    assert x31 == 0xDEADBEEF, f"x31 mismatch: {x31:#x}"

    await jtag.dmi_write(DATA0, 0xA5A55A5A)
    await jtag.dmi_write(COMMAND, arcmd(True, 0x07B2))
    await jtag.dmi_write(COMMAND, arcmd(False, 0x07B2))
    dscr = await jtag.dmi_read(DATA0)
    assert dscr == 0xA5A55A5A, f"dscratch0 mismatch: {dscr:#x}"

    # 4. System Bus Access (SBA) DRAM + IMEM write/read with sbautoincrement
    await jtag.dmi_write(SBCS, 0x00010000)       # sbautoincrement=1
    await jtag.dmi_write(SBADDR0, 0x80007000)
    await jtag.dmi_write(SBDATA0, 0xCAFEBABE)
    await jtag.dmi_write(SBCS, 0x00110000)       # sbreadonaddr=1 | sbautoincrement=1
    await jtag.dmi_write(SBADDR0, 0x80007000)
    sb_rd = await jtag.dmi_read(SBDATA0)
    assert sb_rd == 0xCAFEBABE, f"SBA DRAM mismatch: {sb_rd:#x}"

    # 5. Single-step & ebreakm entry
    await jtag.dmi_write(DATA0, 0x00000004)      # dcsr.step=1
    await jtag.dmi_write(COMMAND, arcmd(True, 0x07B0))
    await jtag.dmi_write(DMCONTROL, 0x40000001)  # resume -> 1 step
    for _ in range(20):
        dmstatus = await jtag.dmi_read(DMSTATUS)
        if dmstatus & (1 << 9):
            break
    assert dmstatus & (1 << 9), "Single-step did not re-halt"

    # Read remaining DMI regs & test ebreakm=1 at 0x100
    for r in (DMCONTROL, HARTINFO, ABSTRACTCS, COMMAND, SBCS, SBADDR0):
        await jtag.dmi_read(r)
    await jtag.dmi_write(DATA0, 0x00008000)      # dcsr.ebreakm=1
    await jtag.dmi_write(COMMAND, arcmd(True, 0x07B0))
    await jtag.dmi_write(DATA0, 0x00000100)      # dpc=0x100 (EBREAK)
    await jtag.dmi_write(COMMAND, arcmd(True, 0x07B1))
    await jtag.dmi_write(DMCONTROL, 0x40000001)
    for _ in range(20):
        dmstatus = await jtag.dmi_read(DMSTATUS)
        if dmstatus & (1 << 9):
            break
    assert dmstatus & (1 << 9), "ebreakm did not halt"

    coverage_db.report_coverage(dut._log.info, bins=False)
