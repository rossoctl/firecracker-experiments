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

static unsigned int dm_major;
static const char *pool_name = NULL;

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

/* Poll for device node existence after dm create (no udev sync) */
static int wait_for_dev(const char *path, int timeout_ms)
{
	struct stat st;
	for (int i = 0; i < timeout_ms; i++) {
		if (stat(path, &st) == 0)
			return 0;
		usleep(1000);
	}
	return -1;
}

int fc_tp2_provision(int fc_volid)
{
	unsigned int minor = fc_volid + 100;
	char snap_name[128];
	char msg[128];
	char params[256];
	char dev_path[64];
	struct dm_task *dmt;
	struct group *grp;

	/* send "create_snap <fc_volid> 0" to the pool */
	snprintf(msg, sizeof(msg), "create_snap %d 0", fc_volid);

	dmt = dm_task_create(DM_DEVICE_TARGET_MSG);
	if (!dmt)
		return -11;
	if (!dm_task_set_name(dmt, pool_name) ||
	    !dm_task_set_sector(dmt, 0) ||
	    !dm_task_set_message(dmt, msg) ||
	    !dm_task_run(dmt)) {
		dm_task_destroy(dmt);
		return -12;
	}
	dm_task_destroy(dmt);

	/* create and activate the thin snapshot device */
	snprintf(snap_name, sizeof(snap_name), "%s-snap-%d", pool_name, fc_volid);
	snprintf(params, sizeof(params), "/dev/mapper/%s %d", pool_name, fc_volid);

	dmt = dm_task_create(DM_DEVICE_CREATE);
	if (!dmt)
		return -13;
	if (!dm_task_set_name(dmt, snap_name) ||
	    !dm_task_set_major(dmt, dm_major) ||
	    !dm_task_set_minor(dmt, minor) ||
	    !dm_task_add_target(dmt, 0, ROOTFS_SECTORS, "thin", params) ||
	    !dm_task_run(dmt)) {
		dm_task_destroy(dmt);
		return -14;
	}
	dm_task_destroy(dmt);

	/* wait for devtmpfs to create the device node */
	snprintf(dev_path, sizeof(dev_path), "/dev/dm-%u", minor);
	if (wait_for_dev(dev_path, 1000) != 0)
		return -15;

	/* chown /dev/dm-<minor> to root:kvm, chmod 0660 */
	grp = getgrnam("kvm");
	if (!grp) return -16;
	if (chown(dev_path, 0, grp->gr_gid) != 0) return -17;
	if (chmod(dev_path, 0660) != 0) return -18;

	return 0;
}

/* Wait until the dm device has no openers, up to timeout_ms. */
static int wait_for_close(const char *dm_name, int timeout_ms)
{
	struct dm_task *dmt;
	struct dm_info info;

	for (int i = 0; i < timeout_ms; i++) {
		dmt = dm_task_create(DM_DEVICE_INFO);
		if (!dmt)
			return -1;
		if (!dm_task_set_name(dmt, dm_name) ||
		    !dm_task_run(dmt) ||
		    !dm_task_get_info(dmt, &info)) {
			dm_task_destroy(dmt);
			return -1;
		}
		dm_task_destroy(dmt);

		if (info.open_count == 0)
			return 0;
		usleep(1000);
	}
	return -1;
}

int fc_tp2_deprovision(int fc_volid)
{
	char snap_name[128];
	struct dm_task *dmt;
	char msg[128];

	snprintf(snap_name, sizeof(snap_name), "%s-snap-%d", pool_name, fc_volid);

	/* wait for all openers (firecracker, etc.) to close the device */
	if (wait_for_close(snap_name, 5000) != 0)
		return -2;

	/* delete the snapshot */
	dmt = dm_task_create(DM_DEVICE_REMOVE);
	if (!dmt)
		return -1;
	if (!dm_task_set_name(dmt, snap_name) ||
	    !dm_task_run(dmt)) {
		dm_task_destroy(dmt);
		return -1;
	}
	dm_task_destroy(dmt);

	/* send "delete <fc_volid>" to the pool */
	snprintf(msg, sizeof(msg), "delete %d", fc_volid);

	dmt = dm_task_create(DM_DEVICE_TARGET_MSG);
	if (!dmt)
		return -1;
	if (!dm_task_set_name(dmt, pool_name) ||
	    !dm_task_set_sector(dmt, 0) ||
	    !dm_task_set_message(dmt, msg) ||
	    !dm_task_run(dmt)) {
		dm_task_destroy(dmt);
		return -1;
	}
	dm_task_destroy(dmt);

	return 0;
}

static void usage(const char *prog)
{
	fprintf(stderr, "usage: %s -p <pool_name> [-d] <volid>\n", prog);
}

int main(int argc, char *argv[])
{
	int volid;
	int deprov = 0;
	char *endp;
	long val;
	int err;
	int opt;

	/* suid-root: escalate real uid/gid so dm ioctls and chown work */
	if (setgid(0) < 0 || setuid(0) < 0) {
		fprintf(stderr, "setuid(0): %s (is the suid bit set?)\n",
			strerror(errno));
		return 1;
	}

	/* sanitize environment — prevent LD_PRELOAD / libdevmapper overrides */
	clearenv();

	dm_udev_set_sync_support(0);

	while ((opt = getopt(argc, argv, "dp:")) != -1) {
		switch (opt) {
		case 'd':
			deprov = 1;
			break;
		case 'p':
			pool_name = optarg;
			break;
		default:
			usage(argv[0]);
			return 1;
		}
	}

	if (!pool_name) {
		fprintf(stderr, "%s: -p <pool_name> is required\n", argv[0]);
		usage(argv[0]);
		return 1;
	}

	if (optind != argc - 1) {
		usage(argv[0]);
		return 1;
	}

	val = strtol(argv[optind], &endp, 10);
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
		if ((err=fc_tp2_deprovision(volid)) < 0) {
			fprintf(stderr, "deprovision %d failed (exitcode %d)\n", volid, err);
			return 1;
		}
	} else {
		if ((err=fc_tp2_provision(volid)) < 0) {
			fprintf(stderr, "provision %d failed (exit code %d)\n", volid, err);
			return 1;
		}
	}

	return 0;
}
