// Lint-only stand-ins for Intel primitives.
module altsyncram #(parameter address_reg_b="", parameter clock_enable_input_a="", parameter clock_enable_input_b="",
  parameter clock_enable_output_a="", parameter clock_enable_output_b="", parameter indata_reg_b="",
  parameter intended_device_family="", parameter lpm_type="", parameter numwords_a=0, parameter numwords_b=0,
  parameter operation_mode="", parameter outdata_aclr_a="", parameter outdata_aclr_b="", parameter outdata_reg_a="",
  parameter outdata_reg_b="", parameter power_up_uninitialized="", parameter read_during_write_mode_port_a="",
  parameter read_during_write_mode_port_b="", parameter widthad_a=0, parameter widthad_b=0, parameter width_a=0,
  parameter width_b=0, parameter width_byteena_a=0, parameter width_byteena_b=0, parameter wrcontrol_wraddress_reg_b="",
  parameter init_file="")
 (input [widthad_a-1:0] address_a, input [widthad_b-1:0] address_b, input clock0, input clock1,
  input [width_a-1:0] data_a, input [width_b-1:0] data_b, input wren_a, input wren_b, output [width_a-1:0] q_a,
  output [width_b-1:0] q_b, input aclr0, input aclr1, input addressstall_a, input addressstall_b,
  input byteena_a, input byteena_b, input clocken0, input clocken1, input clocken2, input clocken3,
  output eccstatus, input rden_a, input rden_b);
  assign q_a = 0; assign q_b = 0; assign eccstatus = 0;
endmodule
module altera_pll #(parameter fractional_vco_multiplier="", parameter reference_clock_frequency="", parameter operation_mode="",
  parameter number_of_clocks=1, parameter output_clock_frequency0="", parameter phase_shift0="", parameter duty_cycle0=50,
  parameter output_clock_frequency1="", parameter phase_shift1="", parameter duty_cycle1=50,
  parameter output_clock_frequency2="", parameter phase_shift2="", parameter duty_cycle2=50,
  parameter output_clock_frequency3="", parameter phase_shift3="", parameter duty_cycle3=50,
  parameter output_clock_frequency4="", parameter phase_shift4="", parameter duty_cycle4=50,
  parameter output_clock_frequency5="", parameter phase_shift5="", parameter duty_cycle5=50,
  parameter output_clock_frequency6="", parameter phase_shift6="", parameter duty_cycle6=50,
  parameter output_clock_frequency7="", parameter phase_shift7="", parameter duty_cycle7=50,
  parameter output_clock_frequency8="", parameter phase_shift8="", parameter duty_cycle8=50,
  parameter output_clock_frequency9="", parameter phase_shift9="", parameter duty_cycle9=50,
  parameter output_clock_frequency10="", parameter phase_shift10="", parameter duty_cycle10=50,
  parameter output_clock_frequency11="", parameter phase_shift11="", parameter duty_cycle11=50,
  parameter output_clock_frequency12="", parameter phase_shift12="", parameter duty_cycle12=50,
  parameter output_clock_frequency13="", parameter phase_shift13="", parameter duty_cycle13=50,
  parameter output_clock_frequency14="", parameter phase_shift14="", parameter duty_cycle14=50,
  parameter output_clock_frequency15="", parameter phase_shift15="", parameter duty_cycle15=50,
  parameter output_clock_frequency16="", parameter phase_shift16="", parameter duty_cycle16=50,
  parameter output_clock_frequency17="", parameter phase_shift17="", parameter duty_cycle17=50,
  parameter pll_type="", parameter pll_subtype="")
 (input rst, output [number_of_clocks-1:0] outclk, output locked, input fboutclk, output fbclk, input refclk);
  assign outclk = 0; assign locked = 1; assign fbclk = 0;
endmodule
