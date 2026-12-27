# Verification of MIST-ES against reference models

Runs the RISC-V Architectural Certification Tests on the RTL in simulation. The tests check
themselves; their expected values come from the Sail reference model. They are directed tests,
not a full verification. The comparison with Spike uses random programs. Results are in `results/`, each with the commit it belongs to.

| Path | Purpose |
|---|---|
| `tb/` | The core with a 16 MB RAM and test devices, an ELF loader and an instruction trace |
| `act/mkconfig.py` | Describes the core to the test suite: the list of its architectural choices |
| `act/run.sh` | Runs every compiled test and counts the results |
| `spike/` | Random programs on the core and on Spike, compared after every instruction |

The suite itself is not copied here. Needed: riscv-arch-test
`ff048d2af0f435591255c37d2cd07a2f4b2b7c26` with its Python packages in an active virtual
environment, the Sail RISC-V model 0.17.1, GCC 15 and Verilator. `$W` is a work directory on a
file system that can execute files, `$ACT` the riscv-arch-test checkout.

```bash
verif/tb/build.sh . $W/vt $SECURE                 # SECURE=0 or 1
python3 verif/act/mkconfig.py $ACT $W/cfg $SECURE <gcc prefix> <sail_riscv_sim>
(cd $ACT && CONFIG_FILES=$W/cfg/test_config.yaml WORKDIR=$W/actwork make)
verif/act/run.sh $W/vt/obj/vtop $W/actwork/mist-es/elfs $W/results
```

With `SECURE=1` the tests are in `$W/actwork/mist-es-secure/elfs`.

The bench advances `mtime` every second clock cycle: `Sm_Zicntr_mtime` allows 100 ticks between a write of
`mtime` and its use, and this core takes several cycles for each instruction.

Comparison with Spike (`7d673bdd2582a39e39d128167c80d0e068124f5d`, built as static libraries):

```bash
verif/spike/run.sh $SPIKE $SPIKE/build $W/spike 1000 200 10000
```

This runs both configurations with a memory that is always ready and with random wait states, and `SECURE=1` with wrong bits in the
register file. `CONF` selects single runs: `CONF=1_0_1` is `SECURE=1`, no wait states, wrong bits.
