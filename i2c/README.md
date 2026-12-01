# Hermes I²C
A three layer I²C implementation using the idea of splitting the master into a bit controller, a byte controller
and a top level layer controlling the transactions as done in the [OpenCores I²C Master](https://opencores.org/projects/i2c) by Richard Herveille (source code mirror: [freecores/i2c](https://github.com/freecores/i2c)).
**The code is my own.** I've only taken inspiration from Herveille's module structure.

## Table of Contents
- [Interface Overview](#interface)
- [Architecture Decisions](#architecture)
- [Synthesis & Timing](#synthesis--timing)
- [Testbench](#testbench)
- [Limitations](#limitations)

## Interface

| Generic | Purpose | 
| --- | --- |
| sysfreq | Frequency of the connected system/master clock| 
| sclfreq | Frequency the I²C Clock (SCL) is supposed to run at. **Maximum Frequency is 1 MHz**|

| Ports | Direction | Purpose |
| --- | --- | --- |
| clk | IN | System clock port |
| rst | IN | Global async reset port |
| busy | OUT | Signals the master is currently within a transaction |
| sl_nack | OUT | Signals that the master has read a NACK on the bus. Pulses high for 1 system clock cycle |
| addr | IN | The device address of the desired slave | 
| PnSr | IN | If set to '1' triggers a stop condition after all supplied bytes were sent or an error (`NACK`) occurred, otherwise (`PnSr = '0'`) triggers a repeat start. |
| S | IN | Signals master to start transaction. Correct address and amount of bytes written/read in this transaction need to be supplied already. |
| w_amt | IN | Amount of bytes the master should send |
| r_amt | IN | Amount of bytes the master should read |
| data_i | IN | 1 Byte register from which the next write byte is loaded. Every time the `data_load` goes high a new byte can be supplied. |
| data_o | OUT | 1 Byte register containing the read byte |
| r_valid | OUT | Signals when the read data is valid by going high | 
| data_load | OUT | Signals the data on `data_i` has been loaded so new data can be put on |
| addr_cnt_load | OUT | Signals address and counters (`w_amt & r_amt`) have been loaded and can be updated |
| SDA | INOUT | I²C Bus. Open Drain, driven low or released (high impedance) |
| SCL | INOUT | I²C Clock. Open Drain, driven low or released (high impedance) |



## Architecture 

### Bit Controller
The bit controllers function will be shortly summarized. This will not be a detailed explanation on how the I²C protocol 
functions, but rather how it's implemented. For further information on its interface refer to the comments in the source code. 

The following state machine describes the core functionality of the bit controller.

```mermaid
stateDiagram-v2
    direction LR
 
    Legend : State<br>SDA, SCL, done
    class Legend legend
    classDef legend stroke-dasharray: 5 5
 
    [*] --> Idle
 
    Idle   : Idle<br>1, 1, 0
    Start1 : Start1<br>0, 1, 0
    Start2 : Start2<br>0, 0, 1
    Wait   : Wait<br>0, 0, 0
    Reap1   : Reap1<br>1, 0, 0
    Reap2   : Reap2<br>1, 1, 0
    Data1  : Data1<br>b, 0, 0
    Data2  : Data2<br>b, 1, 0
    Data3  : Data3<br>b, 1, 0
    Data4  : Data4<br>b, 0, 1
    Stop1  : Stop1<br>0, 1, 0
    Stop2  : Stop2<br>1, 1, 1
 
    Idle   --> Start1 : req=1, cmd=start
    Start1 --> Start2
    Start2 --> Wait
 
    Wait   --> Data1  : req=1, cmd=bit
    Data1  --> Data2
    Data2  --> Data3
    Data3  --> Data4
    Data4  --> Wait
 
    Wait   --> Reap1   : req=1, cmd=reap
    Reap1   --> Reap2
    Reap2   --> Start1
 
    Wait   --> Stop1  : req=1, cmd=stop
    Stop1  --> Stop2
    Stop2  --> Idle
```

The Bit controller starts in the `idle` state from which it can only be woken up with a `start` command. This initiates a 
so called `Start Condition`. After triggering this condition, it transitions to the `wait` state, which is the core of this 
FSM. From there all 3 options (`Stop`, `Repeat Start` or a Bit transfer), which all have to be fully executed, are accessible. 

Currently after every written bit the FSM goes into `wait`. This could be "optimized" by implementing a separate transition from 
`Data4` to `Data1` checking whether valid data, a request and the correct command are already present, however this has not yet
happened. 

The FSMs state transitions are connected to a `clock enable generator`, meaning the FSM does not assert a new state on every 
rising edge of the system clock, but rather 5 times the SCL frequency, as the FSM directly controls the SCL Signal. 
**Some states need to be held longer than one clock enable** in order to follow timing constraints set by the protocol.

Once the bit controller finishes an `instruction`, e.g. `Start/Stop/Repeat/Bit` it signals this by sending a **1 system clock long** 
pulse on the bit_done output. This is used to communicate with the next higher layer, the byte controller.


### Byte Controller 
The following state machine shows the core functionality of the byte controller. State transitions have abbreviated signal names
for better readability.

```mermaid
stateDiagram-v2
    direction LR

    [*] --> Idle

    Idle  --> SSR   : req ∧ cmd=SSR
    SSR   --> Idle  : done

    Idle  --> Write : req ∧ cmd=WR / load
    Write --> Write : else
    Write --> Idle  : cnt=8 ∧ done

    Idle  --> Read  : req ∧ cmd=RD
    Read  --> Read  : else
    Read  --> Idle  : cnt=8 ∧ done
```


| Abbr.| Meaning|
|-----------|------------------------------------------|
| `req`| `master_req = '1' AND done_intern = '0'` |
| `cmd`| `master_cmd`|
| `SSR`| `M_START`, `M_STOP` or `M_REAP`|
| `WR`| `M_WRITE`|
| `RD`| `M_READ`|
| `done`| `bit_done = '1'`|
| `cnt`| `bit_cnt`|
| `/ load` | `load` is asserted on this transition|

The byte controller is the second layer of the I²C Master. It gets bytes that are to be written by the top layer and master responses
to reads (`Master ACK/NACK`) and shifts them bit by bit to the bit controller. It also supplies the top layer with read bytes
and information on whether the slave ACK'd or NACK'd a write transaction.  


The byte controller decodes the top layers instruction, translates it for the bit controller and (depending if it's a read or write
instruction) shifts or reads a byte bit by bit to/from the bit controller. Every time the bit controller signals `bit_done` a new
bit is written or read, meaning bit_done's meaning depends on the instruction. It's either write done or read valid.

Unlike the bit controller, every `instruction` for this device consists of full bytes (except for `Start/Stop/Repeat`, 
these get handed through to the bit controller). Once an instruction is finished the Byte Controller signals it 
to the top layer (or for ease of use the `master`) with the `master_done` (or `ByC_done` in the top layer module) signal.

### Top layer/Master
From here on the top layer will be referred to as the master.

The following is the fsm with which the master can be controlled. The diamond node is **NOT** a state, but a simple choice
node to make the diagram more readable.

```mermaid
stateDiagram-v2
    direction LR
 
    state finish <<choice>>
 
    [*] --> Idle
 
    Idle     --> Start    : S
    Start    --> Address  : done
 
    Address  --> Write    : done ∧ ACK ∧ r=0 ∧ w>0
    Address  --> ReadNack : done ∧ ACK ∧ r=1
    Address  --> ReadAck  : done ∧ ACK ∧ r>1
    Address  --> finish   : done ∧ (NACK ∨ r=w=0)
 
    Write    --> finish   : done ∧ (NACK ∨ w=1)
 
    ReadAck  --> ReadNack : done ∧ r≤2
    ReadNack --> finish   : done
 
    finish   --> Stop     : P
    finish   --> Reap     : ¬P
 
    Reap     --> Address  : done
    Stop     --> Idle     : done
```
  
| Abbr. | Meaning|
|--------------|-------------------------------------------------|
| `done`| `ByC_done = '1'`|
| `ACK`/`NACK` | `slave_ack = ACK` / `slave_ack = NACK`|
| `r`, `w`| `r_cnt`, `w_cnt`|
| `P`| `PnSr = '1'` (stop), `¬P`: repeated start|

States are held until one of the outgoing conditions is met (self-loops omitted).
 
| State      | `cmd`     | `master_ack` | Other                       |
|------------|-----------|--------------|-----------------------------|
| `Idle`| –         | –| `busy = '0'`, `req = '0'`   |
| `Start`| `M_START` | –| `load = '1'`|
| `Address` | `M_WRITE` | –||
| `Write` | `M_WRITE` | –||
| `ReadAck` | `M_READ`  | `ACK`| `r_valid = done`|
| `ReadNack` | `M_READ`  | `NACK`| `r_valid = done`|
| `Stop`| `M_STOP`  | –||
| `Reap`| `M_REAP`  | –| `load = '1'`|
 
`req = '1'` and `busy = '1'` in every state except `Idle`

The master functions on a larger fsm that immediately shows the protocols nature and the paths a transaction can take. 
The basic functionality of I²C will not be explained here, for further information on the topic refer to the various
documentations of the specifications.


A transaction will usually look like this:

1. The user supplies the master with a slave address (`addr`), the amount of bytes that should be read or written (`r/w_amt`)
and what should happen when all bytes have been written (`PnSr`). Once the address and counter have been loaded, i.e.
the respective output signal has pulsed high, a new address and counters can be supplied for the next transaction. This 
can be useful for multi slave designs, however specifics on how what the transaction should look like can be found in
every slaves datasheet, this implementation just aims for a relatively flexible module.
2. The user pulls `S` high until the master goes `busy`
3. Once loading of data has been confirmed, the next byte can be supplied. This will be the usual loop for a write transaction.
An example of this can be found under the [WM8731demo](../demo/wm8731demo.vhd). 
4. If a NACK happens, the user gets notified by the `sl_nack` output going high for 1 cycle. This triggers the specified 
transaction end (`PnSr`). What should happen in this case depends highly on the slave and will likely be mentioned in its datasheet.
5. To end a transaction `PnSr` needs to be high on the final written/read byte. The master ack/nack does not need to be set
manually. It is derived from the amount of bytes that are read. (>1 ACK, =1 NACK).

### Requirements & Information for usage
- `PnSr` should only ever be changed right after load pulses. Every other time is undefined
behaviour as the user cannot see the internal state of the master.
- `Addr`, `r/w_amt` need to be stable until `addr_cnt_load` goes high
- `data_i` needs to be stable until the `data_load` goes high
- `data_o` should not be evaluated until `r_valid` goes high
- `S` always starts a transaction after 1 system clock cycle if the master is not busy
- while `busy='1'` all changes on `S` are ignored
- to perform a write, `r_amt` needs to be 0 and `w_amt` needs to be > 0
- to perform a read, `r_amt` needs to be > 0, `w_amt` is ignored for this
- to perform neither (e.g. for testing an ACK on an address), both counters need to be 0
- `sl_nack` is an output that goes high for 1 system clock cycle if a slave sends a NACK. As long as this signal remains low 
during a transaction all bytes have been acknowledged.
- as the bit controller runs on 5*SCL the system clock has to run on atleast at this frequency. If `sysfreq` is not divisible by 5*`sclfreq` then the resulting scl freq will not be exact due to rounding.


## Synthesis & Timing

### Hardware and Toolchain

| Component | Version |
| --- | --- |
| Board | DE2-115 (for the demo device) |
| FPGA | Cyclone IV EP4CE115F29C7 |
| Synthesis | Altera Quartus |
| Simulation | Altera Questa |
| Testframework | VUnit |

If you wish to run tests, do not do it via quartus, as the testbenches have not been included in the quartus project to avoid compatibility issues. 

The WM8731 demo has been tested and verified on the DE2-115 Development board. The system clock used was 50 MHz and the I²C Clock used was 200 kHz.
If you wish to run the demo yourself, use [this](../quartus/WM8731demo.qpf) quartus project file. 

### Resource Usage
The following table is directly taken from the Quartus Synthesis Report (missing columns can be ignored as they were 0).

![Usage_Report](../doc/i2c_resource_usage.png)

### Timing Analysis
The following tables have been taken directly from the Quartus Timing Analyzer which was run on the WM8731demo.sdc file. 

![fmax_slow](../doc/i2c_FMAX_slow85.png)
![setup_slow](../doc/i2c_setup_slow85.png)
![hold_slow](../doc/i2c_hold_slow85.png)

These tables are linked to the Slow Corner at 85°C, which represents the worst case for the timing analyzer. As can be seen,
the design has plenty of slack and could run at roughly 4* the tested system frequency of 50 MHz. 

### Protocol Timings

Minimum values measured in simulation (VUnit/Questa) across all test cases with `sysfreq` = 50 MHz, 
compared against the minimum values of the I²C specification.

**Standard-mode** (`sclfreq` = 100 kHz)

| Parameter    | Description              | Spec min | Measured min |
|--------------|--------------------------|----------|--------------|
| f_SCL        | SCL frequency (max)      | 100 kHz  | 100 kHz      |
| t_LOW        | SCL low time             | 4.7 µs   | 6 µs         |
| t_HIGH       | SCL high time            | 4.0 µs   | 4 µs         |
| t_SU;STA     | Setup time repeated START| 4.7 µs   | 8 µs         |
| t_HD;STA     | Hold time START          | 4.0 µs   | 6 µs         |
| t_SU;DAT     | Data setup time          | 250 ns   | 2000 ns      |
| t_SU;STO     | Setup time STOP          | 4.0 µs   | 6 µs         |
| t_BUF        | Bus free time STOP→START | 4.7 µs   | 6 µs         |

**NOTE:** t_HIGH is exactly on the edge of what is allowed in Standard mode. Should you experience inconsistencies or problems, first try to 
change SCL (e.g. 90 kHz).

**Fast-mode** (`sclfreq` = 400 kHz)

| Parameter    | Description              | Spec min | Measured min |
|--------------|--------------------------|----------|--------------|
| f_SCL        | SCL frequency (max)      | 400 kHz  | 400 kHz      |
| t_LOW        | SCL low time             | 1.3 µs   | 1.5 µs       |
| t_HIGH       | SCL high time            | 0.6 µs   | 1.0 µs       |
| t_SU;STA     | Setup time repeated START| 0.6 µs   | 2.0 µs       |
| t_HD;STA     | Hold time START          | 0.6 µs   | 1.5 µs       |
| t_SU;DAT     | Data setup time          | 100 ns   | 500 ns       |
| t_SU;STO     | Setup time STOP          | 0.6 µs   | 1.5 µs       |
| t_BUF        | Bus free time STOP→START | 1.3 µs   | 1.5 µs       |

**Fast-mode Plus** (`sclfreq` = 1 MHz)

| Parameter    | Description              | Spec min | Measured min |
|--------------|--------------------------|----------|--------------|
| f_SCL        | SCL frequency (max)      | 1 MHz    | 1 MHz        |
| t_LOW        | SCL low time             | 0.5 µs   | 0.6 µs       |
| t_HIGH       | SCL high time            | 0.26 µs  | 0.4 µs       |
| t_SU;STA     | Setup time repeated START| 0.26 µs  | 0.8 µs       |
| t_HD;STA     | Hold time START          | 0.26 µs  | 0.6 µs       |
| t_SU;DAT     | Data setup time          | 50 ns    | 200 ns       |
| t_SU;STO     | Setup time STOP          | 0.26 µs  | 0.6 µs       |
| t_BUF        | Bus free time STOP→START | 0.5 µs   | 0.6 µs       |


## Testbench
For testing purposes the [I²C Minion by Peter Samarin](https://github.com/oetr/FPGA-I2C-Minion) has been used. 

The following test-cases have been implemented in the I²C Masters testbench. 

| Test case                 | Transaction                                              | Verifies                                                                                   |
|---------------------------|----------------------------------------------------------|--------------------------------------------------------------------------------------------|
| `addr_no_data`            | Address only (`r_amt = w_amt = 0`), stop                 | Slave ACKs the address, no data is transferred, no NACK                                    |
| `Transmit_one_byte`       | Write 1 byte, stop                                       | Slave receives the correct byte, exactly 1 `data_load` pulse, no NACK                      |
| `Transmit_multiple_bytes` | Write 4 bytes, stop                                      | Slave receives all bytes in order, exactly 4 `data_load` pulses, no NACK                   |
| `read_one_byte`           | Read 1 byte, stop                                        | Master reads the correct byte, exactly 1 `r_valid` pulse, no NACK                          |
| `read_multiple_bytes`     | Read 4 bytes, stop                                       | Master reads all bytes in order, exactly 4 `r_valid` pulses, slave sends no more than 4 bytes, no bus activity while idle |
| `test_tbuf`               | Write 4 bytes, stop, then read 4 bytes, stop             | Back-to-back transactions; bus free time (t_BUF) between STOP and START                    |
| `test_tsu_sta`            | Write 1 byte, repeated START, write 1 byte, stop         | Repeated START works; setup time for repeated START (t_SU;STA)                             |
| `test_write_sr_read`      | Write 1 byte, repeated START, read 4 bytes, stop         | Combined write-then-read (e.g. register read): slave receives 1 byte, master reads 4 bytes |
| `WM8731_test`             | Write 16 bytes, stop                                     | Configuration sequence of the WM8731 audio codec is received completely and in order, no NACK |

Every test case runs in Standard-mode, Fast-mode and Fast-mode Plus. 
During all test cases a bus monitor checks all the timing parameters listed above against the specification.

## Limitations
- No intentions of implementing multi-master compatibility yet
- No clock stretching support as of yet
- Standard-mode t_HIGH is exactly 4 µs as required by the specs, but in real hardware this might be too tight. If you run into problems either switch to a faster mode or lower Standard-mode frequency (e.g. 90 kHz)
- Slave addresses are locked at 7 Bit
