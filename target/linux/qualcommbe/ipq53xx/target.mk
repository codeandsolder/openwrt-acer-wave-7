SUBTARGET:=ipq53xx
BOARDNAME:=Qualcomm Atheros IPQ53xx
# The linked allocatable .notes section is exposed at /sys/kernel/notes.
# Keep it in the actual flat kernel used by NAND and RAM FIT images.
KERNEL_KEEP_NOTES:=1
DEFAULT_PACKAGES +=

define Target/Description
	Build firmware images for Qualcomm Atheros IPQ53XX based boards.
endef
