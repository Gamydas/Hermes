----------------------------------------------------------------------------
--  % NAME        : wm8731demo.vhd %
--  % PROJECT     : Hermes%
--  % VERSION     : 1.0 %
--  % CREATED_BY  : Samy Gad %
--  % DATE_CREATED: 2026-11-24 %
--                                                                        --
--  DESCRIPTION:                                                          --
--  Demo Appliction to test the i2c master on real hardware, the WM8731
--  Audio Codec Chip
--                                                                        --
----------------------------------------------------------------------------
--  REVISION HISTORY                                                      --
--                                                                        --
--  VERSION    DATE        SIGN      CHANGE DESCRIPTION                   --
--  ------- ----------  ----------   ------------------                   --
--  1.0     2026-11-24  Gamy   Initial version.
--                                                                        --


----------------------------------------------------------------------------
-- CONFIGURATION DECLARATION.
----------------------------------------------------------------------------

----------------------------------------------------------------------------
-- LIBRARY DECLARATION.
----------------------------------------------------------------------------

LIBRARY IEEE;
USE IEEE.STD_LOGIC_1164.ALL;
USE IEEE.NUMERIC_STD.ALL;

LIBRARY SRC_LIB;
USE SRC_LIB.ALL;

----------------------------------------------------------------------------
-- ENTITY DECLARATION.
----------------------------------------------------------------------------

ENTITY wm8731demo IS
  GENERIC(
    sys_freq : INTEGER := 50_000_000);
  PORT(
    clk    : IN  STD_LOGIC;
    rst_port : IN  STD_LOGIC;
    mclk   : OUT STD_LOGIC;
    bclk   : OUT STD_LOGIC;
    LRCLK  : OUT STD_LOGIC;
    dacdat : OUT STD_LOGIC;
    adcdat : IN  STD_LOGIC;
	 scl_o: INOUT STD_LOGIC;
	 SDA_o: INOUT STD_LOGIC);
END ENTITY;

----------------------------------------------------------------------------
-- ARCHITECTURE DECLARATION.
----------------------------------------------------------------------------

ARCHITECTURE rtl OF wm8731demo IS

  --------------------------------------------------------------------------
  -- TYPES, RECORDS, INTERNAL SIGNALS, FSM, CONSTANTS DECLARATION.
  --------------------------------------------------------------------------
  TYPE byte_array IS ARRAY(NATURAL RANGE <>) OF STD_LOGIC_VECTOR(7 DOWNTO 0);


  SIGNAL busy          : STD_LOGIC;
  SIGNAL sl_nack       : STD_LOGIC;
  SIGNAL addr          : STD_LOGIC_VECTOR(6 DOWNTO 0);
  SIGNAL PnSr          : STD_LOGIC;
  SIGNAL S             : STD_LOGIC;
  SIGNAL w_amt         : STD_LOGIC_VECTOR(6 DOWNTO 0) := (OTHERS => '0');
  SIGNAL r_amt         : STD_LOGIC_VECTOR(6 DOWNTO 0) := (OTHERS => '0');
  SIGNAL data_i        : STD_LOGIC_VECTOR(7 DOWNTO 0);
  SIGNAL data_o        : STD_LOGIC_VECTOR(7 DOWNTO 0) := (OTHERS => '0');
  SIGNAL r_valid       : STD_LOGIC;
  SIGNAL data_load     : STD_LOGIC;
  SIGNAL addr_cnt_load : STD_LOGIC;
  
  

  
  CONSTANT CHIP_ADDR   : STD_LOGIC_VECTOR(6 DOWNTO 0) := "0011010";
  CONSTANT config_data : byte_array(15 DOWNTO 0)      :=
  (
    "00000001",
    "00010010", -- R9  Aktiviere Audio

    "00000000",
    "00010010", -- R9  Deaktiviere Audio

    "00000010",
    "00010000", -- R8  Normal mode, 384fs, sr=0 (mclk@18.432mhz, fs=48khz)

    "00000011",
    "00001110", -- R7  Slave, DSP Modus, 16 Bit, msb 1bclk,

    "01100111",
    "00001100", -- R6  DAC on, out on

    "00000000",
    "00001010", -- R5  DAC Mute off

    "00010000",
    "00001000", -- R4  DAC Sel

    "00000000",
    "00011110" -- R15 Reset Chip
  );
  -- pointer to a register entry, inrecemnting every time the master has loaded data
  SIGNAL config_idx : INTEGER RANGE 0 TO config_data'LENGTH := 0;

  CONSTANT SOUND_LOW  : STD_LOGIC_VECTOR(15 DOWNTO 0) := "1000000000000000"; -- -2^(15) 
  CONSTANT SOUND_HIGH : STD_LOGIC_VECTOR(15 DOWNTO 0) := "0111111111111111"; -- (2^15) - 1
  
  SIGNAL s_low: STD_LOGIC;  -- flag to signal low was last in the register
  SIGNAL s_high: STD_LOGIC; 
  SIGNAL s_reg: STD_LOGIC_VECTOR(15 DOWNTO 0);
  SIGNAL s_idx: INTEGER RANGE 0 TO s_reg'LENGTH := 0;

  CONSTANT C_SCLK_AMT: INTEGER := 48000*32/880; -- amt of bclck cycles to toggle sclk (400 hertz)
  SIGNAL s_clk_cnt: NATURAL RANGE 0 TO C_SCLK_AMT;

  CONSTANT C_T_BCLK: INTEGER := 6; -- BCLK runs at mclk/12 ~1,5MHz (or 32*fs), toggle bclk every 6 mclk cycles
  SIGNAL BCLK_cnt: NATURAL RANGE 0 to C_T_BCLK;
  SIGNAL BCLK_cycles: NATURAL RANGE 0 to 32;
  
  SIGNAL locked: STD_LOGIC;
  SIGNAL mclk_sig: STD_LOGIC;
  SIGNAL bclk_sig: STD_LOGIC;
  
  SIGNAL rst: STD_LOGIC;
  SIGNAL LRCLK_SIG: STD_LOGIC;
  --------------------------------------------------------------------------
  -- COMPONENTS DECLARATION
  --------------------------------------------------------------------------
  
  COMPONENT pllwrapper IS
	PORT
	(
		areset		: IN STD_LOGIC  := '0';
		inclk0		: IN STD_LOGIC  := '0';
		c0		: OUT STD_LOGIC ;
		locked		: OUT STD_LOGIC 
	);
  END COMPONENT;


BEGIN  -- start of architecture --


  --------------------------------------------------------------------------
  -- COMPONENTS INSTANTIATION
  --------------------------------------------------------------------------

  i2c_master_inst: ENTITY SRC_LIB.i2c_master
    GENERIC MAP (
      sys_freq => sys_freq,
      scl_freq => 200_000)
    PORT MAP(
      clk => clk,
      rst => rst,
      busy => busy,
      sl_nack => sl_nack,
      addr => addr,
      pnsr => PnSr,
      s => S,
      w_amt => w_amt,
      r_amt => r_amt,
      data_i => data_i,
      data_o => data_o,
      r_valid => r_valid,
      data_load => data_load,
      addr_cnt_load => addr_cnt_load,
      sda => sda_o,
      scl => SCL_o);
  
  pll: pllwrapper
    PORT MAP(
      areset => rst,
      inclk0 => clk, 
      c0 => mclk_sig,
      locked => locked);
		
  --------------------------------------------------------------------------
  -- I2C Master Configuration
  --------------------------------------------------------------------------
  addr <= CHIP_ADDR;
  PnSr <= '1';
  w_amt <= std_logic_vector(to_unsigned(2, w_amt'LENGTH));
  r_amt <= (OTHERS => '0');
  mclk <= mclk_sig;
  bclk <= bclk_sig;
  rst <= NOT rst_port;
  lrclk <= lrclk_sig;
  --------------------------------------------------------------------------
  -- SEQUENTIAL LOGIC
  --------------------------------------------------------------------------

  -- process pushes new data every time master has loaded a byte
  data_i <= config_data(config_idx);

  config: PROCESS(clk, rst)
  BEGIN
    IF (rst = '1') THEN
      config_idx <= 0;
      S <= '1';
    ELSIF (clk = '1' AND clk'event) THEN
      --IF (busy = '0') THEN
      --  S <= '1';
      --ELSE
      --  S <= '0';
      --END IF;

		
      IF (data_load = '1' AND config_idx < config_data'HIGH) THEN
        config_idx <= config_idx + 1;
      END IF;
      IF (config_idx = config_data'HIGH) THEN
        S <= '0';
      END IF;
    END IF;
  END PROCESS;


  bclk_proc: PROCESS(clk, rst)
  BEGIN 
    IF (rst = '1') THEN 
      BCLK_cnt <= 0;
      bclk_sig <= '0';
      bclk_cycles <= 0;
		lrclk_sig <= '0';
    ELSIF mclk_sig = '1' and mclk_sig'event THEN
      IF (locked = '1') THEN 
        -- Pulse LR high for 1 bclk period and load sound data
        IF (bclk_cycles = 0) THEN 
          lrclk_sig <= '1';
          IF (s_low = '1') THEN
            s_reg <= SOUND_LOW;
          ELSIF (s_high = '1') THEN 
            s_reg <= SOUND_HIGH;
          END IF;
        ELSE lrclk_sig <= '0';
        END IF;
        bclk_cnt <= bclk_cnt + 1;
        IF (bclk_cnt = c_t_bclk - 1) THEN 
          bclk_Sig <= NOT bclk_sig;
          IF (bclk_sig = '1') THEN -- only increment this on falling edges
            bclk_cycles <= bclk_cycles + 1;
				IF (bclk_cycles = 31) THEN 
					bclk_cycles <= 0; -- resets every full sample period
				END IF; 
          END IF;

          bclk_cnt <= 0;
        END IF;
      END IF;
    END IF;
  END PROCESS;

  dacdat <= s_reg(s_idx); --shifting out msb first 
  dacdat_proc: PROCESS (bclk_sig, rst)
  BEGIN 
    IF rst = '1' THEN 
      s_low <= '1';
      s_high <=  '0';
      s_idx <= s_reg'HIGH;
    ELSIF bclk_sig = '0' AND bclk_sig'event THEN  -- put new bit on bus after bclk rising edge 
      IF (locked = '1') THEN

        IF (s_idx = 0) THEN 
          s_idx <= s_reg'HIGH;
        ELSE s_idx <= s_idx-1;
        END IF;

        s_clk_cnt <= s_clk_cnt + 1; 
        -- Change contents of s_reg with a frequency of 400 Hz
        IF (s_clk_cnt = C_SCLK_AMT - 1 AND s_high = '1') THEN 
          s_high <= '0';
          s_low <= '1';
          s_clk_cnt <= 0;
        ELSIF (s_clk_cnt = C_SCLK_AMT - 1 AND s_low = '1') THEN 
          s_low <= '0';
          s_high <= '1';
          s_clk_cnt <= 0;
        END IF;
      END IF;
    END IF;
  END PROCESS;
	
--------------------------------------------------------------------------
-- OUTPUTS ASSIGNMENT
--------------------------------------------------------------------------


END ARCHITECTURE;
