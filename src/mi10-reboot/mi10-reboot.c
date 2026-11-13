// SPDX-License-Identifier: GPL-2.0
/*
 * mi10-reboot: reboot with a reason the bootloader understands, e.g.
 * "recovery" (boots the recovery partition) or "bootloader" (fastboot).
 * BusyBox's reboot can't pass one. Call it only after stopping services
 * and syncing (mi10-boot-lineage does that).
 *
 *   mi10-reboot <reason>
 */
#include <linux/reboot.h>
#include <stdio.h>
#include <sys/syscall.h>
#include <unistd.h>

int main(int argc, char **argv)
{
	if (argc != 2) {
		fprintf(stderr, "usage: %s recovery|bootloader|<reason>\n", argv[0]);
		return 2;
	}
	sync();
	syscall(SYS_reboot, LINUX_REBOOT_MAGIC1, LINUX_REBOOT_MAGIC2,
		LINUX_REBOOT_CMD_RESTART2, argv[1]);
	perror("reboot");
	return 1;
}
