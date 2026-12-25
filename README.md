# Zynq-7020 AD9361/AD9363 SDR — 100%-From-Source Debian 13 (Trixie) + Linux 6.12

A clean, reproducible, 100%-from-source firmware, FPGA, kernel, and Debian `armhf` build for the **Zynq-7020 (`xc7z020clg400-2`) + AD9363/AD9361 2R2T SDR** board, built on top of unmodified upstream git submodules:

| Component | Upstream Submodule | Branch | Notes |
| :--- | :--- | :--- | :--- |
| **FPGA HDL** | `hdl/` (`analogdevicesinc/hdl`) | `hdl_2026_r1` | Pluto-based 2R2T LVDS, built out-of-tree in Vivado 2026.2 |
| **Bootloader (SPL + U-Boot)** | `u-boot/` (`Xilinx/u-boot-xlnx`) | `xlnx_rebase_v2026.01` | Open-source GPL SPL (`BOOT.BIN`) + single-board FIT (`u-boot.img`) |
| **Linux Kernel** | `linux/` (`cyyself/linux`) | `ADI_6.12.y` (**6.12.123**) | ADI `2026_R1` + `linux-stable` `6.12.123`, AD9361/AXI IIO, Zynq FPGA Manager, DT Overlays, ULPI USB, `systemd` |
| **Userspace** | Debian 13 (Trixie) `armhf` | `trixie` | `mmdebstrap` with `systemd`, `ssh`, `iiod`, `libiio-utils`, `python3-libiio` |

---

## Hardware Summary (Verified Against Board Schematic)

- **SoC**: Xilinx Zynq-7020 (`xc7z020clg400-2`), dual Cortex-A9 (`armhf`)
- **Memory**: 1 GB DDR3 (`2 × MT41K256M16`, 32-bit, `0x00000000`–`0x3FFFFFFF`)
- **RF Transceiver**: AD9363 (configured as `adi,ad9361` in DTS to unlock 70 MHz – 6 GHz / 56 MHz BW, full **2R2T**, LVDS interface)
- **Ethernet**: Realtek `RTL8211F-CG` Gigabit PHY on PS `GEM0` (MIO 16–27, MDIO MIO 52–53, PHY addr `0`, `rgmii-id`)
- **USB OTG**: `USB3320C` ULPI PHY on PS `USB0` (MIO 28–39, `RESETB` on MIO 46 active-low)
- **SD Card**: PS `SD0` (MIO 40–45 via `TXS02612` level shifter)
- **UART / JTAG**: `FT2232HL` on PS `UART1` (MIO 8–9, `ttyPS0`, 115200 8N1)
- **QSPI Flash**: `W25Q128` (16 MiB) on PS `QSPI` (MIO 1–6)

---

## Directory Structure

```text
.
├── hdl/                        # Submodule: analogdevicesinc/hdl (hdl_2026_r1, unmodified)
├── linux/                      # Submodule: cyyself/linux (ADI_6.12.y, 6.12.123)
├── u-boot/                     # Submodule: Xilinx/u-boot-xlnx (xlnx_rebase_v2026.01, unmodified)
├── board/
│   ├── hdl/pluto-7020/         # Out-of-tree Pluto-7020 Vivado project (system_bd.tcl, XDC, top)
│   ├── dts/zynq-7020-sdr.dts   # Linux 6.12 board Device Tree (compiled with -@ overlay symbols)
│   ├── u-boot/                 # U-Boot DTS, u-boot.its (single-board FIT), ps7_init_gpl.{c,h}
│   └── boot/                   # U-Boot boot.cmd (fail-closed) and uEnv.txt
├── build/                      # Out-of-tree build directories (linux/, u-boot/)
├── rootfs/                     # Debian 13 (Trixie) armhf rootfs staging directory
├── output/
│   ├── boot/                   # FAT32 Partition 1 files (BOOT.BIN, u-boot.img, boot.scr, uImage, devicetree.dtb, system_top.bit, system.bit.bin)
│   ├── system_top.xsa          # Vivado 2026.2 hardware handoff archive
│   └── zynq7020-sdr-debian-trixie-6.12.img   # Ready-to-flash 1 GiB SD card image
└── REVIEW_ASTRA.md             # Independent engineering review (gpt-6.3-astra)
```

---

## Flashing & First Boot

1. **Flash the SD card image** (replace `/dev/sdX` with your SD card):
   ```bash
   sudo dd if=output/zynq7020-sdr-debian-trixie-6.12.img of=/dev/sdX bs=4M status=progress conv=fsync
   ```
2. **Set the board boot switch to SD boot**, connect UART (`115200 8N1`) and Ethernet, and power on.
3. **Login & Networking**:
   - **Login**: `root` / `analog` (both serial `ttyPS0` and SSH enabled; unique SSH host keys are generated automatically on first boot via `ssh-host-keygen.service`).
   - **Ethernet**: DHCP enabled + static fallback `192.168.1.10/24`.
4. **Expand root filesystem** to fill your SD card:
   ```bash
   # Resize partition 2 with fdisk/parted, then:
   resize2fs /dev/mmcblk0p2
   ```

---

## Verification Commands (On Board)

```bash
# Kernel & IIO devices (ad9361-phy, cf-ad9361-lpc, cf-ad9361-dds-core-lpc)
uname -a
iio_info -u local:

# FPGA Manager status & runtime bitstream reload
cat /sys/class/fpga_manager/fpga0/state
# Reload /lib/firmware/system.bit.bin at runtime (when safe / drivers unbound):
# echo system.bit.bin > /sys/class/fpga_manager/fpga0/firmware

# Network & USB
ip -br addr
ethtool eth0
dmesg | grep -Ei 'ad9361|macb|ulpi|ci_hdrc|fpga'
```

---

## Rebuilding Components From Source

### 1. FPGA Bitstream (Vivado 2026.2)
```bash
export PATH="/eda/Xilinx/2026.2/Vivado/bin:$PATH"
export ADI_HDL_DIR="/mnt/data/7020-sdr-debian/hdl"
export ADI_IGNORE_VERSION_CHECK=1
make -C board/hdl/pluto-7020 -j$(nproc)
```
Convert `.bit` → `.bit.bin` for Linux FPGA Manager:
```bash
bootgen -image bit.bif -arch zynq -process_bitstream bin -w on -o dummy.bin
```

### 2. U-Boot 2026.01 SPL (`BOOT.BIN`) & Single-Board FIT (`u-boot.img`)
```bash
# Extract ps7_init_gpl.{c,h} from system_top.xsa into board/u-boot/
export ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf-
# Compile board/u-boot/zynq-7020-sdr-uboot.dts -> build/u-boot/u-boot-board.dtb
make -C u-boot O=../build/u-boot -j$(nproc) \
  EXT_DTB=/mnt/data/7020-sdr-debian/build/u-boot/u-boot-board.dtb \
  u-boot-nodtb.bin spl/boot.bin
build/u-boot/tools/mkimage -f board/u-boot/u-boot.its output/boot/u-boot.img
mkimage -A arm -T script -C none -n "Zynq7020-SDR Boot" -d board/boot/boot.cmd output/boot/boot.scr
```

### 3. ADI Linux 6.12 Kernel & Board DTB
```bash
export ARCH=arm CROSS_COMPILE=arm-linux-gnueabihf-
make -C linux O=../build/linux -j$(nproc) UIMAGE_LOADADDR=0x8000 uImage modules
cpp -nostdinc -I linux/include -I linux/arch/arm/boot/dts/xilinx -I linux/arch/arm/boot/dts \
  -undef -x assembler-with-cpp board/dts/zynq-7020-sdr.dts build/linux/zynq-7020-sdr.dts.pre
build/linux/scripts/dtc/dtc -@ -I dts -O dtb -o build/linux/devicetree.dtb build/linux/zynq-7020-sdr.dts.pre
```

---

## Hardware Notes & Known Caveats

- **Bank 34/35 `VCCO` voltage**: The vendor schematic shows Bank 34/35 powered at 1.8 V, while both vendor XDCs constrain AD9361 pins as `LVDS_25`/`LVCMOS25`. Measure `VCCO34`/`VCCO35` on your physical PCB before modifying the I/O standard (see `CRITICAL-01` in [REVIEW_ASTRA.md](file:///mnt/data/7020-sdr-debian/REVIEW_ASTRA.md)).
- **`CTRL_IN2` pin**: Updated to `R14` per schematic Page 5 (Zynq GPIO `64` = EMIO `10`).
- **2R2T FIR filters**: Inherited from Pluto Rev.C HDL, the optional 8× FIR decimator/interpolator is only on channel 0—keep it bypassed (default) for symmetric 2R2T streaming.
- **AD9363 vs AD9361**: DTS uses `compatible = "adi,ad9361"` to unlock 70 MHz – 6 GHz / 56 MHz BW on AD9363 silicon; change to `"adi,ad9363a"` if strict in-spec limits (325 MHz – 3.8 GHz, 20 MHz BW) are desired.
