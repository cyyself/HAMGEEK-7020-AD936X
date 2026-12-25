echo "=== Zynq-7020 AD9361 SDR (100% Source Boot) ==="
setenv bootargs "console=ttyPS0,115200 earlycon root=/dev/mmcblk0p2 rootfstype=btrfs rootflags=compress=zstd,noatime rw rootwait"
setenv loadbit_addr 0x01000000
setenv kernel_addr_r 0x04000000
setenv fdt_addr_r 0x08000000

if mmc dev 0 && mmc rescan; then
    echo "SD card initialized"
else
    echo "ERROR: SD card initialization failed"
    exit
fi

echo "Loading Vivado 2026.2 FPGA bitstream (system_top.bit)..."
if load mmc 0:1 ${loadbit_addr} system_top.bit; then
    echo "Programming FPGA..."
else
    echo "ERROR: Cannot read system_top.bit from mmc 0:1"
    exit
fi

if fpga loadb 0 ${loadbit_addr} ${filesize}; then
    echo "FPGA programmed successfully"
else
    echo "ERROR: FPGA programming failed"
    exit
fi

echo "Loading Linux 6.12 uImage..."
if load mmc 0:1 ${kernel_addr_r} uImage; then
    echo "Kernel loaded"
else
    echo "ERROR: Cannot read uImage from mmc 0:1"
    exit
fi

echo "Loading devicetree.dtb..."
if load mmc 0:1 ${fdt_addr_r} devicetree.dtb; then
    echo "Device tree loaded"
else
    echo "ERROR: Cannot read devicetree.dtb from mmc 0:1"
    exit
fi

bootm ${kernel_addr_r} - ${fdt_addr_r}
