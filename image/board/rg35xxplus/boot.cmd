# Pockimusi: straight to the kernel (U-Boot bootdelay=0)
setenv bootargs "root=PARTUUID=504f434b-02 rootfstype=squashfs ro rootwait init=/sbin/pocki-init console=tty1 quiet loglevel=0 fbcon=nodefer"
load mmc 0:1 ${fdt_addr_r} sun50i-h700-anbernic-rg35xx-plus.dtb
load mmc 0:1 ${kernel_addr_r} Image
booti ${kernel_addr_r} - ${fdt_addr_r}
