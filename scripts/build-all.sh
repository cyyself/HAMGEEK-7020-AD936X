#!/usr/bin/env bash
# End-to-end 100%-from-source build script for Zynq-7020 AD9361/AD9363 SDR
# Usage:
#   ./scripts/build-all.sh [hdl|uboot|linux|rootfs|image|all]
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
VIVADO_BIN="${VIVADO_BIN:-/eda/Xilinx/2026.2/Vivado/bin}"
BOOTGEN="${BOOTGEN:-/eda/Xilinx/2025.2/Vivado/bin/bootgen}"
CROSS_COMPILE="${CROSS_COMPILE:-arm-linux-gnueabihf-}"
DEBIAN_SUITE="${DEBIAN_SUITE:-trixie}"
DEBIAN_MIRROR="${DEBIAN_MIRROR:-http://deb.debian.org/debian}"
IMG_SIZE_MB="${IMG_SIZE_MB:-1024}"
BOOT_PART_MB="${BOOT_PART_MB:-128}"
JOBS="${JOBS:-$(nproc)}"

HDL_PROJ="$ROOT_DIR/board/hdl/pluto-7020"
BUILD_UBOOT="$ROOT_DIR/build/u-boot"
BUILD_LINUX="$ROOT_DIR/build/linux"
ROOTFS="$ROOT_DIR/rootfs"
OUT_DIR="$ROOT_DIR/output"
BOOT_DIR="$OUT_DIR/boot"
IMG="$OUT_DIR/zynq7020-sdr-debian-${DEBIAN_SUITE}-6.12.img"

build_hdl() {
    echo "=== [1/5] Building Pluto-7020 HDL bitstream (Vivado) ==="
    export PATH="$VIVADO_BIN:$PATH"
    export ADI_HDL_DIR="$ROOT_DIR/hdl"
    export ADI_IGNORE_VERSION_CHECK=1
    make -C "$HDL_PROJ" -j"$JOBS"

    mkdir -p "$OUT_DIR" "$BOOT_DIR"
    cp "$HDL_PROJ/pluto_7020.runs/impl_1/system_top.bit" "$BOOT_DIR/system_top.bit"
    cp "$HDL_PROJ/pluto_7020.sdk/system_top.xsa" "$OUT_DIR/system_top.xsa"

    # Convert .bit -> .bit.bin for Linux fpga_manager
    cat > "$OUT_DIR/bit.bif" <<EOF
all:
{
    $BOOT_DIR/system_top.bit
}
EOF
    "$BOOTGEN" -image "$OUT_DIR/bit.bif" -arch zynq -process_bitstream bin -w on -o "$OUT_DIR/dummy.bin"
    mv "$BOOT_DIR/system_top.bit.bin" "$BOOT_DIR/system.bit.bin"
    rm -f "$OUT_DIR/dummy.bin" "$OUT_DIR/bit.bif"

    # Extract ps7_init_gpl.{c,h} for U-Boot SPL and fix strict-prototypes
    unzip -o -j "$OUT_DIR/system_top.xsa" ps7_init_gpl.c ps7_init_gpl.h -d "$ROOT_DIR/board/u-boot/"
    sed -i \
        -e 's/int ps7_init();/int ps7_init(void);/' \
        -e 's/int ps7_post_config();/int ps7_post_config(void);/' \
        -e 's/int ps7_debug();/int ps7_debug(void);/' \
        -e 's/void perf_reset_and_start_timer();/void perf_reset_and_start_timer(void);/' \
        "$ROOT_DIR/board/u-boot/ps7_init_gpl.h"
    sed -i \
        -e 's/^ps7GetSiliconVersion ()/ps7GetSiliconVersion (void)/' \
        -e 's/^ps7_post_config()/ps7_post_config(void)/' \
        -e 's/^ps7_debug()/ps7_debug(void)/' \
        -e 's/^ps7_init()/ps7_init(void)/' \
        -e 's/void perf_reset_and_start_timer()/void perf_reset_and_start_timer(void)/' \
        "$ROOT_DIR/board/u-boot/ps7_init_gpl.c"
}

build_uboot() {
    echo "=== [2/5] Building U-Boot 2026.01 SPL (BOOT.BIN) + single-board FIT (u-boot.img) ==="
    mkdir -p "$BUILD_UBOOT" "$BOOT_DIR"
    export ARCH=arm
    export CROSS_COMPILE

    # Build U-Boot board DTB (needs dtc; use host dtc or kernel dtc)
    local DTC_BIN
    DTC_BIN="$(command -v dtc || echo "$BUILD_LINUX/scripts/dtc/dtc")"
    cpp -nostdinc \
        -I "$ROOT_DIR/u-boot/arch/arm/dts" \
        -I "$ROOT_DIR/u-boot/dts/upstream/src/arm/xilinx" \
        -I "$ROOT_DIR/u-boot/dts/upstream/include" \
        -I "$ROOT_DIR/u-boot/include" \
        -undef -x assembler-with-cpp \
        "$ROOT_DIR/board/u-boot/zynq-7020-sdr-uboot.dts" \
        "$BUILD_UBOOT/zynq-7020-sdr-uboot.dts.pre"
    "$DTC_BIN" -I dts -O dtb -o "$BUILD_UBOOT/u-boot-board.dtb" "$BUILD_UBOOT/zynq-7020-sdr-uboot.dts.pre"

    make -C "$ROOT_DIR/u-boot" O="$BUILD_UBOOT" xilinx_zynq_virt_defconfig
    "$ROOT_DIR/u-boot/scripts/config" --file "$BUILD_UBOOT/.config" \
        --set-str CONFIG_DEFAULT_DEVICE_TREE "zynq-7020-sdr-uboot" \
        --set-str CONFIG_OF_LIST "" \
        --set-str CONFIG_SPL_OF_LIST "" \
        --set-str CONFIG_XILINX_PS_INIT_FILE "$ROOT_DIR/board/u-boot/ps7_init_gpl.c" \
        --disable CONFIG_OF_BOARD \
        --enable CONFIG_OF_SEPARATE
    make -C "$ROOT_DIR/u-boot" O="$BUILD_UBOOT" olddefconfig
    make -C "$ROOT_DIR/u-boot" O="$BUILD_UBOOT" -j"$JOBS" \
        EXT_DTB="$BUILD_UBOOT/u-boot-board.dtb" \
        u-boot-nodtb.bin spl/boot.bin

    "$BUILD_UBOOT/tools/mkimage" -f "$ROOT_DIR/board/u-boot/u-boot.its" "$BUILD_UBOOT/u-boot-sdr.img"
    "$BUILD_UBOOT/tools/mkimage" -A arm -T script -C none -n "Zynq7020-SDR Boot" \
        -d "$ROOT_DIR/board/boot/boot.cmd" "$BOOT_DIR/boot.scr"

    cp "$BUILD_UBOOT/spl/boot.bin" "$BOOT_DIR/BOOT.BIN"
    cp "$BUILD_UBOOT/u-boot-sdr.img" "$BOOT_DIR/u-boot.img"
}

build_linux() {
    echo "=== [3/5] Building ADI Linux 6.12.y kernel, modules, and board DTB ==="
    mkdir -p "$BUILD_LINUX" "$BOOT_DIR"
    export ARCH=arm
    export CROSS_COMPILE

    make -C "$ROOT_DIR/linux" O="$BUILD_LINUX" zynq_pluto_defconfig
    "$ROOT_DIR/linux/scripts/config" --file "$BUILD_LINUX/.config" \
        --enable CONFIG_EXT4_FS \
        --enable CONFIG_EXT4_FS_POSIX_ACL \
        --enable CONFIG_EXT4_FS_SECURITY \
        --enable CONFIG_BTRFS_FS \
        --enable CONFIG_BTRFS_FS_POSIX_ACL \
        --enable CONFIG_ZSTD_COMPRESS \
        --enable CONFIG_ZSTD_DECOMPRESS \
        --enable CONFIG_LZO_COMPRESS \
        --enable CONFIG_LZO_DECOMPRESS \
        --enable CONFIG_ZLIB_INFLATE \
        --enable CONFIG_ZLIB_DEFLATE \
        --enable CONFIG_CRYPTO_CRC32C \
        --enable CONFIG_VFAT_FS \
        --enable CONFIG_DEVTMPFS \
        --enable CONFIG_DEVTMPFS_MOUNT \
        --enable CONFIG_TMPFS_POSIX_ACL \
        --enable CONFIG_CGROUPS \
        --enable CONFIG_CGROUP_FREEZER \
        --enable CONFIG_CGROUP_DEVICE \
        --enable CONFIG_CGROUP_CPUACCT \
        --enable CONFIG_CGROUP_SCHED \
        --enable CONFIG_CGROUP_PIDS \
        --enable CONFIG_MEMCG \
        --enable CONFIG_FHANDLE \
        --enable CONFIG_INOTIFY_USER \
        --enable CONFIG_SIGNALFD \
        --enable CONFIG_TIMERFD \
        --enable CONFIG_EPOLL \
        --enable CONFIG_AUTOFS_FS \
        --enable CONFIG_DMIID \
        --enable CONFIG_BPF_SYSCALL \
        --enable CONFIG_CGROUP_BPF \
        --enable CONFIG_MACB \
        --enable CONFIG_REALTEK_PHY \
        --enable CONFIG_MARVELL_PHY \
        --enable CONFIG_MICREL_PHY \
        --enable CONFIG_MOTORCOMM_PHY \
        --enable CONFIG_MMC \
        --enable CONFIG_MMC_SDHCI \
        --enable CONFIG_MMC_SDHCI_PLTFM \
        --enable CONFIG_MMC_SDHCI_OF_ARASAN \
        --enable CONFIG_NOP_USB_XCEIV \
        --enable CONFIG_USB_ULPI \
        --enable CONFIG_USB_ULPI_BUS \
        --enable CONFIG_USB_ULPI_VIEWPORT \
        --enable CONFIG_FPGA \
        --enable CONFIG_FPGA_MGR_ZYNQ_FPGA \
        --enable CONFIG_FPGA_BRIDGE \
        --enable CONFIG_FPGA_REGION \
        --enable CONFIG_OF_FPGA_REGION \
        --enable CONFIG_OF_OVERLAY \
        --enable CONFIG_OF_CONFIGFS \
        --enable CONFIG_AD9361 \
        --enable CONFIG_CF_AXI_ADC \
        --enable CONFIG_CF_AXI_DDS \
        --enable CONFIG_AXI_DMAC \
        --enable CONFIG_IIO_BUFFER_DMAENGINE \
        --enable CONFIG_UIO \
        --enable CONFIG_UIO_PDRV_GENIRQ \
        --enable CONFIG_UIO_DMEM_GENIRQ \
        --enable CONFIG_PRINTK_TIME \
        --enable CONFIG_IKCONFIG \
        --enable CONFIG_IKCONFIG_PROC \
        --enable CONFIG_MAGIC_SYSRQ \
        --enable CONFIG_EXPERT \
        --enable CONFIG_PREEMPT \
        --disable CONFIG_HZ_100 \
        --enable CONFIG_HZ_1000 \
        --disable CONFIG_HZ_PERIODIC \
        --enable CONFIG_NO_HZ_FULL \
        --enable CONFIG_HIGH_RES_TIMERS \
        --enable CONFIG_IRQ_FORCED_THREADING \
        --enable CONFIG_RCU_BOOST \
        --enable CONFIG_RCU_NOCB_CPU \
        --enable CONFIG_IRQ_TIME_ACCOUNTING \
        --enable CONFIG_SCHED_HRTICK \
        --disable CONFIG_RT_GROUP_SCHED \
        --enable CONFIG_CPU_FREQ_DEFAULT_GOV_PERFORMANCE \
        --enable CONFIG_NAMESPACES \
        --enable CONFIG_UTS_NS \
        --enable CONFIG_IPC_NS \
        --enable CONFIG_USER_NS \
        --enable CONFIG_PID_NS \
        --enable CONFIG_NET_NS \
        --enable CONFIG_SECCOMP \
        --enable CONFIG_SECCOMP_FILTER \
        --enable CONFIG_TMPFS_XATTR \
        --module CONFIG_OVERLAY_FS \
        --module CONFIG_SQUASHFS \
        --module CONFIG_FUSE_FS \
        --module CONFIG_EXFAT_FS \
        --module CONFIG_ZSMALLOC \
        --module CONFIG_ZRAM \
        --enable CONFIG_NETFILTER \
        --module CONFIG_NF_CONNTRACK \
        --module CONFIG_NF_TABLES \
        --enable CONFIG_NF_TABLES_INET \
        --enable CONFIG_NF_TABLES_IPV4 \
        --enable CONFIG_NF_TABLES_IPV6 \
        --module CONFIG_NFT_CT \
        --module CONFIG_NFT_NAT \
        --module CONFIG_NFT_MASQ \
        --module CONFIG_WIREGUARD \
        --module CONFIG_TUN \
        --module CONFIG_BRIDGE \
        --module CONFIG_VLAN_8021Q \
        --module CONFIG_TCP_CONG_BBR \
        --module CONFIG_USB_ACM \
        --enable CONFIG_USB_ANNOUNCE_NEW_DEVICES \
        --module CONFIG_MEDIA_SUPPORT \
        --enable CONFIG_MEDIA_SDR_SUPPORT \
        --enable CONFIG_MEDIA_USB_SUPPORT \
        --enable CONFIG_MEDIA_DIGITAL_TV_SUPPORT \
        --module CONFIG_DVB_USB_V2 \
        --module CONFIG_DVB_USB_RTL28XXU \
        --module CONFIG_DVB_RTL2832 \
        --module CONFIG_DVB_RTL2832_SDR \
        --module CONFIG_MEDIA_TUNER_R820T \
        --module CONFIG_MEDIA_TUNER_E4000 \
        --module CONFIG_MEDIA_TUNER_FC0012 \
        --module CONFIG_MEDIA_TUNER_FC0013 \
        --module CONFIG_MEDIA_TUNER_FC2580
    make -C "$ROOT_DIR/linux" O="$BUILD_LINUX" olddefconfig
    make -C "$ROOT_DIR/linux" O="$BUILD_LINUX" -j"$JOBS" UIMAGE_LOADADDR=0x8000 uImage modules

    cpp -nostdinc \
        -I "$ROOT_DIR/linux/include" \
        -I "$ROOT_DIR/linux/arch/arm/boot/dts/xilinx" \
        -I "$ROOT_DIR/linux/arch/arm/boot/dts" \
        -undef -x assembler-with-cpp \
        "$ROOT_DIR/board/dts/zynq-7020-sdr.dts" \
        "$BUILD_LINUX/zynq-7020-sdr.dts.pre"
    "$BUILD_LINUX/scripts/dtc/dtc" -@ -I dts -O dtb \
        -o "$BUILD_LINUX/devicetree.dtb" "$BUILD_LINUX/zynq-7020-sdr.dts.pre"

    cp "$BUILD_LINUX/arch/arm/boot/uImage" "$BOOT_DIR/uImage"
    cp "$BUILD_LINUX/devicetree.dtb" "$BOOT_DIR/devicetree.dtb"
}

build_rootfs() {
    echo "=== [4/5] Building Debian ${DEBIAN_SUITE} armhf rootfs ==="
    sudo rm -rf "$ROOTFS"
    sudo mmdebstrap --arch=armhf --variant=minbase \
        --include="systemd,systemd-sysv,systemd-timesyncd,systemd-resolved,udev,kmod,openssh-server,iproute2,iputils-ping,net-tools,dhcpcd-base,sudo,nano,vim-tiny,ca-certificates,curl,usbutils,i2c-tools,ethtool,locales,libiio-utils,iiod,python3-libiio,device-tree-compiler,fdisk,e2fsprogs,dosfstools,btrfs-progs,avahi-daemon,gpiod,python3-numpy,soapysdr-tools,soapyremote-server,iperf3" \
        "$DEBIAN_SUITE" "$ROOTFS" "$DEBIAN_MIRROR"

    # Install kernel modules
    local KREL
    KREL="$(cat "$BUILD_LINUX/include/config/kernel.release")"
    sudo env ARCH=arm CROSS_COMPILE="$CROSS_COMPILE" \
        make -C "$ROOT_DIR/linux" O="$BUILD_LINUX" INSTALL_MOD_PATH="$ROOTFS" modules_install
    sudo rm -f "$ROOTFS/lib/modules/$KREL/build"

    # Basic configuration
    echo "zynq7020-sdr" | sudo tee "$ROOTFS/etc/hostname" >/dev/null
    sudo tee "$ROOTFS/etc/hosts" >/dev/null <<'EOF'
127.0.0.1   localhost
127.0.1.1   zynq7020-sdr
::1         localhost ip6-localhost ip6-loopback
EOF
    sudo tee "$ROOTFS/etc/fstab" >/dev/null <<'EOF'
/dev/mmcblk0p2  /      btrfs  defaults,noatime,compress=zstd  0  0
/dev/mmcblk0p1  /boot  vfat   defaults                        0  2
EOF
    # Use DHCP-provided DNS via systemd-resolved
    sudo ln -sf /run/systemd/resolve/stub-resolv.conf "$ROOTFS/etc/resolv.conf"

    # Credentials & first-boot SSH host key generation
    echo "root:analog" | sudo chroot "$ROOTFS" chpasswd
    sudo mkdir -p "$ROOTFS/etc/ssh/sshd_config.d"
    sudo tee "$ROOTFS/etc/ssh/sshd_config.d/99-root.conf" >/dev/null <<'EOF'
PermitRootLogin yes
EOF
    sudo rm -f "$ROOTFS"/etc/ssh/ssh_host_*
    sudo tee "$ROOTFS/etc/systemd/system/ssh-host-keygen.service" >/dev/null <<'EOF'
[Unit]
Description=Generate SSH host keys on first boot
Before=ssh.service
ConditionPathExists=!/etc/ssh/ssh_host_ed25519_key

[Service]
Type=oneshot
ExecStart=/usr/bin/ssh-keygen -A

[Install]
WantedBy=multi-user.target
EOF

    # Ensure unique /etc/machine-id is generated on first boot (gives each board a unique persistent MAC)
    sudo truncate -s 0 "$ROOTFS/etc/machine-id"

    # Persistent deterministic MAC for Zynq GEM (no EEPROM) via systemd-udevd
    sudo mkdir -p "$ROOTFS/etc/systemd/network"
    sudo tee "$ROOTFS/etc/systemd/network/10-eth0.link" >/dev/null <<'EOF'
[Match]
OriginalName=eth0

[Link]
MACAddressPolicy=persistent
EOF

    # Network: DHCP by default; add 192.168.1.10/24 ONLY if DHCP fails (no global IPv4)
    sudo tee "$ROOTFS/etc/systemd/network/20-wired.network" >/dev/null <<'EOF'
[Match]
Name=eth* end*

[Network]
DHCP=yes
LinkLocalAddressing=fallback
EOF

    sudo tee "$ROOTFS/etc/systemd/system/eth-fallback-ip.service" >/dev/null <<'EOF'
[Unit]
Description=Assign fallback 192.168.1.10/24 only when DHCP fails
After=systemd-networkd.service
Wants=systemd-networkd.service

[Service]
Type=oneshot
ExecStart=/bin/sh -c 'for i in $(seq 1 15); do ip -4 -o addr show dev eth0 scope global | grep -q "inet " && exit 0; sleep 1; done; ip addr add 192.168.1.10/24 dev eth0 2>/dev/null || true'

[Install]
WantedBy=multi-user.target
EOF

    sudo tee "$ROOTFS/etc/systemd/system/resize-rootfs.service" >/dev/null <<'EOF'
[Unit]
Description=Expand Btrfs root partition and filesystem to full SD card size on first boot
After=local-fs.target
ConditionPathExists=!/var/lib/rootfs-expanded

[Service]
Type=oneshot
ExecStart=/bin/sh -c 'echo ", +" | /usr/sbin/sfdisk -N 2 --no-reread --force /dev/mmcblk0 && /usr/bin/partx -u /dev/mmcblk0 && /usr/bin/btrfs filesystem resize max / && touch /var/lib/rootfs-expanded'

[Install]
WantedBy=multi-user.target
EOF

    sudo chroot "$ROOTFS" systemctl enable \
        systemd-networkd systemd-resolved systemd-timesyncd ssh ssh-host-keygen.service eth-fallback-ip.service resize-rootfs.service iiod avahi-daemon serial-getty@ttyPS0.service

    # Copy FPGA bitstream firmware
    sudo mkdir -p "$ROOTFS/lib/firmware" "$ROOTFS/boot"
    if [[ -f "$BOOT_DIR/system.bit.bin" ]]; then
        sudo cp "$BOOT_DIR/system.bit.bin" "$ROOTFS/lib/firmware/system.bit.bin"
    fi
}

build_image() {
    echo "=== [5/5] Packaging flashable SD card image: $IMG ==="
    local BOOT_SECTORS=$((BOOT_PART_MB * 2048))
    local P2_START=$((2048 + BOOT_SECTORS))

    rm -f "$IMG"
    truncate -s "${IMG_SIZE_MB}M" "$IMG"
    /usr/sbin/sfdisk "$IMG" <<EOF
label: dos
unit: sectors

1 : start=2048, size=${BOOT_SECTORS}, type=c, bootable
2 : start=${P2_START}, type=83
EOF

    local LOOP
    LOOP="$(sudo /usr/sbin/losetup --find --show --partscan "$IMG")"
    trap 'sudo umount "$OUT_DIR/mnt_boot" "$OUT_DIR/mnt_root" 2>/dev/null || true; sudo /usr/sbin/losetup -d "'"$LOOP"'" 2>/dev/null || true' EXIT

    sudo /usr/sbin/mkfs.vfat -F 32 -n BOOT "${LOOP}p1"
    sudo /usr/sbin/mkfs.btrfs -f -L rootfs "${LOOP}p2"

    mkdir -p "$OUT_DIR/mnt_boot" "$OUT_DIR/mnt_root"
    sudo mount "${LOOP}p1" "$OUT_DIR/mnt_boot"
    sudo mount -o compress=zstd,noatime "${LOOP}p2" "$OUT_DIR/mnt_root"

    sudo cp "$BOOT_DIR/"* "$OUT_DIR/mnt_boot/"
    sudo cp -a "$ROOTFS/." "$OUT_DIR/mnt_root/"
    sync

    sudo umount "$OUT_DIR/mnt_boot" "$OUT_DIR/mnt_root"
    rmdir "$OUT_DIR/mnt_boot" "$OUT_DIR/mnt_root"
    sudo /usr/sbin/losetup -d "$LOOP"
    trap - EXIT

    ls -lh "$IMG"
}

STAGE="${1:-all}"
case "$STAGE" in
    hdl)    build_hdl ;;
    uboot)  build_uboot ;;
    linux)  build_linux ;;
    rootfs) build_rootfs ;;
    image)  build_image ;;
    all)
        build_hdl
        build_linux
        build_uboot
        build_rootfs
        build_image
        ;;
    *)
        echo "Usage: $0 [hdl|uboot|linux|rootfs|image|all]" >&2
        exit 1
        ;;
esac
