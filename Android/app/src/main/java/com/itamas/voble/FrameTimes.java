package com.itamas.voble;

// One bounded, call-local ring. The media thread never waits for a BLE reply.
final class FrameTimes {
    private final long[] sequence = new long[256], timestamp = new long[256];
    FrameTimes() { clear(); }
    synchronized void clear() { java.util.Arrays.fill(sequence, -1); }
    synchronized void record(long seq, long time) {
        int i = (int)seq & 255;
        sequence[i] = seq;
        timestamp[i] = time;
    }
    synchronized long age(long seq, long now) {
        int i = (int)seq & 255;
        long elapsed = now - timestamp[i];
        if (seq < 0 || seq > 0xffffffffL || sequence[i] != seq ||
                elapsed < 0 || elapsed > 5_000_000_000L) return -1;
        return elapsed / 1_000_000L;
    }
}
