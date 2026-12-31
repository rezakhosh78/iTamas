package com.itamas;

/** One authenticated outgoing call. Keeps energy only, never stores call samples. */
public final class LineTrial {
    public static final int WAVE_BARS = 32;
    public volatile LineTrial current;
    public volatile java.util.function.Consumer<LineTrial> change;
    public volatile long started, opened;
    public volatile boolean failed;
    private final int[] times = new int[9];
    private int size;
    public synchronized void timing(long measured, int ms) {
        if (closed || failed || opened == 0 || measured < opened || ms < 1 || ms > 5000) return;
        played = true;
        if (size < times.length) times[size++] = ms;
    }
    public synchronized int median() {
        if (size < 2) return Integer.MAX_VALUE;
        int[] values = java.util.Arrays.copyOf(times, size);
        java.util.Arrays.sort(values);
        return (values[(size - 1) / 2] + values[size / 2]) / 2;
    }
    public final int mode;
    public final boolean menu;
    public final String number;
    public volatile String call = "";
    public volatile boolean played, closed, reacted, echo;
    public volatile int rx, tx;
    public volatile int rxLevel, txLevel;
    public volatile int rxRms, txRms;
    private final int[] rxWave = new int[WAVE_BARS];
    private final int[] txWave = new int[WAVE_BARS];
    private int rxWaveIdx, txWaveIdx;
    private final Object waveLock = new Object();
    private final int[] before = new int[25], after = new int[155];
    private final byte[] key = LineSignal.tone(697, 1209, 9);
    private int count, post, echoes;
    private volatile int offset = -1;
    public LineTrial(String number, int mode, boolean menu) {
        this.number = number; this.mode = mode; this.menu = menu;
    }
    private static int normalizeLevel(int rms) {
        if (rms <= 12) return 0;
        double scaled = Math.sqrt(Math.min(rms, 6400) / 6400.0) * 100.0;
        return Math.max(2, Math.min(100, (int) Math.round(scaled)));
    }
    public void copyRxWave(int[] out) {
        synchronized (waveLock) {
            int n = Math.min(out.length, WAVE_BARS);
            int start = (rxWaveIdx - n + WAVE_BARS * 4) % WAVE_BARS;
            for (int i = 0; i < n; i++) out[i] = rxWave[(start + i) % WAVE_BARS];
        }
    }
    public void copyTxWave(int[] out) {
        synchronized (waveLock) {
            int n = Math.min(out.length, WAVE_BARS);
            int start = (txWaveIdx - n + WAVE_BARS * 4) % WAVE_BARS;
            for (int i = 0; i < n; i++) out[i] = txWave[(start + i) % WAVE_BARS];
        }
    }
    public void receive(byte[] frame) {
        if (closed) return;
        int level = LineSignal.rms(frame);
        rxRms = level;
        int norm = normalizeLevel(level);
        rxLevel = norm;
        synchronized (waveLock) {
            rxWave[rxWaveIdx] = norm;
            rxWaveIdx = (rxWaveIdx + 1) % WAVE_BARS;
        }
        if (level > 170) rx++;
        if (!menu) return;
        if (offset < 0) {
            System.arraycopy(before, 1, before, 0, 24);
            before[24] = level;
            if (++count >= 100 && played && tx > 8 && LineSignal.speech(before, 5, 25) >= 15) offset = 0;
        } else if (post < after.length) {
            if (LineSignal.echo(frame, 697) && ++echoes >= 4) echo = true;
            after[post++] = level;
            if (post == after.length) reacted = !echo && offset >= key.length && LineSignal.reaction(before, after);
        }
    }
    public byte[] send(byte[] frame) {
        if (closed) return frame;
        int level = LineSignal.rms(frame);
        txRms = level;
        int norm = normalizeLevel(level);
        txLevel = norm;
        synchronized (waveLock) {
            txWave[txWaveIdx] = norm;
            txWaveIdx = (txWaveIdx + 1) % WAVE_BARS;
        }
        if (level > 170) tx++;
        if (!menu || offset < 0 || offset >= key.length) return frame;
        byte[] replacement = new byte[frame.length];
        int n = Math.min(frame.length, key.length - offset);
        System.arraycopy(key, offset, replacement, 0, n); offset += n;
        return replacement;
    }
    public boolean eligible() { return !closed && played && rx >= 18 && tx >= 9 && (!menu || reacted); }
}
