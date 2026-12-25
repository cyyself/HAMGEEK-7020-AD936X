# Top-level Makefile for Zynq-7020 AD9361/AD9363 SDR (Debian 13 + Linux 6.12.y)

VIVADO_BIN    ?= /eda/Xilinx/2026.2/Vivado/bin
BOOTGEN       ?= /eda/Xilinx/2025.2/Vivado/bin/bootgen
CROSS_COMPILE ?= arm-linux-gnueabihf-
DEBIAN_SUITE  ?= trixie
DEBIAN_MIRROR ?= https://deb.debian.org/debian
IMG_SIZE_MB   ?= 1024
BOOT_PART_MB  ?= 128
JOBS          ?= $(shell nproc)

BUILD_ENV := \
	VIVADO_BIN="$(VIVADO_BIN)" \
	BOOTGEN="$(BOOTGEN)" \
	CROSS_COMPILE="$(CROSS_COMPILE)" \
	DEBIAN_SUITE="$(DEBIAN_SUITE)" \
	DEBIAN_MIRROR="$(DEBIAN_MIRROR)" \
	IMG_SIZE_MB="$(IMG_SIZE_MB)" \
	BOOT_PART_MB="$(BOOT_PART_MB)" \
	JOBS="$(JOBS)"

.PHONY: all hdl linux uboot rootfs image clean distclean help

all: hdl linux uboot rootfs image

hdl:
	@$(BUILD_ENV) ./scripts/build-all.sh hdl

linux:
	@$(BUILD_ENV) ./scripts/build-all.sh linux

uboot:
	@$(BUILD_ENV) ./scripts/build-all.sh uboot

rootfs:
	@$(BUILD_ENV) ./scripts/build-all.sh rootfs

image:
	@$(BUILD_ENV) ./scripts/build-all.sh image

clean:
	rm -rf build output
	rm -rf board/hdl/pluto-7020/pluto_7020.* board/hdl/pluto-7020/*.log board/hdl/pluto-7020/*.jou board/hdl/pluto-7020/.Xil

distclean: clean
	sudo rm -rf rootfs

help:
	@echo "Zynq-7020 AD9361/AD9363 SDR Build Targets:"
	@echo "  make all        - Full build (hdl -> linux -> uboot -> rootfs -> image)"
	@echo "  make hdl        - Build Vivado bitstream, .bit.bin, and extract ps7_init_gpl"
	@echo "  make linux      - Build Linux 6.12.y uImage, modules, and -@ DTB"
	@echo "  make uboot      - Build U-Boot SPL (BOOT.BIN), single-board FIT u-boot.img, boot.scr"
	@echo "  make rootfs     - Build Debian $(DEBIAN_SUITE) armhf rootfs via mmdebstrap"
	@echo "  make image      - Package $(IMG_SIZE_MB) MiB flashable SD card .img"
	@echo "  make clean      - Remove build/, output/, and Vivado generated files"
	@echo "  make distclean  - clean + remove rootfs/"
	@echo ""
	@echo "Overridable variables:"
	@echo "  VIVADO_BIN=$(VIVADO_BIN)"
	@echo "  BOOTGEN=$(BOOTGEN)"
	@echo "  CROSS_COMPILE=$(CROSS_COMPILE)"
	@echo "  DEBIAN_SUITE=$(DEBIAN_SUITE)  IMG_SIZE_MB=$(IMG_SIZE_MB)  JOBS=$(JOBS)"
