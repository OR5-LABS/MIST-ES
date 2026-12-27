set_property -dict {PACKAGE_PIN E3  IOSTANDARD LVCMOS33} [get_ports CLK100]
create_clock -period 10.000 -name sys_clk [get_ports CLK100]
set_property -dict {PACKAGE_PIN C2  IOSTANDARD LVCMOS33} [get_ports ck_rst]
set_property -dict {PACKAGE_PIN H5  IOSTANDARD LVCMOS33} [get_ports {led[0]}]
set_property -dict {PACKAGE_PIN J5  IOSTANDARD LVCMOS33} [get_ports {led[1]}]
set_property -dict {PACKAGE_PIN T9  IOSTANDARD LVCMOS33} [get_ports {led[2]}]
set_property -dict {PACKAGE_PIN T10 IOSTANDARD LVCMOS33} [get_ports {led[3]}]
set_property -dict {PACKAGE_PIN D10 IOSTANDARD LVCMOS33} [get_ports uart_rxd_out]
set_false_path -from [get_ports ck_rst]
set_property CFGBVS VCCO [current_design]
set_property CONFIG_VOLTAGE 3.3 [current_design]

# Data read ports (falling edge): a load's address comes from registers written at the latest at
# the start of S_EXEC, and is used in the middle of the following cycle. See arty_soc.sv, which
# checks this in simulation. Paths from the state register keep their half cycle.
set ea_from [get_cells -hier -regexp {u_soc/u_core/(instr_reg.*|pc_reg.*|g_rf.*)} -filter {IS_SEQUENTIAL || PRIMITIVE_GROUP == DMEM || PRIMITIVE_GROUP == DISTRIBUTED_MEMORY}]
set_multicycle_path 2 -setup -from $ea_from -through [get_nets u_soc/dmem_addr[*]] -fall_to [get_clocks -of_objects [get_pins u_mmcm/CLKOUT0]]
set_multicycle_path 1 -hold  -from $ea_from -through [get_nets u_soc/dmem_addr[*]] -fall_to [get_clocks -of_objects [get_pins u_mmcm/CLKOUT0]]
