// rtcheck: what a container is allowed to do for real-time work, as JSON.
// Tries SCHED_FIFO 80 and mlockall, and reports the CPUs the container may
// run on and the CFS quota of its cgroup. With --sleep it then waits, so the
// pod stays for inspection.
#define _GNU_SOURCE
#include <errno.h>
#include <sched.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <unistd.h>
#include <stdint.h>
#include <sys/syscall.h>

// sched_setattr has no glibc wrapper.
struct dl_attr { uint32_t size, policy; uint64_t flags; int32_t nice; uint32_t prio; uint64_t runtime, deadline, period; };
#ifndef SCHED_DEADLINE
#define SCHED_DEADLINE 6
#endif

static void file(const char *key, const char *path, int comma) {
	char buf[512] = "";
	FILE *f = fopen(path, "r");
	if (f) { if (!fgets(buf, sizeof buf, f)) buf[0] = 0; fclose(f); }
	buf[strcspn(buf, "\n")] = 0;
	printf("\"%s\":\"%s\"%s", key, f ? buf : "unreadable", comma ? "," : "");
}

int main(int argc, char **argv) {
	struct sched_param sp = { .sched_priority = 80 };
	int fifo = sched_setscheduler(0, SCHED_FIFO, &sp), fifo_errno = fifo ? errno : 0;
	int lock = mlockall(MCL_CURRENT | MCL_FUTURE), lock_errno = lock ? errno : 0;
	cpu_set_t cs; sched_getaffinity(0, sizeof cs, &cs);
	char cpus[512] = "";
	for (int i = 0; i < CPU_SETSIZE; i++)
		if (CPU_ISSET(i, &cs)) snprintf(cpus + strlen(cpus), sizeof cpus - strlen(cpus), "%s%d", cpus[0] ? "," : "", i);
	printf("{\"fifo80\":%s,\"fifo_error\":\"%s\",\"mlockall\":%s,\"mlock_error\":\"%s\",\"policy\":%d,\"cpus\":\"%s\",",
		fifo ? "false" : "true", fifo ? strerror(fifo_errno) : "", lock ? "false" : "true", lock ? strerror(lock_errno) : "",
		sched_getscheduler(0), cpus);
	file("cpu_max", "/sys/fs/cgroup/cpu.max", 1);
	file("cpuset_effective", "/sys/fs/cgroup/cpuset.cpus.effective", 1);
	file("cpuset_partition", "/sys/fs/cgroup/cpuset.cpus.partition", 1);
	file("cpu_rt_max", "/sys/fs/cgroup/cpu.rt.max", 0);
	printf("}\n");
	fflush(stdout);
	// --deadline: can a task here take SCHED_DEADLINE (200 us every 1 ms)?
	if (argc > 1 && !strcmp(argv[1], "--deadline")) {
		struct sched_param z = { 0 };
		sched_setscheduler(0, SCHED_OTHER, &z);
		struct dl_attr a = { sizeof a, SCHED_DEADLINE, 0, 0, 0, 200000, 1000000, 1000000 };
		int r = syscall(SYS_sched_setattr, 0, &a, 0);
		printf("{\"deadline\":%s,\"deadline_error\":\"%s\"}\n", r ? "false" : "true", r ? strerror(errno) : "");
		fflush(stdout);
	}
	if (argc > 1 && (!strcmp(argv[1], "--sleep") || (argc > 2 && !strcmp(argv[2], "--sleep")))) for (;;) pause();
	return 0;
}
