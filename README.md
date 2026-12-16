# Tamagotchi Color for Analogue Pocket

**An unofficial Analogue Pocket port of [tamaemu](https://github.com/maragotchi/tamaemu) by maragotchi.**
Pocket port by **Gorek**.

This openFPGA core runs the colour Tamagotchi devices built around the Epson S1C33E07 microcontroller. It is a hardware translation of tamaemu: the CPU, memory map, flash, LCD controller and peripherals were rewritten in Verilog from tamaemu's C sources and verified against them, instruction by instruction and pixel by pixel. **All of the reverse-engineering work behind it is tamaemu's** and that of the people tamaemu builds on (see *Credits*). If you enjoy this core, go and star tamaemu.

This project is not affiliated with or endorsed by maragotchi. Please report problems with this core here, not to tamaemu.

> **No firmware is included.** You must dump the firmware from a device you own.

## Screenshots

<table>
  <tr>
    <td align="center"><img src="docs/screenshots/ps-room.png" width="192" alt="Tamagotchi P's"><br><sub>P's</sub></td>
    <td align="center"><img src="docs/screenshots/idl-room.png" width="192" alt="Tamagotchi iD L, room"><br><sub>iD L (EN)</sub></td>
    <td align="center"><img src="docs/screenshots/idl-night.png" width="192" alt="Tamagotchi iD L, night"><br><sub>iD L (EN)</sub></td>
    <td align="center"><img src="docs/screenshots/4uplus-clock.png" width="192" alt="Tamagotchi 4U+, clock setup"><br><sub>4U+</sub></td>
  </tr>
</table>

<sub>Frames rendered by tamaemu from the same firmware the core runs; the core matches tamaemu's output pixel for pixel.</sub>

## Supported devices

| Device | Status |
| --- | --- |
| Tamagotchi P's | Plays on hardware |
| Tamagotchi iD L (EN) | Plays on hardware |
| Tamagotchi 4U+ | Plays on hardware |
| Tamagotchi iD Melody | Boots in simulation (matches tamaemu pixel for pixel) |
| Tamagotchi iD L (JP, Princess Spacey, 15th Anniversary), iD | Detected; boot verified with tamaemu's model |
| Tamagotchi 4U | Same profile as 4U+, untested |
| Tamagotchi Plus Color / Hexagontchi | Profiles present, untested (select manually) |

The model is detected automatically from the ROM (see *Settings*).

## Installation

1. Download the latest **`Gorek.TamagotchiColor_<version>_<date>.zip`** from the [**Releases**](../../releases/latest) page (under *Assets*).
2. Unzip it and copy its `Assets`, `Cores` and `Platforms` folders to the root of the Pocket's SD card, merging them with the folders already there. On macOS, Finder replaces folders instead of merging them: copy the contents of each folder, or use an updater.
3. Put your firmware dump (`.bin`, 4 or 8 MiB) in `/Assets/tamagotchi/common/`.
4. On the Pocket: **openFPGA → Tamagotchi (Color)**, then pick the ROM.

If you used an older build from `Cores/tamaemu.TamagotchiColor/`, delete that folder. Your saves are kept: they live in `/Saves/tamagotchi/common/`.

Some dumps circulate as a ZIP renamed to `.bin` (the file starts with `PK`). Unzip it and use the ROM inside.

## Controls

| Tamagotchi | Pocket |
| --- | --- |
| A (left) | Y or D-pad left |
| B (middle) | B, X or D-pad down |
| C (right) | A or D-pad right |

## Settings

| Setting | Description |
| --- | --- |
| **Model** | *Auto* (default) or a fixed device profile. Auto picks the family from the reset vector (4 MiB parts keep it at offset 0) and the device from resource names in the ROM: `t4u_` 4U+, `idn_` P's, `id2_` iD / iD L. Applied on *Reset*. |
| **Keep Screen On** | Stops the firmware from turning the LCD off when idle (tamaemu's `stay_awake`). |
| **Clock From Pocket** | Sets the device clock from the Pocket's date and time at start-up. |
| **Game Clock Speed** | 1x / 2x / 3x / 5x. Speeds up the device clock, so the pet ages faster. |
| **Catch Up After Sleep** | Off / 10x / 30x / 60x. After waking the Pocket, fast-forward the device clock by the time it was asleep (experimental, see below). |
| **Infrared** | Enables the Pocket's IR port (experimental, see below). |
| **Clear IR Log** | Empties the IR capture log. |
| **Reset** | Restarts the device. |

## Power saving

A core cannot turn off or dim the Pocket's backlight: the openFPGA API has no command for it, and black pixels do not save power on the Pocket's LCD. So when the Tamagotchi switches its own screen off, the Pocket's screen stays lit.

Use PocketOS instead (firmware 2.6.0 or later): **Settings → PocketOS → Power Saving**.

- **Auto Dim** dims the screen after a period without button presses. A short delay roughly matches the Tamagotchi's own screen timeout.
- **Auto Off** puts the Pocket to sleep. While asleep the Tamagotchi is paused and will not beep for attention, so set it long, or off, if you want the pet to keep running.

## Saves

The `.sav` file is the full NOR flash image (4 or 8 MiB), **the same format as tamaemu's `.sav`**. Saves can be moved between tamaemu and the Pocket by copying the file to `/Saves/tamagotchi/common/` with the ROM's name. Short dumps are padded with zeros to the full flash size, as tamaemu does.

Because the whole flash is written back, quitting the core takes a few seconds.

Memories (save states) are supported.

## Experimental features

**Sleep / wake and catch-up.** The core implements the Pocket's save-state interface, which the Pocket uses for sleep and wake. On wake, the core compares the Pocket's clock with the time stored in the state and fast-forwards the device clock to make up the difference (a thin blue bar shows while it catches up). On real hardware the state is not always restored after waking yet; work in progress.

**Infrared.** On the P's, iD L, iD and iD Melody the "IR block" is the S1C33E07's serial interface Ch.1 in IrDA 1.0 mode: for device-to-device play the P's firmware selects IrDA SIR at 115200 baud (8N1, one 1.6 µs light pulse per 0 bit, no carrier). The core drives the Pocket's IR LED and decodes its receiver the same way, ignores its own echo, and tolerates slow receivers that stretch pulses up to ~10 µs. On the Plus Color and Hexagontchi the carrier pin and the receiver are passed straight through. Every receiver edge, LED edge and firmware IR register write is recorded to `/Saves/tamagotchi/common/<rom>.irlog` when you quit; `tools/irlog.py` decodes it. Connecting to an original device depends on whether the Pocket's receiver can see 1.6 µs pulses, which is still untested.

## Known limitations

- Not cycle-accurate. Timers, the RTC and `slp` wake-up run in real time from each model's crystal. The CPU is pipelined: it has its own instruction port (ROM cache and internal RAMs), issues simple instructions back to back (one per cycle), decodes the next instruction in the cycle a memory access completes and resolves delay slots without extra cycles. Like tamaemu it never runs faster than one instruction per MCLK cycle; on P's firmware it reaches that limit (18.4 MIPS). On the 30 MHz 4U it reaches about 18–19 of tamaemu's idealised 30 MIPS.
- Device-to-device connection (IR link between two emulated devices, NFC on the 4U) is not implemented. The 4U's PN512 is modelled without RF so the firmware boots.

## Building

The project is a standard openFPGA core based on Analogue's core template.

**With GitHub Actions (no local install):** the workflow in `.github/workflows/` compiles the core with Quartus Prime Lite 21.1 in Docker, runs the simulation tests and publishes the SD-card files as the `tamagotchi-pocket-SD` artifact. Synthesis and timing reports are pushed to the `reports` branch and the test log to `test-reports`. On a fork, enable Actions first (the **Actions** tab).

**Locally:** open `src/fpga/ap_core.qpf` in Quartus Prime Lite (Cyclone V support), compile, then run `tools/package.sh` to bit-reverse the bitstream and build the SD-card zip.

**Making a release:** on GitHub, open **Releases → Draft a new release**, create a tag such as `v0.5.2` and publish it. The workflow then builds the core (about 45 minutes), sets the version and date in `core.json` from the tag, and attaches `Gorek.TamagotchiColor_<version>_<date>.zip` to the release, ready to unzip onto an SD card.

**Menu artwork:** `tools/make_images.py` regenerates the platform banner and the core icon (Pocket's 16-bit monochrome `.bin` format).

## Verification

`sim/run_all.sh` (Verilator ≥ 5, Icarus Verilog, gcc, python3, git):

1. **CPU differential test.** The Verilog CPU and tamaemu's `cpu.c` run the same random code in lock-step, with interrupts injected, back-to-back issue allowed or denied at random and the instruction port missing at random (0–100%); the full architectural state is compared after every instruction.
2. **SoC versus tamaemu.** A synthetic firmware (`sim/soc/mkfw.py`, built with a small S1C33 assembler) exercises the LCD, every load width on every RAM and the ROM, timers, interrupts and flash commands, built for both memory maps and run as P's, 4U+, iD Melody and iD. The framebuffer, RAM and flash match tamaemu byte for byte in every case.
3. **Bridge and PSRAM.** ROM loading, save unloading and the save-state window, against a model of the Pocket's cellular RAM.
4. **IR.** Two IR PHYs facing each other: IrDA framing at 9600–115200 baud, 3/16-bit pulse width, echo rejection, stretched pulses, register gating and log persistence. A full SoC running firmware that programs the serial port like the P's exchanges bytes with a peer, including immediate replies.

`sim/rom/` compares the Verilog SoC with tamaemu on real firmware you supply. Boot screens of the P's, iD L, iD Melody and 4U+ match pixel for pixel.

## Project layout

```
src/fpga/core/core_top.v      APF integration: bridge, settings, video, audio, input, save states
src/fpga/core/rtl/
  s1c33_cpu.v                 S1C33 CPU (from tamaemu cpu.c)
  tama_soc.v                  memory map, NOR flash, ROM cache, LCD, timers, RTC, interrupts, CMU
  pn512_lite.v                PN512 NFC front end without RF (4U / 4U+)
  tama_mem.v, async_fifo.v    PSRAM access, ROM/save loading, save-state window
  ir_phy.v                    IR port: IrDA SIR, GPIO pass-through, capture log
  psram.sv                    cellular RAM controller by Adam Gastineau (agg23), MIT
dist/                         core and platform definition files
sim/                          tests
tools/                        packaging, menu images (make_images.py) and IR log analysis
```

## Credits

- **[tamaemu](https://github.com/maragotchi/tamaemu)** by **maragotchi**: the emulator this core is ported from. The CPU, peripheral, LCD, flash, PN512, IR and device-profile behaviour all come from it, and its `.sav` format is used unchanged. The verification suite runs tamaemu's own C code as the reference.
- **[GMMan](https://github.com/GMMan/s1c33_sleigh)**: the S1C33 SLEIGH definition tamaemu's CPU was written against.
- **[Adam Gastineau (agg23)](https://github.com/agg23)**: the PSRAM controller (`psram.sv`, MIT), and his openFPGA cores, which served as references for the save-state and data-slot handling.
- **[Analogue](https://www.analogue.co/developer)**: the openFPGA core template and APF framework files in `src/fpga/apf`.
- **[raetro](https://hub.docker.com/r/raetro/quartus)**: the Quartus Docker image used for CI builds.
- **Gorek**: the Analogue Pocket port. The menu artwork (`tools/make_images.py`) is original.

## License

GNU GPL-3.0, as a derivative of tamaemu. See `LICENSE`. `psram.sv` is MIT licensed by Adam Gastineau. The files under `src/fpga/apf` come from Analogue's core template.

In the spirit of tamaemu's license: keep derivatives open source and don't charge others for this software.

Tamagotchi is a trademark of Bandai. The firmware is not part of this project and is not covered by its license; you must supply your own dump from hardware you legally own.
