#!/usr/bin/env python3
"""uart_log.py <tty> <log> : record the UART (raw bytes in <log>) and, in <log minus .txt>.times.txt,
the PC's clock at the arrival of every line, in seconds since the first one. The benchmarks
print a line when they start and one when they end, so this checks the board's own timing."""
import os, sys, time
tty, log = sys.argv[1:3]; tim = (log[:-4] if log.endswith('.txt') else log) + '.times.txt'
fd = os.open(tty, os.O_RDONLY | os.O_NOCTTY); raw = open(log, 'wb', buffering=0); out = open(tim, 'w', buffering=1)
line = b''; t0 = None; at = None
while True:
    b = os.read(fd, 256)
    if not b: time.sleep(0.001); continue
    now = time.monotonic(); raw.write(b)
    for c in b:
        if not line: at = now
        if c == 10:
            if t0 is None: t0 = at
            out.write('%10.3f  %s\n' % (at - t0, line.decode('latin1').rstrip('\r'))); line = b''
        else: line += bytes([c])
