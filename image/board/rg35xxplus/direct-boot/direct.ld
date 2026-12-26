SECTIONS {
	. = LOAD;
	.text : { *(.text.start) *(.text*) *(.rodata*) *(.data*) }
	. = ALIGN(4096);
	__file_end = .;
	/* bss and stack sit below the image, in free memory: the LZ4 kernel and
	 * the device tree follow the code */
	. = LOAD - 0x10000;
	.bss (NOLOAD) : { __bss_start = .; *(.bss*) *(COMMON) . = ALIGN(8); __bss_end = .; }
	/DISCARD/ : { *(.comment*) *(.note*) *(.eh_frame*) }
}
