#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <errno.h>
#include <sys/stat.h>
#include <sys/sysmacros.h>
#include <grp.h>
#include <libdevmapper.h>

#define VOLID_MIN 1
#define VOLID_MAX 9999

#define ROOTFS_SECTORS  (5ULL * 1024 * 1024 * 2)
#define POOL_NAME       "fc-tp2"

static unsigned int dm_major;

static int get_dm_major(void)
{
	FILE *f;
	char line[256];
	unsigned int maj;
	char name[64];

	f = fopen("/proc/devices", "r");
	if (!f)
		return -1;
	while (fgets(line, sizeof(line), f)) {
		if (sscanf(line, " %u %63s", &maj, name) == 2 &&
		    strcmp(name, "device-mapper") == 0) {
			fclose(f);
			return maj;
		}
	}
	fclose(f);
	return -1;
}

int fc_tp2_provision(int fc_volid)
{
	unsigned int minor = fc_volid + 100;
	char snap_name[64];
	char msg[128];
	char params[128];
	char dev_path[64];
	struct dm_task *dmt;
	struct group *grp;
	uint32_t cookie = 0;

	/* send "create_snap <fc_volid> 0" to the pool */
	snprintf(msg, sizeof(msg), "create_snap %d 0", fc_volid);

	dmt = dm_task_create(DM_DEVICE_TARGET_MSG);
	if (!dmt)
		return -1;
	if (!dm_task_set_name(dmt, POOL_NAME) ||
	    !dm_task_set_sector(dmt, 0) ||
	    !dm_task_set_message(dmt, msg) ||
	    !dm_task_run(dmt)) {
		dm_task_destroy(dmt);
		return -1;
	}
	dm_task_destroy(dmt);

	/* create and activate the thin snapshot device */
	snprintf(snap_name, sizeof(snap_name), "fc-tp2-snap-%d", fc_volid);
	snprintf(params, sizeof(params), "/dev/mapper/" POOL_NAME " %d", fc_volid);

	dmt = dm_task_create(DM_DEVICE_CREATE);
	if (!dmt)
		return -1;
	if (!dm_task_set_name(dmt, snap_name) ||
	    !dm_task_set_major(dmt, dm_major) ||
	    !dm_task_set_minor(dmt, minor) ||
	    !dm_task_add_target(dmt, 0, ROOTFS_SECTORS, "thin", params) ||
	    !dm_task_set_cookie(dmt, &cookie,
		DM_UDEV_DISABLE_DM_RULES_FLAG |
		DM_UDEV_DISABLE_SUBSYSTEM_RULES_FLAG) ||
	    !dm_task_run(dmt)) {
		dm_task_destroy(dmt);
		return -1;
	}
	dm_udev_wait(cookie);
	dm_task_destroy(dmt);

	/* chown /dev/dm-<minor> to root:kvm, chmod 0660 */
	snprintf(dev_path, sizeof(dev_path), "/dev/dm-%u", minor);
	grp = getgrnam("kvm");
	if (grp) {
		chown(dev_path, 0, grp->gr_gid);
		chmod(dev_path, 0660);
	}

	return 0;
}

int fc_tp2_deprovision(int fc_volid)
{
	char snap_name[64];
	struct dm_task *dmt;
	uint32_t cookie = 0;
	char msg[128];

  /* delete the snapshot */
	snprintf(snap_name, sizeof(snap_name), "fc-tp2-snap-%d", fc_volid);

	dmt = dm_task_create(DM_DEVICE_REMOVE);
	if (!dmt)
		return -1;
	if (!dm_task_set_name(dmt, snap_name) ||
	    !dm_task_set_cookie(dmt, &cookie,
		DM_UDEV_DISABLE_DM_RULES_FLAG |
		DM_UDEV_DISABLE_SUBSYSTEM_RULES_FLAG) ||
	    !dm_task_run(dmt)) {
		dm_task_destroy(dmt);
		return -1;
	}
  //	dm_udev_wait(cookie);
	dm_task_destroy(dmt);

	/* send "delete <fc_volid>" to the pool */
	snprintf(msg, sizeof(msg), "delete %d", fc_volid);

	dmt = dm_task_create(DM_DEVICE_TARGET_MSG);
	if (!dmt)
		return -1;
	if (!dm_task_set_name(dmt, POOL_NAME) ||
	    !dm_task_set_sector(dmt, 0) ||
	    !dm_task_set_message(dmt, msg) ||
	    !dm_task_run(dmt)) {
		dm_task_destroy(dmt);
		return -1;
	}
	dm_task_destroy(dmt);




  
	return 0;
}

int main(int argc, char *argv[])
{
	int volid;
	int deprov = 0;
	char *endp;
	long val;

	/* suid-root: escalate real uid/gid so dm ioctls and chown work */
	if (setgid(0) < 0 || setuid(0) < 0) {
		fprintf(stderr, "setuid(0): %s (is the suid bit set?)\n",
			strerror(errno));
		return 1;
	}

	/* sanitize environment — prevent LD_PRELOAD / libdevmapper overrides */
	clearenv();

	if (argc < 2 || argc > 3) {
		fprintf(stderr, "usage: %s [-d] <volid>\n", argv[0]);
		return 1;
	}

	if (argc == 3) {
		if (strcmp(argv[1], "-d") != 0) {
			fprintf(stderr, "usage: %s [-d] <volid>\n", argv[0]);
			return 1;
		}
		deprov = 1;
		val = strtol(argv[2], &endp, 10);
	} else {
		val = strtol(argv[1], &endp, 10);
	}

	if (*endp != '\0' || val < VOLID_MIN || val > VOLID_MAX) {
		fprintf(stderr, "volid must be an integer in [%d, %d]\n",
			VOLID_MIN, VOLID_MAX);
		return 1;
	}
	volid = (int)val;

	int maj = get_dm_major();
	if (maj < 0) {
		fprintf(stderr, "cannot find device-mapper major number\n");
		return 1;
	}
	dm_major = maj;

	if (deprov) {
		if (fc_tp2_deprovision(volid) < 0) {
			fprintf(stderr, "deprovision %d failed\n", volid);
			return 1;
		}
	} else {
		if (fc_tp2_provision(volid) < 0) {
			fprintf(stderr, "provision %d failed\n", volid);
			return 1;
		}
	}

	return 0;
}
