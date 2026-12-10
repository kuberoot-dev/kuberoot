// P4: an IEC 61850-9-2 sampled-values stream and a protection relay that
// trips by GOOSE, built on libiec61850.
//
//   sv61850 plant --iface IF [--rate 4000] [--duration 1800] [--fault-every 10]
//                 [--out result.json]
//   sv61850 relay --iface IF [--threshold 500] [--count 4]
//
// The plant is a merging unit: it publishes SV frames (svID MU01, APPID
// 0x4000) at --rate frames per second, a 50 Hz current of 100 A amplitude,
// and every --fault-every seconds a fault of 1000 A for 200 ms. It listens
// for the relay's GOOSE (APPID 0x1000, gocbRef RLY/LLN0$GO$trip) and
// measures, on its own CLOCK_MONOTONIC, the time from the first fault
// sample it sent to the first GOOSE whose trip bit is set. A fault without
// a trip within 100 ms counts as missed. It also counts its own late
// sends (woke more than a quarter period late).
// The relay subscribes to the stream and runs an overcurrent element: --count
// consecutive samples above --threshold trip it (GOOSE with the trip bit
// set, new stNum); the trip resets when the current falls back. It runs at
// SCHED_FIFO 80 with its memory locked.
#define _GNU_SOURCE
#include <math.h>
#include <stdbool.h>
#include <sched.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <time.h>
#include <unistd.h>

#include "goose_publisher.h"
#include "goose_receiver.h"
#include "goose_subscriber.h"
#include "hal_thread.h"
#include "sv_publisher.h"
#include "sv_subscriber.h"

static const char *arg(int argc, char **argv, const char *n, const char *d) {
	for (int i = 2; i < argc - 1; i++) if (!strcmp(argv[i], n)) return argv[i + 1];
	return d;
}
static uint64_t now_ns(void) { struct timespec t; clock_gettime(CLOCK_MONOTONIC, &t); return (uint64_t)t.tv_sec * 1000000000ull + t.tv_nsec; }
static volatile int stop;
static void on_sig(int s) { (void)s; stop = 1; }
static void rt(void) {
	mlockall(MCL_CURRENT | MCL_FUTURE);
	struct sched_param sp = { .sched_priority = 80 };
	if (sched_setscheduler(0, SCHED_FIFO, &sp)) perror("SCHED_FIFO");
}

// ---- plant -------------------------------------------------------------------
static volatile uint64_t fault_ns;   // first fault sample of the current fault
static volatile uint64_t trip_seen;  // set by the GOOSE listener
static volatile uint32_t last_st;
static uint64_t *delays; static int ndelays;

static void goose_listener(GooseSubscriber sub, void *p) {
	(void)p;
	uint32_t st = GooseSubscriber_getStNum(sub);
	MmsValue *v = GooseSubscriber_getDataSetValues(sub);
	MmsValue *b = v ? MmsValue_getElement(v, 0) : NULL;
	int trip = b && MmsValue_getBoolean(b);
	if (st != last_st) {
		last_st = st;
		if (trip && fault_ns && !trip_seen) trip_seen = now_ns();
	}
}

static int plant(int argc, char **argv) {
	const char *iface = arg(argc, argv, "--iface", "l2");
	int rate = atoi(arg(argc, argv, "--rate", "4000"));
	double duration = atof(arg(argc, argv, "--duration", "1800"));
	double every = atof(arg(argc, argv, "--fault-every", "10"));
	const char *out = arg(argc, argv, "--out", NULL);
	rt();
	CommParameters cp = { .vlanPriority = 4, .vlanId = 0, .appId = 0x4000, .dstAddress = { 0x01, 0x0c, 0xcd, 0x04, 0x00, 0x01 } };
	SVPublisher svp = SVPublisher_create(&cp, iface);
	if (!svp) { fprintf(stderr, "SV publisher on %s failed\n", iface); return 1; }
	SVPublisher_ASDU asdu = SVPublisher_addASDU(svp, "MU01", NULL, 1);
	int ia = SVPublisher_ASDU_addFLOAT(asdu);
	SVPublisher_ASDU_addQuality(asdu);
	SVPublisher_setupComplete(svp);

	GooseReceiver gr = GooseReceiver_create();
	GooseReceiver_setInterfaceId(gr, iface);
	GooseSubscriber gs = GooseSubscriber_create("RLYLD0/LLN0$GO$trip", NULL);
	GooseSubscriber_setAppId(gs, 0x1000);
	GooseSubscriber_setListener(gs, goose_listener, NULL);
	GooseReceiver_addSubscriber(gr, gs);
	GooseReceiver_start(gr);

	uint64_t period = 1000000000ull / rate, frames = (uint64_t)(duration * rate);
	uint64_t fault_every = (uint64_t)(every * rate), fault_len = (uint64_t)(0.2 * rate);
	int nfaults = (int)(frames / fault_every) + 1;
	delays = calloc(nfaults, sizeof *delays);
	uint64_t late = 0, worst = 0; int faults = 0, missed = 0;
	uint64_t next = now_ns() + 100000000ull;
	signal(SIGINT, on_sig); signal(SIGTERM, on_sig);
	for (uint64_t n = 0; n < frames && !stop; n++) {
		struct timespec ts = { next / 1000000000ull, next % 1000000000ull };
		clock_nanosleep(CLOCK_MONOTONIC, TIMER_ABSTIME, &ts, NULL);
		uint64_t w = now_ns();
		if (w - next > worst) worst = w - next;
		if (w - next > period / 4) late++;
		next += period;
		uint64_t inf = n % fault_every;
		int fault = n >= fault_every && inf < fault_len;
		double amp = fault ? 1000.0 : 100.0;
		float i = (float)(amp * sin(2 * M_PI * 50.0 * (double)n / rate));
		SVPublisher_ASDU_setFLOAT(asdu, ia, i);
		SVPublisher_ASDU_setSmpCnt(asdu, (uint16_t)(n % rate));
		if (fault && inf == 0) { fault_ns = now_ns(); trip_seen = 0; faults++; }
		SVPublisher_publish(svp);
		// A fault ends 100 ms after it starts for the purpose of counting:
		// trip by then or missed.
		if (fault_ns && now_ns() - fault_ns > 100000000ull) {
			if (trip_seen) delays[ndelays++] = trip_seen - fault_ns; else missed++;
			fault_ns = 0;
		}
	}
	GooseReceiver_stop(gr);
	// Sort the delays for percentiles.
	for (int a = 1; a < ndelays; a++) { uint64_t v = delays[a]; int b = a - 1; while (b >= 0 && delays[b] > v) { delays[b + 1] = delays[b]; b--; } delays[b + 1] = v; }
#define D(q) (ndelays ? delays[(int)((ndelays - 1) * (q))] / 1000.0 : -1)
	char js[1024];
	snprintf(js, sizeof js, "{\"rate\":%d,\"faults\":%d,\"trips\":%d,\"missed\":%d,\"fault_to_trip_us\":{\"min\":%.1f,\"p50\":%.1f,\"p99\":%.1f,\"max\":%.1f},"
		"\"over_3ms\":%d,\"plant_late\":%llu,\"plant_worst_wake_us\":%.1f,\"valid\":%s}\n",
		rate, faults, ndelays, missed, D(0), D(0.5), D(0.99), ndelays ? delays[ndelays - 1] / 1000.0 : -1,
		({ int c = 0; for (int a = 0; a < ndelays; a++) c += delays[a] > 3000000ull; c; }),
		(unsigned long long)late, worst / 1000.0, late ? "false" : "true");
	fputs(js, stdout);
	if (out) { FILE *f = fopen(out, "w"); if (f) { fputs(js, f); fclose(f); } }
	return 0;
}

// ---- relay -------------------------------------------------------------------
static GoosePublisher gp;
static LinkedList dataset;
static int over, tripped, need;
static float threshold;
static uint32_t frames;

static void publish_state(int trip) {
	MmsValue_setBoolean(LinkedList_getData(LinkedList_get(dataset, 0)), trip);
	GoosePublisher_increaseStNum(gp);
	GoosePublisher_publish(gp, dataset);
}
static void sv_listener(SVSubscriber sub, void *p, SVSubscriber_ASDU asdu) {
	(void)sub; (void)p;
	float i = SVSubscriber_ASDU_getFLOAT32(asdu, 0);
	frames++;
	if (fabsf(i) > threshold) over++; else if (fabsf(i) < threshold / 4) over = over > 0 ? over - 1 : 0;
	if (!tripped && over >= need) { tripped = 1; publish_state(1); }
	else if (tripped && over == 0) { tripped = 0; publish_state(0); }
}
static int relay(int argc, char **argv) {
	const char *iface = arg(argc, argv, "--iface", "eth1");
	threshold = atof(arg(argc, argv, "--threshold", "500"));
	need = atoi(arg(argc, argv, "--count", "4"));
	rt();
	CommParameters cp = { .vlanPriority = 4, .vlanId = 0, .appId = 0x1000, .dstAddress = { 0x01, 0x0c, 0xcd, 0x01, 0x00, 0x01 } };
	gp = GoosePublisher_create(&cp, iface);
	if (!gp) { fprintf(stderr, "GOOSE publisher on %s failed\n", iface); return 1; }
	GoosePublisher_setGoCbRef(gp, "RLYLD0/LLN0$GO$trip");
	GoosePublisher_setConfRev(gp, 1);
	GoosePublisher_setDataSetRef(gp, "RLYLD0/LLN0$trip");
	dataset = LinkedList_create();
	LinkedList_add(dataset, MmsValue_newBoolean(0));
	SVReceiver r = SVReceiver_create();
	SVReceiver_setInterfaceId(r, iface);
	SVSubscriber s = SVSubscriber_create(NULL, 0x4000);
	SVSubscriber_setListener(s, sv_listener, NULL);
	SVReceiver_addSubscriber(r, s);
	SVReceiver_start(r);
	if (!SVReceiver_isRunning(r)) { fprintf(stderr, "SV receiver on %s failed\n", iface); return 1; }
	printf("relay on %s: threshold %.0f A x %d samples\n", iface, threshold, need); fflush(stdout);
	signal(SIGINT, on_sig); signal(SIGTERM, on_sig);
	uint32_t last = 0;
	while (!stop) { Thread_sleep(10000); printf("relay: %u frames, %s\n", frames - last, tripped ? "TRIPPED" : "normal"); fflush(stdout); last = frames; }
	SVReceiver_stop(r);
	return 0;
}

int main(int argc, char **argv) {
	if (argc > 1 && !strcmp(argv[1], "plant")) return plant(argc, argv);
	if (argc > 1 && !strcmp(argv[1], "relay")) return relay(argc, argv);
	fprintf(stderr, "usage: sv61850 plant|relay --iface IF [...]\n");
	return 2;
}
