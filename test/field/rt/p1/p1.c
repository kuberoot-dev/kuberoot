// P1: a cart-pole (inverted pendulum) closed over UDP.
//
//   p1 plant --peer IP [--port 9000] [--rate 1000] [--duration 600]
//            [--watchdog-ms 20] [--out result.json] [--trace trace.csv] [--show]
//   p1 ctl   [--port 9000] [--prio 80]
//
// The plant integrates the cart-pole (Barto, Sutton and Anderson's
// parameters) in ten substeps per period, sends a sensor frame every period
// and applies the force of the command that answers that frame. A command
// that has not arrived when the next period starts is late: the plant keeps
// the previous force (zero-order hold) and counts the miss. After
// watchdog-ms of consecutive misses the watchdog trips: force off until an
// on-time command arrives. A fall is |theta| > 0.6 rad; the plant then
// counts it and puts the pole back upright, so one run counts every fall.
// Timing is measured on the plant only (round trip on its CLOCK_MONOTONIC).
// The plant checks its own wake-ups: a run in which the plant woke more
// than a quarter period late is reported with plant_late > 0.
// The controller answers each sensor frame with an LQR force, at SCHED_FIFO
// with its memory locked.
#define _GNU_SOURCE
#include <arpa/inet.h>
#include <errno.h>
#include <math.h>
#include <poll.h>
#include <sched.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

struct sensor { uint32_t magic, seq; uint64_t sent_ns; double x, xd, th, thd; };
struct command { uint32_t magic, seq; double force; };
#define MAGIC_S 0x50315331u
#define MAGIC_C 0x50314331u

static uint64_t now_ns(void) {
	struct timespec t;
	clock_gettime(CLOCK_MONOTONIC, &t);
	return (uint64_t)t.tv_sec * 1000000000ull + t.tv_nsec;
}
static void ts_of(uint64_t ns, struct timespec *t) { t->tv_sec = ns / 1000000000ull; t->tv_nsec = ns % 1000000000ull; }
static const char *arg(int argc, char **argv, const char *name, const char *def) {
	for (int i = 2; i < argc - 1; i++) if (!strcmp(argv[i], name)) return argv[i + 1];
	return def;
}
static int realtime(int prio, char *why, size_t n) {
	int rc = 0;
	if (mlockall(MCL_CURRENT | MCL_FUTURE)) { snprintf(why, n, "mlockall: %s", strerror(errno)); rc = -1; }
	struct sched_param sp = { .sched_priority = prio };
	if (sched_setscheduler(0, SCHED_FIFO, &sp)) { snprintf(why, n, "SCHED_FIFO %d: %s", prio, strerror(errno)); rc = -1; }
	return rc;
}

// Cart-pole dynamics.
static const double G = 9.8, MC = 1.0, MP = 0.1, L = 0.5;
static void step(double *s, double f, double dt) {
	double x = s[0], xd = s[1], th = s[2], thd = s[3];
	double M = MC + MP, c = cos(th), sn = sin(th);
	double tmp = (f + MP * L * thd * thd * sn) / M;
	double thdd = (G * sn - c * tmp) / (L * (4.0 / 3.0 - MP * c * c / M));
	double xdd = tmp - MP * L * thdd * c / M;
	s[0] = x + dt * xd; s[1] = xd + dt * xdd; s[2] = th + dt * thd; s[3] = thd + dt * thdd;
}

// Box-Muller noise for the disturbance force.
static uint64_t rng = 88172645463325252ull;
static double urand(void) { rng ^= rng << 13; rng ^= rng >> 7; rng ^= rng << 17; return (rng >> 11) * (1.0 / 9007199254740992.0); }
static double gauss(void) { double u = urand() + 1e-12, v = urand(); return sqrt(-2 * log(u)) * cos(2 * M_PI * v); }

static int cmp_u64(const void *a, const void *b) { uint64_t x = *(const uint64_t *)a, y = *(const uint64_t *)b; return x < y ? -1 : x > y; }
static volatile sig_atomic_t stop;
static void on_signal(int s) { (void)s; stop = 1; }

static int plant(int argc, char **argv) {
	const char *peer = arg(argc, argv, "--peer", NULL);
	int port = atoi(arg(argc, argv, "--port", "9000"));
	int rate = atoi(arg(argc, argv, "--rate", "1000"));
	double duration = atof(arg(argc, argv, "--duration", "600"));
	double wd_ms = atof(arg(argc, argv, "--watchdog-ms", "20"));
	double fall_rad = atof(arg(argc, argv, "--fall-rad", "0.6"));
	double noise = atof(arg(argc, argv, "--noise", "0.5"));
	const char *out = arg(argc, argv, "--out", NULL);
	const char *trace = arg(argc, argv, "--trace", NULL);
	// --show: a live line on stderr, 5 times a second: the pole's angle on
	// a bar, late answers, falls and the watchdog.
	int show = 0;
	for (int i = 2; i < argc; i++) if (!strcmp(argv[i], "--show")) show = 1;
	if (!peer || rate <= 0) { fprintf(stderr, "plant: --peer required\n"); return 2; }
	char why[256] = "";
	int rt_ok = realtime(80, why, sizeof why) == 0;
	int fd = socket(AF_INET, SOCK_DGRAM, 0);
	struct sockaddr_in to = { .sin_family = AF_INET, .sin_port = htons(port) };
	inet_pton(AF_INET, peer, &to.sin_addr);
	struct sockaddr_in me = { .sin_family = AF_INET, .sin_port = htons(port + 1) };
	if (bind(fd, (void *)&me, sizeof me)) { perror("bind"); return 1; }
	connect(fd, (void *)&to, sizeof to);
	FILE *tr = trace ? fopen(trace, "w") : NULL;
	if (tr) fprintf(tr, "t_s,theta_rad,x_m,force_n,late_total,falls,watchdog\n");
	signal(SIGINT, on_signal); signal(SIGTERM, on_signal);

	uint64_t period = 1000000000ull / rate, periods = (uint64_t)(duration * rate);
	uint64_t wd_periods = (uint64_t)ceil(wd_ms * 1e-3 * rate);
	uint64_t *rtt = calloc(periods + 1, sizeof *rtt);
	uint64_t nrtt = 0, late = 0, run = 0, longest = 0, trips = 0, falls = 0, plant_late = 0, stale = 0;
	uint64_t worst_wake = 0;
	double s[4] = { 0, 0, 0.02, 0 }, force = 0, sq = 0;
	int tripped = 0;
	double dt = 1.0 / rate / 10;
	uint64_t start = now_ns() + 100000000ull, next = start;
	for (uint64_t n = 0; n < periods && !stop; n++) {
		struct timespec t; ts_of(next, &t);
		clock_nanosleep(CLOCK_MONOTONIC, TIMER_ABSTIME, &t, NULL);
		uint64_t woke = now_ns();
		if (woke - next > worst_wake) worst_wake = woke - next;
		if (woke - next > period / 4) plant_late++;
		struct sensor f = { MAGIC_S, (uint32_t)n, woke, s[0], s[1], s[2], s[3] };
		send(fd, &f, sizeof f, 0);
		next += period;
		// Wait for the answer to frame n until the next period starts.
		int got = 0;
		for (;;) {
			uint64_t t0 = now_ns();
			if (t0 >= next) break;
			struct pollfd p = { fd, POLLIN, 0 };
			int ms = (int)((next - t0) / 1000000ull);
			struct timespec to_ts; ts_of(next - t0, &to_ts);
			if (ppoll(&p, 1, &to_ts, NULL) <= 0) { (void)ms; break; }
			struct command c;
			while (recv(fd, &c, sizeof c, MSG_DONTWAIT) == sizeof c) {
				if (c.magic != MAGIC_C) continue;
				if (c.seq == (uint32_t)n) { got = 1; force = c.force; rtt[nrtt++] = now_ns() - woke; }
				else stale++;  // the answer to an earlier frame, arrived late
			}
			if (got) break;
		}
		if (got) { run = 0; tripped = 0; }
		else {
			late++; run++;
			if (run > longest) longest = run;
			if (run == wd_periods) trips++;
			if (run >= wd_periods) tripped = 1;
		}
		double applied = tripped ? 0 : force;
		for (int k = 0; k < 10; k++) step(s, applied + noise * gauss(), dt);
		sq += s[2] * s[2];
		if (fabs(s[2]) > fall_rad || fabs(s[0]) > 10) {
			falls++;
			s[0] = s[1] = s[3] = 0; s[2] = 0.02; force = 0;
		}
		if (show && n % (rate / 5 ? rate / 5 : 1) == 0) {
			char bar[42]; memset(bar, '-', 41); bar[41] = 0; bar[20] = '|';
			int pos = 20 + (int)lround(s[2] / fall_rad * 20);
			if (pos < 0) pos = 0;
			if (pos > 40) pos = 40;
			bar[pos] = 'O';
			fprintf(stderr, "\r t=%6.1fs  angle %+6.3f rad [%s]  late %-6llu falls %-3llu %s ", (double)n / rate, s[2], bar,
				(unsigned long long)late, (unsigned long long)falls, tripped ? "WATCHDOG: force off" : "                   ");
			fflush(stderr);
		}
		if (tr && n % (rate / 100 ? rate / 100 : 1) == 0)
			fprintf(tr, "%.3f,%.5f,%.4f,%.3f,%llu,%llu,%d\n", (double)n / rate, s[2], s[0], applied,
				(unsigned long long)late, (unsigned long long)falls, tripped);
	}
	uint64_t done = (now_ns() - start) / period;
	if (done > periods) done = periods;
	qsort(rtt, nrtt, sizeof *rtt, cmp_u64);
#define PCT(p) (nrtt ? rtt[(uint64_t)((nrtt - 1) * (p))] / 1000.0 : -1)
	char json[2048];
	snprintf(json, sizeof json,
		"{\"rate_hz\":%d,\"periods\":%llu,\"answered\":%llu,\"late\":%llu,\"late_per_million\":%.1f,"
		"\"longest_miss_run\":%llu,\"watchdog_trips\":%llu,\"watchdog_ms\":%.1f,\"falls\":%llu,"
		"\"stale_answers\":%llu,\"theta_rms_rad\":%.6f,\"rtt_us\":{\"min\":%.1f,\"p50\":%.1f,\"p99\":%.1f,"
		"\"p9999\":%.1f,\"max\":%.1f},\"plant_late\":%llu,\"plant_worst_wake_us\":%.1f,\"plant_rt\":%s,"
		"\"plant_rt_error\":\"%s\",\"valid\":%s}\n",
		rate, (unsigned long long)done, (unsigned long long)nrtt, (unsigned long long)late,
		done ? 1e6 * late / done : 0, (unsigned long long)longest, (unsigned long long)trips, wd_ms,
		(unsigned long long)falls, (unsigned long long)stale, done ? sqrt(sq / done) : 0,
		PCT(0), PCT(0.5), PCT(0.99), PCT(0.9999), nrtt ? rtt[nrtt - 1] / 1000.0 : -1,
		(unsigned long long)plant_late, worst_wake / 1000.0, rt_ok ? "true" : "false", why,
		(plant_late == 0 && rt_ok) ? "true" : "false");
	fputs(json, stdout);
	if (out) { FILE *o = fopen(out, "w"); if (o) { fputs(json, o); fclose(o); } }
	if (tr) fclose(tr);
	return 0;
}

static int ctl(int argc, char **argv) {
	int port = atoi(arg(argc, argv, "--port", "9000"));
	int prio = atoi(arg(argc, argv, "--prio", "80"));
	char why[256] = "";
	// --prio 0 keeps the scheduling policy the process was given (a
	// deadline pod's SCHED_DEADLINE reservation) and only locks memory.
	if (prio == 0) {
		if (mlockall(MCL_CURRENT | MCL_FUTURE)) { fprintf(stderr, "p1 ctl: mlockall: %s\n", strerror(errno)); return 1; }
	} else if (realtime(prio, why, sizeof why)) { fprintf(stderr, "p1 ctl: %s\n", why); if (!getenv("P1_ALLOW_NON_RT")) return 1; }
	cpu_set_t cs; sched_getaffinity(0, sizeof cs, &cs);
	char cpus[256] = ""; for (int i = 0; i < CPU_SETSIZE; i++) if (CPU_ISSET(i, &cs)) snprintf(cpus + strlen(cpus), sizeof cpus - strlen(cpus), "%d,", i);
	int fd = socket(AF_INET, SOCK_DGRAM, 0);
	struct sockaddr_in me = { .sin_family = AF_INET, .sin_port = htons(port), .sin_addr.s_addr = INADDR_ANY };
	if (bind(fd, (void *)&me, sizeof me)) { perror("bind"); return 1; }
	printf("p1 ctl: policy %d (FIFO prio %d), cpus %s port %d\n", sched_getscheduler(0), prio, cpus, port); fflush(stdout);
	// LQR gains for the linearised cart-pole at 1 kHz (Q = diag(1,1,100,10), R = 0.01).
	const double K[4] = { -9.7417, -20.5302, -174.9511, -48.6977 };
	uint64_t frames = 0, last = now_ns();
	signal(SIGTERM, on_signal);
	while (!stop) {
		struct sensor f; struct sockaddr_in from; socklen_t fl = sizeof from;
		ssize_t n = recvfrom(fd, &f, sizeof f, 0, (void *)&from, &fl);
		if (n != sizeof f || f.magic != MAGIC_S) continue;
		double u = -(K[0] * f.x + K[1] * f.xd + K[2] * f.th + K[3] * f.thd);
		if (u > 50) u = 50;
		if (u < -50) u = -50;
		struct command c = { MAGIC_C, f.seq, u };
		sendto(fd, &c, sizeof c, 0, (void *)&from, fl);
		if (++frames % 10000 == 0) {
			uint64_t t = now_ns();
			printf("p1 ctl: %llu frames, %.0f/s, cpu %d\n", (unsigned long long)frames, 10000 / ((t - last) / 1e9), sched_getcpu());
			fflush(stdout); last = t;
		}
	}
	return 0;
}

int main(int argc, char **argv) {
	if (argc > 1 && !strcmp(argv[1], "plant")) return plant(argc, argv);
	if (argc > 1 && !strcmp(argv[1], "ctl")) return ctl(argc, argv);
	fprintf(stderr, "usage: p1 plant --peer IP [...] | p1 ctl [--port N] [--prio N]\n");
	return 2;
}
