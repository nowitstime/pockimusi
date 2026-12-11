# Pockimusi: straight to the kernel (U-Boot bootdelay=0, uboot.fragment
# loads this script directly)
setenv bootargs "root=PARTUUID=504f434b-02 rootfstype=squashfs ro rootwait init=/sbin/pocki-init console=tty1 quiet loglevel=0 fbcon=nodefer"
load mmc 0:1 ${fdt_addr_r} sun50i-h700-anbernic-rg35xx-plus.dtb
# LZ4 kernel first (half the read): booti unpacks it through
# kernel_comp_addr_r and back to kernel_addr_r. If that fails, booti returns
# and the plain Image boots. pocki.kernel= in /proc/cmdline (boot.txt) shows
# which one booted.
test -n "${kernel_comp_addr_r}" || setenv kernel_comp_addr_r 0x44000000
if load mmc 0:1 ${kernel_addr_r} Image.lz4; then
  setenv kernel_comp_size ${filesize}
  setenv bootargs "${bootargs} pocki.kernel=lz4"
  booti ${kernel_addr_r} - ${fdt_addr_r}
  setenv bootargs "root=PARTUUID=504f434b-02 rootfstype=squashfs ro rootwait init=/sbin/pocki-init console=tty1 quiet loglevel=0 fbcon=nodefer"
fi
load mmc 0:1 ${kernel_addr_r} Image
setenv bootargs "${bootargs} pocki.kernel=plain"
booti ${kernel_addr_r} - ${fdt_addr_r}
