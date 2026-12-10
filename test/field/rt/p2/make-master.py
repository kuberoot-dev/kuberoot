#!/usr/bin/env python3
"""Derives P2's measuring EtherCAT master from SOEM's samples/ec_sample.c.

  make-master.py <ec_sample.c> <ecat_master.c>

The sample's cyclic thread, bring-up and slave check stay as SOEM wrote
them. Added: per cycle, the wake-up lateness of the cyclic thread and the
working counter against the expected one (cycles, WKC errors, longest run
of them, cycles woken more than a quarter cycle late, worst wake-up), a
duration in seconds (third argument) instead of the sample's 100 s, and a
JSON line at the end. The per-cycle console line is dropped.
"""
import sys
s = open(sys.argv[1]).read()
def sub(old, new):
    global s
    assert old in s, old
    s = s.replace(old, new, 1)
sub('static int64_t cycletime = 1000000;',
    'static int64_t cycletime = 1000000;\nstatic int duration_s = 100;\n'
    'static volatile uint64_t m_cycles, m_wkcerr, m_run, m_longest, m_late, m_worst_ns;\n')
sub('      osal_monotonic_sleep(&ts);\n      if (dorun > 0)\n      {\n         cycle++;\n         wkc = ecx_receive_processdata(&ctx, EC_TIMEOUTRET);\n         if (wkc != expectedWKC)\n            dowkccheck++;\n         else\n            dowkccheck = 0;\n',
    '      osal_monotonic_sleep(&ts);\n      ec_timet now; osal_get_monotonic_time(&now);\n'
    '      int64_t lat = (int64_t)(now.tv_sec - ts.tv_sec) * NSEC_PER_SEC + (now.tv_nsec - ts.tv_nsec);\n'
    '      if (dorun > 0)\n      {\n         cycle++;\n         wkc = ecx_receive_processdata(&ctx, EC_TIMEOUTRET);\n'
    '         if (inOP) { m_cycles++; if (lat > 0 && (uint64_t)lat > m_worst_ns) m_worst_ns = lat; if (lat > cycletime / 4) m_late++;\n'
    '            if (wkc != expectedWKC) { m_wkcerr++; if (++m_run > m_longest) m_longest = m_run; } else m_run = 0; }\n'
    '         if (wkc != expectedWKC)\n            dowkccheck++;\n         else\n            dowkccheck = 0;\n')
sub('            for (int i = 0; i < 5000; i++)\n            {\n               printf("Processdata cycle',
    '            m_cycles = m_wkcerr = m_run = m_longest = m_late = m_worst_ns = 0;\n'
    '            for (int i = 0; i < duration_s * 50; i++)\n            {\n               if (0) printf("Processdata cycle')
sub('               printf("\\r");\n               fflush(stdout);', '               if (0) printf("\\r");')
sub('            printf("\\n");\n            dorun = 0;',
    '            printf("{\\"slaves\\":%d,\\"cycle_us\\":%d,\\"cycles\\":%llu,\\"wkc_errors\\":%llu,\\"longest_wkc_error_run\\":%llu,'
    '\\"late_wakeups\\":%llu,\\"worst_wake_us\\":%.1f}\\n", ctx.slavecount, (int)(cycletime / 1000), (unsigned long long)m_cycles,'
    ' (unsigned long long)m_wkcerr, (unsigned long long)m_longest, (unsigned long long)m_late, m_worst_ns / 1000.0);\n'
    '            fflush(stdout);\n            dorun = 0;')
sub('   if (argc > 2)\n      cycletime = atoi(argv[2]) * 1000;',
    '   if (argc > 2)\n      cycletime = atoi(argv[2]) * 1000;\n   if (argc > 3)\n      duration_s = atoi(argv[3]);')
open(sys.argv[2], 'w').write(s)
