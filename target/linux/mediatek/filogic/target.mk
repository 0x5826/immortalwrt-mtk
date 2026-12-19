ARCH:=aarch64
SUBTARGET:=filogic
BOARDNAME:=Filogic 8x0 (MT798x)
CPU_TYPE:=cortex-a53
DEFAULT_PACKAGES += fitblk kmod-br-netfilter kmod-crypto-hw-safexcel smp_util wpad-openssl uboot-envtools
KERNELNAME:=Image dtbs
DEFAULT_PROFILE:=bananapi_bpi-r4

define Target/Description
	Build firmware images for MediaTek Filogic ARM based boards.
endef
