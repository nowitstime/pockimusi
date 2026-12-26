# Pockimusi: straight to the kernel (U-Boot bootdelay=0, uboot.fragment
# loads this script directly). nokaslr: don't relocate the kernel at every
# start. initcall_blacklist: skip the jitter RNG's self-test, over half of what
# the kernel computes before init (the Crypto Engine seeds the random pool).
# direct-boot/mkdirect.sh takes the first bootargs line below too.
setenv bootargs "root=PARTUUID=504f434b-02 rootfstype=squashfs ro rootwait init=/sbin/pocki-init console=tty1 quiet loglevel=0 fbcon=nodefer nokaslr initcall_blacklist=jent_mod_init"
load mmc 0:1 ${fdt_addr_r} sun50i-h700-anbernic-rg35xx-plus.dtb
# LZ4 kernel first (half the read): booti unpacks it through
# kernel_comp_addr_r and back to kernel_addr_r. If that fails, booti returns
# and the plain Image boots. pocki.kernel= in /proc/cmdline (boot.txt) shows
# which one booted.
if load mmc 0:1 ${kernel_addr_r} Image.lz4; then
  setenv kernel_comp_size ${filesize}
  setenv bootargs "${bootargs} pocki.kernel=lz4"
  booti ${kernel_addr_r} - ${fdt_addr_r}
  setenv bootargs "root=PARTUUID=504f434b-02 rootfstype=squashfs ro rootwait init=/sbin/pocki-init console=tty1 quiet loglevel=0 fbcon=nodefer nokaslr initcall_blacklist=jent_mod_init"
fi
load mmc 0:1 ${kernel_addr_r} Image
setenv bootargs "${bootargs} pocki.kernel=plain"
booti ${kernel_addr_r} - ${fdt_addr_r}
