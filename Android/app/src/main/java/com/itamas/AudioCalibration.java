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
    private volatile long upStart;
    volatile int challenge = 100 + java.util.concurrent.ThreadLocalRandom.current().nextInt(900);
    public volatile boolean switching = true, accepted;
    volatile MicComparison isolation;
    volatile boolean isolated;
    volatile int rejectedMicProfile;
    private long started, isolationStart;

    synchronized void startIsolation() {
        if (!live() || switching || heard || isolated || downFrames<5 || isolation!=null) return;
        isolationStart=SystemClock.elapsedRealtime();
        isolation=new MicComparison();
    }

    synchronized boolean canConfirmIsolation() {
        return isolation!=null && live() && !switching
                && SystemClock.elapsedRealtime()-isolationStart>=4000;
    }

    synchronized void finishIsolation(MicComparison check, boolean leaked) {
        if (check==null || check!=isolation || switching || !live()) return;
        if (leaked) {
            rejectedMicProfile=profile;
            isolation=null;
            reject();
        } else if (canConfirmIsolation()) {
            isolation=null;
            isolated=true;
            // Recheck with the additional recorder released.
            started=SystemClock.elapsedRealtime();
            downFrames=0;
        }
    }

    synchronized void interruptIsolation(MicComparison check) {
        if (check!=null && check==isolation) {
            isolation=null;
            downFrames=0;
            started=SystemClock.elapsedRealtime();
        }
    }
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
        upFrames = 0;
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
        upFrames = 0;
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
        isolation=null;
        isolated=false;
        heard = reverse = false;
        downFrames = upFrames = 0;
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

    // Slot zero retains the single verified profile from earlier builds.
    private static String slot(int i) { return i==0 ? key() : key()+"/backup/"+i; }
    public static synchronized int[] verified(Context context) {
        var prefs=context.getSharedPreferences(STORE,0);
        int[] values=new int[37];
        boolean[] seen=new boolean[38];
        int n=0;
        for(int i=0;i<37;i++){
            int v=prefs.getInt(slot(i),0);
            if(v<1 || v>37 || seen[v])continue;
            values[n++]=v; seen[v]=true;
        }
        return java.util.Arrays.copyOf(values,n);
    }

    static synchronized int selection(Context context) {
        int selected=context.getSharedPreferences(STORE,0).getInt(key()+"/manual",0);
        if(selected!=0)for(int v:verified(context))if(v==selected)return v;
        return 0;
    }

    static synchronized void select(Context context,int profile) {
        if(profile!=0 && java.util.Arrays.stream(verified(context)).noneMatch(v->v==profile))
            throw new IllegalArgumentException("Unverified audio route");
        context.getSharedPreferences(STORE,0).edit().putInt(key()+"/manual",profile).apply();
    }

    public static synchronized int[] plan(Context context) {
        int chosen=selection(context);
        return chosen==0 ? verified(context) : new int[]{chosen};
    }

    public static int saved(Context context) {
        int[] routes=plan(context);
        return routes.length==0 ? 0 : routes[0];
    }

    public static synchronized void reset(Context context) {
        var editor=context.getSharedPreferences(STORE,0).edit().remove(key()+"/manual");
        for(int i=0;i<37;i++)editor.remove(slot(i));
        editor.apply();
    }

    public static boolean armedFor(String number) {
        AudioCalibration s=session();
        return s!=null && s.call==null && !s.failed && !s.ended && number!=null
                && s.number.equals(PhoneNumberUtils.normalizeNumber(number));
    }

    private static synchronized void append(Context context,int profile){
        int[] values=verified(context);
        for(int value:values)if(profile==value)return;
        var editor=context.getSharedPreferences(STORE,0).edit();
        for(int i=0;i<values.length;i++)editor.putInt(slot(i),values[i]);
        editor.putInt(slot(values.length),profile).apply();
    }

    synchronized boolean save(Context context) { return save(context,false); }

    synchronized boolean save(Context context, boolean more) {
        if (switching || exhaustedTx || session()!=this || failed || !isolated || !heard
                || !reverse || downFrames<5 || upFrames<5 || profile<1 || profile>37
                || (!ended && !live()) || (more && (ended || step+1>=order.length)))return false;
        append(context,profile);
        if(more) {
            heard=reverse=isolated=false;
            pendingProfile=0;
            skip=switching=true;
        } else {
            accepted=true;
            cancel();
        }
        return true;
    }

    public void fail() { failed = true; }

    public boolean live() {
        return session() == this && !ended && !failed && call != null
                && CallRepository.state(call) == Call.STATE_ACTIVE
                && CallRepository.isRemoteOwned(call) && CallRepository.isOnlyCall(call);
    }

    synchronized void beginReverse() {
        if (!live() || !isolated || switching || downFrames < 5 || heard) return;
        started = SystemClock.elapsedRealtime();
        upStart = SystemClock.elapsedRealtime();
        triedTx = 1 << tx(profile);
        heard = true;
    }

    // Read-only activity gate. Only the listener can confirm intelligible speech.
    public synchronized void frame(byte[] pcm, boolean up) {
        if (switching || exhaustedTx || !live()) return;
        if (up && (!heard || SystemClock.elapsedRealtime() - upStart < 100)) return;
        if (!up && isolation!=null) { isolation.receive(pcm); return; }
        if (up ? upFrames >= 5 : downFrames >= 5) return;
        int samples = pcm.length / 2;
        int low = 32767, high = -32768, active = 0;
        for (int i = 0; i < samples; i++) {
            int value = (pcm[2*i] & 255) | (pcm[2*i+1] << 8);
            low = Math.min(low, value);
            high = Math.max(high, value);
            if (Math.abs(value) > 400) active++;
        }
        // Reject isolated clicks and constant offsets.
        if (active < Math.max(3, samples / 20) || high - low < 600) return;
        if (up) upFrames++;
        else downFrames++;
    }
}
