#!/usr/bin/env python3
"""mkconfig.py <riscv-arch-test checkout> <out dir> <0|1 SECURE> <gcc prefix> <sail_riscv_sim>

Describes MIST-ES to the RISC-V Architectural Certification Tests. It starts from the
checkout's own Hazard3 description (same memory map and test devices as verif/tb/vtop.cpp)
and changes what differs, so this file is the list of our architectural choices.
"""
import json, os, re, sys, yaml
act, out, secure, gcc, sail = sys.argv[1], sys.argv[2], sys.argv[3] == "1", sys.argv[4], sys.argv[5]
src = f"{act}/config/cores/hazard3/hazard3-rv32imacb-u-pmp"
name = "mist-es" + ("-secure" if secure else "")
os.makedirs(out, exist_ok=True)

# ---- UDB description ---------------------------------------------------------------
d = yaml.safe_load(open(f"{src}/hazard3-rv32imacb-u-pmp.yaml"))
d["name"] = name
d["description"] = "MIST-ES " + ("SECURE=1 (M+U, 8 PMP regions, Smepmp)" if secure else "SECURE=0 (M only)")
keep = {"I", "M", "Zmmul", "C", "Zca", "Zicsr", "Zifencei", "Zicntr", "Sm"} | ({"U"} if secure else set())
ext = [e for e in d["implemented_extensions"] if e["name"] in keep]
d["implemented_extensions"] = ext
p = d["params"]
for k in ("NON_STANDARD_EXTENSION_IMPLEMENTED",): p[k] = False
for k in p:
    if k.startswith("REPORT_"): p[k] = True          # mtval is written for these traps
hpm = [False] * 32                                   # mhpmcounter3..31 read as zero
p.update({
    "MTVAL_WIDTH": 32,
    "REPORT_VA_IN_MTVAL_ON_BREAKPOINT": True,
    "TRAP_ON_UNIMPLEMENTED_CSR": True,
    "MISALIGNED_LDST": True, "MISALIGNED_LDST_EXCEPTION_PRIORITY": "low",
    "MISALIGNED_MAX_ATOMICITY_GRANULE_SIZE": 0, "MISALIGNED_SPLIT_STRATEGY": "custom",
    "MARCHID_IMPLEMENTED": True, "ARCH_ID_VALUE": 0x41535452,
    "MIMPID_IMPLEMENTED": False, "WFI_FINITE": True,
    "HPM_COUNTER_EN": hpm,
    "MCOUNTINHIBIT_IMPLEMENTED": True, "COUNTINHIBIT_EN": [False] * 32,   # reads as zero
    "NUM_PMP_ENTRIES": 16 if secure else 0, "NUM_USABLE_PMP_ENTRIES": 8 if secure else 0,
})
for k in ("IMP_ID_VALUE", "HPM_EVENTS", "LRSC_FAIL_ON_NON_EXACT_LRSC", "LRSC_FAIL_ON_VA_SYNONYM", "LRSC_MISALIGNED_BEHAVIOR",
          "LRSC_RESERVATION_STRATEGY", "MISALIGNED_AMO", "MUTABLE_MISA_A", "MUTABLE_MISA_B"): p.pop(k, None)
p["MCOUNTENABLE_EN"] = [False] * 32                  # mcounteren reads as zero
if not secure:
    for k in ("MUTABLE_MISA_U", "U_MODE_ENDIANNESS", "UXLEN", "TRAP_ON_ECALL_FROM_U",
              "NUM_USABLE_PMP_ENTRIES", "PMP_GRANULARITY", "PMP_NA4_SUPPORTED", "PMP_NAPOT_SUPPORTED", "PMP_TOR_SUPPORTED"):
        p.pop(k, None)
p["MTVEC_MODES"] = [0]; p.pop("MTVEC_BASE_ALIGNMENT_VECTORED", None)   # direct trap vectors only
with open(f"{out}/{name}.yaml", "w") as f: yaml.safe_dump(d, f, sort_keys=False)

# ---- Sail reference model ----------------------------------------------------------
j = json.loads(re.sub(r"^\s*//.*$", "", open(f"{src}/sail.json").read(), flags=re.M))
b = j["base"]
b["misa"]["has_non_standard_extensions"] = False
b["mcountinhibit"]["writable_bits"]["value"] = "0x0000_0000"
b["writable_hpm_counters"]["value"] = "0x0000_0000"
b["mcounteren_writable_bits"]["value"] = "0x0"
for k in ("illegal_instruction", "software_breakpoint", "load_access_fault", "samo_access_fault", "fetch_access_fault",
          "load_address_misaligned", "samo_address_misaligned", "fetch_address_misaligned"):
    b["xtval_nonzero"][k] = True
b["mtvec"]["vectored"]["supported"] = False
m = j["memory"]
m["pmp"].update({"count": 16 if secure else 0, "usable_count": 8 if secure else 0})
m["misaligned"]["exceptions"]["load_store"] = {"None": None}
m["regions"][1]["attributes"]["misaligned_exceptions"]["load_store"] = {"None": None}
# WFI completes at once when legal. With mstatus.TW=1 it traps in U-mode at once: a zero time
# limit, which the privileged spec allows. "wfi_is_nop" would model a core that never times out.
j["platform"].update({"archid": 0x41535452, "impid": 0, "wfi_is_nop": not secure})
j["platform"]["reservation"].update({"reservation_set_size_exp": 2, "require_exact_reservation_addr": True,
                                     "invalidate_on_same_hart_store": True, "invalidate_on_xret": False})
e = j["extensions"]
for k in ("A", "B", "Zcb", "Zba", "Zbb", "Zbs", "Zbc", "Zbkb", "Zbkc", "Zbkx", "Zicond", "Zihintntl", "Zihintpause"):
    if k in e: e[k]["supported"] = False
e["U"]["supported"] = secure
json.dump(j, open(f"{out}/sail.json", "w"), indent=1)

# ---- macros, linker script, framework file ---------------------------------------
s = open(f"{src}/rvmodel_macros.h").read()
s = re.sub(r"#define RVMODEL_BOOT .*?\n\n", "", s, flags=re.S)                     # nothing to boot
s = re.sub(r"#define RVMODEL_ACCESS_FAULT_ADDRESS_\w+ .*\n", "", s)                 # no bus errors
open(f"{out}/rvmodel_macros.h", "w").write(s)
open(f"{out}/link.ld", "w").write(open(f"{src}/link.ld").read())
open(f"{out}/test_config.yaml", "w").write(f"""name: {name}
compiler_exe: {gcc}gcc
objdump_exe: {gcc}objdump
ref_model_exe: {sail}
udb_config: {name}.yaml
linker_script: link.ld
dut_include_dir: .
""")
print(out, name)
