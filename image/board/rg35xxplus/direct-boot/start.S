/* First bytes of the direct-boot payload. TF-A (BL31) jumps here at EL2 with
 * the MMU and caches off, exactly as it would jump to U-Boot. BL31 looks in
 * the first 2 KB for <its BL33 address><image size> and takes the device tree
 * that follows the image: U-Boot's layout, copied here so BL31 finds, patches
 * and uses our kernel's device tree the same way. */
	.section .text.start, "ax"
	.globl	_start
_start:
	b	reset
	nop
	.quad	LOAD_ADDR
payload_dtb:
	.quad	0		/* device tree offset, filled in by mkpayload.py */
payload_lz4:
	.quad	0		/* LZ4 kernel offset */
payload_lz4_size:
	.quad	0
reset:
	msr	daifset, #0xf
	adrp	x9, _start
	ldr	x10, =STACK_TOP
	mov	sp, x10
	adrp	x0, __bss_start
	add	x0, x0, :lo12:__bss_start
	adrp	x1, __bss_end
	add	x1, x1, :lo12:__bss_end
1:	cmp	x0, x1
	b.hs	2f
	str	xzr, [x0], #8
	b	1b
2:	mov	x0, x9
	ldr	x1, payload_lz4
	add	x1, x1, x9
	ldr	x2, payload_lz4_size
	ldr	x3, payload_dtb
	add	x3, x3, x9
	mov	x19, x3
	bl	direct_main	/* returns the kernel's entry point */
	mov	x20, x0
	/* arm64 boot protocol: MMU and D-cache off, x0 = device tree */
	mov	x0, x19
	mov	x1, xzr
	mov	x2, xzr
	mov	x3, xzr
	br	x20

	.globl	mmu_on
mmu_on:				/* x0 = level 1 table */
	msr	ttbr0_el2, x0
	ldr	x1, =0x00ff	/* attr0 = normal write-back, attr1 = device */
	msr	mair_el2, x1
	/* 39-bit addresses, 4 KB granule, WB WA inner-shareable walks, 40-bit PA */
	ldr	x1, =(0x80800000 | 25 | (1 << 8) | (1 << 10) | (3 << 12) | (2 << 16))
	msr	tcr_el2, x1
	isb
	tlbi	alle2
	dsb	ish
	ic	iallu
	dsb	ish
	isb
	mrs	x1, sctlr_el2
	ldr	x2, =0x1005	/* M, C, I */
	orr	x1, x1, x2
	msr	sctlr_el2, x1
	isb
	ret

	.globl	mmu_off
mmu_off:
	mrs	x1, sctlr_el2
	ldr	x2, =0x1005
	bic	x1, x1, x2
	msr	sctlr_el2, x1
	isb
	tlbi	alle2
	ic	iallu
	dsb	sy
	isb
	ret
	.ltorg
