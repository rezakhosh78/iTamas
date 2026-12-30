package com.itamas.bridge;

/** Call-local counters only. No PCM retained. */
final class CallSignal {
    private int frames;
    private long energy;
    private int samples;
    int accept(byte[] pcm, int count) {
        int n = count / 2;
        if (n == 0) return 0;
        int peak = 0;
        long sum = 0, squares = 0;
        for (int i = 0; i + 1 < count; i += 2) {
            int v = (short)((pcm[i] & 255) | (pcm[i+1] << 8));
            sum += v;
            peak = Math.max(peak, Math.abs(v));
            squares += (long)v * v;
        }
        long ac = Math.max(0, squares - sum * sum / n);
        if (ac >= 256L * n) frames++;
        energy += ac;
        samples += n;
        return peak;
    }
    void reset() { samples = frames = 0; energy = 0; }
    int rms() { return samples == 0 ? 0 : (int)Math.sqrt((double)energy/samples); }
    boolean active() { return frames >= 2 && rms() >= 8; }

    // Hardware-side evidence only. A hidden sink or a quiet caller alone is not a failure.
    static final class TxHealth {
        private int dropped, stopped, lostRoute;
        private boolean telephonySeen;
        boolean incomplete(boolean complete) {
            dropped=complete ? 0 : dropped+1;
            return dropped>=3;
        }
        boolean broken(boolean speech, boolean playing, boolean stalled, int route) {
            if(route==1)telephonySeen=true;
            stopped=speech && !playing ? stopped+1 : 0;
            lostRoute=speech && telephonySeen && route==0 ? lostRoute+1 : 0;
            return speech && (stalled || stopped>=2 || lostRoute>=2);
        }
    }

    static final class Progress {
        private long previous = -1;
        private int stalls;
        private boolean seen;
        String sample(long head, boolean written, boolean signal) {
            long last = previous;
            previous = head;
            if (head < 0 || last < 0 || !written) { stalls = 0; return "unknown"; }
            long delta = (head-last) & 0xffffffffL;
            if (delta > 0 && delta < 0x80000000L) {
                seen = true;
                stalls = 0;
                return "advancing";
            }
            if (seen && signal && head == last) {
                if (++stalls >= 2) return "stalled";
            } else stalls = 0;
            return "unknown";
        }
    }
}
