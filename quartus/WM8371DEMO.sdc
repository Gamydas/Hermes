create_clock -period 20 [get_ports {clk}]
derive_pll_clocks
derive_clock_uncertainty 

create_generated_clock -divide_by 12 -source [get_pins {pll_inst|altpll_component|auto_generated|pll1|clk[0]}] -name b_clk [get_registers {bclk_sig}]

set_false_path -to   [get_ports {dacdat lrclk}]
set_false_path -from [get_ports {adcdat}]

set_false_path -to   [get_ports {sda_o scl_o}]
set_false_path -from [get_ports {sda_o}]