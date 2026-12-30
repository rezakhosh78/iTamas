package com.itamas;

import android.content.Context;
import android.os.Build;
import android.os.SystemClock;
import android.telecom.Call;
import android.telephony.PhoneNumberUtils;

/** A single short-lived, explicitly armed outgoing VoBLE call. No PCM or numbers on disk. */
public final class AudioCalibration {
    private static volatile AudioCalibration current;
    private static final String STORE = "verified_call_audio";
    public volatile int profile;
    final String number;
    volatile int step;
    final int[] order;
    final long deadline = SystemClock.elapsedRealtime() + 600_000;
    volatile String call;
    public volatile boolean ended, failed, heard, reverse;
    volatile int downFrames, upFrames;
    private int downTone, upTone;
    private volatile long upStart;
    volatile int challenge = 100 + java.util.concurrent.ThreadLocalRandom.current().nextInt(900);
    public volatile boolean switching = true, accepted;
    private long started;
    private boolean skip;
    public volatile boolean exhaustedTx;
    public volatile int txRequest;
    private int triedTx, pendingProfile;
    private long txDeadline;

    static int base(int id) { return id < 20 ? id : id <= 25 ? id - 19 : id - 18; }
    static int rx(int id) {
        int b = base(id);
        return b <= 6 ? (b - 1) % 3 : (b - 8) % 6 / 2;
    }
    static int tx(int id) {
        int b = base(id);
        return b <= 6 ? rx(id) : (rx(id) + 1 + (b - 8) % 2) % 3;
    }
    private static boolean screen(int id) {
        int b = base(id);
        return (b >= 4 && b <= 6) || b >= 14;
    }

    public synchronized boolean changeTx() {
        if (!heard || accepted || !active()) return false;
        skip = false;
        upFrames = upTone = 0;
        pendingProfile = 0;
        if (profile != 7) {
            for (int candidate : order) {
                if (candidate == 7 || screen(candidate) != screen(profile)
                        || (candidate >= 20) != (profile >= 20) || rx(candidate) != rx(profile)) continue;
                int rate = tx(candidate);
                if ((triedTx & (1 << rate)) != 0) continue;
                triedTx |= 1 << rate;
                pendingProfile = candidate;
                switching = true;
                txDeadline = SystemClock.elapsedRealtime() + 2500;
                txRequest = rate + 1;
                return true;
            }
        }
        exhaustedTx = true;
        switching = false;
        return true;
    }

    public synchronized void acknowledge(int reply) {
        if (!active() || pendingProfile == 0 || (reply & 127) != txRequest) return;
        if ((reply & 128) != 0) { changeTx(); return; }
        profile = pendingProfile;
        pendingProfile = 0;
        started = upStart = SystemClock.elapsedRealtime();
        upFrames = upTone = 0;
        challenge = 100 + java.util.concurrent.ThreadLocalRandom.current().nextInt(900);
        switching = false;
    }

    public synchronized void lostStream() {
        if (accepted || !active()) return;
        heard = false;
        exhaustedTx = false;
        pendingProfile = 0;
        switching = skip = true;
    }


    static int[] candidates(boolean screening) {
        int[] result = new int[37];
        int i = 0;
        for (int id : screening ? new int[]{4,1,5,6,2,3,7} : new int[]{1,4,2,3,5,6,7})
            result[i++] = id;
        for (int id = 8; id <= 37; id++) result[i++] = id;
        return result;
    }

    public synchronized void opening() {
        switching = true;
        skip = false;
        exhaustedTx = false;
        triedTx = pendingProfile = txRequest = 0;
        heard = reverse = false;
        downFrames = upFrames = downTone = upTone = 0;
        challenge = 100 + java.util.concurrent.ThreadLocalRandom.current().nextInt(900);
    }

    public synchronized void ready() {
        started = SystemClock.elapsedRealtime();
        switching = false;
    }

    public synchronized void reject() {
        if (live() && !switching && !accepted) {
            if (exhaustedTx) {
                heard = false;
                exhaustedTx = false;
            }
            skip = true;
            switching = true;
        }
    }

    public synchronized boolean needsChange() {
        if (exhaustedTx) return false;
        if (pendingProfile != 0) return SystemClock.elapsedRealtime() >= txDeadline;
        return !accepted && (skip || (!switching && (heard ? upFrames : downFrames) < 5
                && SystemClock.elapsedRealtime() - started >= (heard ? 10000 : 6500)));
    }

    public synchronized boolean advance() {
        if (accepted || !active()) return false;
        if (step + 1 >= order.length) {
            failed = true;
            switching = false;
            return false;
        }
        profile = order[++step];
        opening();
        return true;
    }

    public boolean active() { return session() == this && !ended && !failed; }


    private AudioCalibration(int[] order, String number) {
        this.order = order.clone();
        this.profile = order[0];
        this.number = number;
    }

    static synchronized AudioCalibration arm(int[] order, String number) {
        current = new AudioCalibration(order, number);
        return current;
    }

    static boolean testing(String key) {
        AudioCalibration s = session();
        return s != null && s.call != null && key.startsWith("[" + s.call + "]");
    }

    static AudioCalibration session() {
        AudioCalibration s = current;
        return s != null && SystemClock.elapsedRealtime() < s.deadline ? s : null;
    }

    static synchronized void cancel() { current = null; }

    public static synchronized void bind(String id) {
        AudioCalibration s = session();
        if (s != null && s.call == null && !s.failed && CallRepository.isOutgoing(id)
                && PhoneNumberUtils.normalizeNumber(CallRepository.number(id)).equals(s.number)) {
            s.call = id;
        }
    }

    public static AudioCalibration forCall(String id) {
        AudioCalibration s = session();
        return s != null && id.equals(s.call) && !s.ended ? s : null;
    }

    public static void end(String id) {
        AudioCalibration s = forCall(id);
        if (s != null) s.ended = true;
    }

    private static String key() {
        return Build.MODEL + "/" + Build.FINGERPRINT + "/" + Build.VERSION.INCREMENTAL;
    }

    public static int saved(Context context) {
        int value = context.getSharedPreferences(STORE, 0).getInt(key(), 0);
        return value >= 1 && value <= 37 ? value : 0;
    }

    public static void reset(Context context) {
        context.getSharedPreferences(STORE, 0).edit().remove(key()).apply();
    }

    synchronized boolean save(Context context) {
        if (switching || exhaustedTx || session() != this || failed || !heard || !reverse || downFrames < 5 || upFrames < 5) return false;
        context.getSharedPreferences(STORE, 0).edit().putInt(key(), profile).apply();
        accepted = true;
        cancel();
        return true;
    }

    public void fail() { failed = true; }

    public boolean live() {
        return session() == this && !ended && !failed && call != null
                && CallRepository.state(call) == Call.STATE_ACTIVE
                && CallRepository.isRemoteOwned(call) && CallRepository.isOnlyCall(call);
    }

    synchronized void beginReverse() {
        if (switching || downFrames < 5 || heard) return;
        started = SystemClock.elapsedRealtime();
        upStart = SystemClock.elapsedRealtime();
        triedTx = 1 << tx(profile);
        heard = true;
    }

    // Meter the original audio before adding two brief, low-level cues.
    public synchronized void frame(byte[] pcm, boolean up) {
        if (switching || exhaustedTx) return;
        if (!live() || (up && (!heard || SystemClock.elapsedRealtime() - upStart < 100))) return;
        if (up ? upFrames >= 5 : downFrames >= 5) return;
        int frames = up ? upTone : downTone;
        boolean signal = false;
        int samples = pcm.length / 2;
        for (int i = 0; i < samples; i++) {
            int value = (pcm[2*i] & 255) | (pcm[2*i+1] << 8);
            if (Math.abs(value) > 400) signal = true;
            if (frames < 20 && (frames < 8 || frames >= 12)) {
                double phase = (frames + i / (double)samples) * 0.02;
                int cue = (int)(1900 * Math.sin(2 * Math.PI * (up ? 600 : 800) * phase));
                int mixed = Math.max(-32768, Math.min(32767, value + cue));
                pcm[2*i] = (byte)mixed;
                pcm[2*i+1] = (byte)(mixed >> 8);
            }
        }
        if (up) {
            upTone++;
            if (signal && frames >= 20) upFrames++;
        } else {
            downTone++;
            if (signal && frames >= 20) downFrames++;
        }
    }
}
