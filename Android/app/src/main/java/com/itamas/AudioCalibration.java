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
    public final boolean reinforced;
    public static final int MUTE_COUNT=3;
    public volatile int muteMethod, muteAttempt;
    private final int[] initialMute=new int[74];
    public volatile boolean unavailable;
    public static int savedMute(Context context,int id) {
        return context.getSharedPreferences(STORE,0).getInt(key()+"/mute/"+id,0);
    }
    public volatile int profile;
    static boolean deviceDefault(Context context) {
        return context.getSharedPreferences(STORE,0).getInt(key()+"/default-guard",1)==1;
    }
    public static boolean reinforced(Context context,int id) {
        return context.getSharedPreferences(STORE,0).getInt(key()+"/guard/"+id,0)==1;
    }
    static synchronized AudioCalibration armForDevice(Context context,int[] order,String number,boolean strong) {
        context.getSharedPreferences(STORE,0).edit().putInt(key()+"/default-guard",strong?1:0).apply();
        AudioCalibration trial=new AudioCalibration(order,number,strong);
        // Never propagate volume-zero across profiles: some HALs also zero
        // modem capture. Only reuse the exact setting approved for this profile.
        for(int id:verified(context)) trial.initialMute[id]=savedMute(context,id);
        trial.muteMethod=trial.initialMute[trial.profile];
        return current=trial;
    }
    final String number;
    volatile int step;
    final int[] order;
    final long deadline = SystemClock.elapsedRealtime() + 600_000;
    volatile String call;
    public volatile boolean ended, failed, heard, reverse;
    private boolean quiet;
    volatile int downFrames, upFrames;
    private volatile long upStart;
    public volatile boolean switching = true, accepted;
    private volatile long lastRx,lastTx;
    private int zeroSamples;
    public volatile boolean digitalSilence;
    private volatile int rxLevel,txLevel;
    int level(boolean up){
        long age=SystemClock.elapsedRealtime()-(up?lastTx:lastRx);
        return age>=450?0:(int)((up?txLevel:rxLevel)*(450-age)/450);
    }

    private boolean skip;
    private boolean retry;
    // IDs 38..73 mirror the original matrix with stereo RX, skipping direct profile 7.
    static int mono(int id) { return id<=37 ? id : id<=43 ? id-37 : id-36; }
    static boolean explicit(int id) { return mono(id)>=20; }
    static int base(int id) { id=mono(id); return id < 20 ? id : id <= 25 ? id - 19 : id - 18; }
    static int rx(int id) {
        int b = base(id);
        return b <= 6 ? (b - 1) % 3 : (b - 8) % 6 / 2;
    }
    static int tx(int id) {
        int b = base(id);
        return b <= 6 ? rx(id) : (rx(id) + 1 + (b - 8) % 2) % 3;
    }
    // Randomize within priority tiers. Never exclude an unfamiliar chipset.
    static int[] testPlan(boolean screening,String device,java.util.Random rng) {
        String d=device.toLowerCase(java.util.Locale.ROOT);
        int[] first;
        if(d.contains("dm-b50104") || d.contains("daria")) first=new int[]{1,11,12,2};
        else if(screening) first=new int[]{4,5,6,15,16};
        else if(d.contains("samsung") || d.contains("exynos") || d.contains("s5e")) first=new int[]{1,2,4,5,7};
        else if(d.contains("mediatek") || d.contains("mtk") || d.matches(".*mt[0-9]{4}.*")) first=new int[]{1,2,8,11,12};
        else if(d.contains("qcom") || d.contains("snapdragon") || d.contains("qualcomm") || d.contains("xiaomi")) first=new int[]{2,3,5,11,21};
        else if(d.contains("tensor") || d.contains("google") || d.contains("pixel")) first=new int[]{2,3,5,6,22};
        else if(d.contains("kirin") || d.contains("huawei") || d.contains("unisoc") || d.contains("ums")) first=new int[]{1,2,4,7,20};
        else first=new int[]{1,2,3,4,5,6,7};
        java.util.ArrayList<Integer> top=new java.util.ArrayList<>(),rest=new java.util.ArrayList<>();
        for(int id:first)top.add(id);
        for(int id=1;id<=37;id++)if(!top.contains(id))rest.add(id);
        java.util.Collections.shuffle(top,rng);
        java.util.Collections.shuffle(rest,rng);
        top.addAll(rest);
        return top.stream().mapToInt(Integer::intValue).toArray();
    }

    public synchronized void lostStream() {
        if(!active() || accepted || skip || retry)return;
        unavailable=true;
        switching=false;
        upFrames=downFrames=0;
    }

    synchronized void retryCurrent(){
        if(!unavailable || !live() || switching)return;
        retry=switching=true;
    }

    public synchronized void opening() {
        muteAttempt=0;
        muteMethod=initialMute[profile];
        unavailable=retry=false;
        switching = true;
        skip = false;
        heard = reverse = quiet = false;
        downFrames = upFrames = 0;
    }

    public synchronized void ready() {
        unavailable=false;
        zeroSamples=0;digitalSilence=false;
        rxLevel=txLevel=0;
        upStart = SystemClock.elapsedRealtime();
        switching = false;
    }

    public synchronized void reject() {
        if (live() && !switching && !accepted) {
            skip = true;
            switching = true;
        }
    }

    public synchronized boolean needsChange() {
        return !accepted && (skip || retry);
    }

    synchronized boolean hasNext() { return step+1<order.length; }

    public synchronized boolean advance() {
        if (accepted || !active()) return false;
        if(retry){
            retry=unavailable=false;
            switching=true;
            return true;
        }
        if (reverse && muteAttempt+1<MUTE_COUNT) {
            muteAttempt++;
            muteMethod=(initialMute[profile]+muteAttempt)%MUTE_COUNT;
            downFrames=upFrames=0;
            skip=unavailable=false;
            switching=true;
            return true;
        }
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


    private AudioCalibration(int[] order, String number, boolean strong) {
        this.reinforced=strong;
        this.order = order.clone();
        this.profile = order[0];
        this.number = number;
    }

    static synchronized AudioCalibration arm(int[] order, String number) {
        current = new AudioCalibration(order, number,false);
        return current;
    }

    static boolean testing(String key) {
        AudioCalibration s = session();
        return s != null && s.call != null && key.startsWith("[" + s.call + "]");
    }

    static AudioCalibration session() {
        AudioCalibration s = current;
        return s != null && (SystemClock.elapsedRealtime() < s.deadline || (s.call!=null && !s.ended && !s.failed)) ? s : null;
    }

    static synchronized void cancel() { current = null; }

    synchronized void stopKeepingVerified() {
        synchronized(AudioCalibration.class) {
            if(current!=this)return;
            switching=true;
            current=null;
        }
    }

    public static synchronized void bind(String id) {
        AudioCalibration s = session();
        if (s != null && s.call == null && !s.failed && CallRepository.isOutgoing(id)
                && matchesNumber(s.number,CallRepository.number(id))) {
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
        return "quiet-v1/" + Build.MODEL + "/" + Build.FINGERPRINT + "/" + Build.VERSION.INCREMENTAL;
    }

    // Only three-stage approvals can be used. Older slots remain outside this plan.
    private static String slot(int i) { return i==0 ? key() : key()+"/backup/"+i; }
    public static synchronized int[] verified(Context context) {
        var prefs=context.getSharedPreferences(STORE,0);
        int[] values=new int[73];
        boolean[] seen=new boolean[74];
        int n=0;
        for(int i=0;i<73;i++){
            int v=prefs.getInt(slot(i),0);
            if(v<1 || v>73 || seen[v] || savedMute(context,v)<0 || savedMute(context,v)>=MUTE_COUNT)continue;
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
        for(int i=0;i<73;i++)editor.remove(slot(i)).remove(key()+"/guard/"+(i+1)).remove(key()+"/mute/"+(i+1));
        editor.apply();
    }

    private static String canonical(String raw){
        String n=raw==null?"":PhoneNumberUtils.normalizeNumber(raw);
        if(n.matches("(?:[+]98|0098|98)9[0-9]{9}"))return "0"+n.substring(n.length()-10);
        return n;
    }
    static boolean matchesNumber(String expected,String actual){
        return expected!=null && !expected.isEmpty() && canonical(expected).equals(canonical(actual));
    }
    public static boolean armedFor(String number) {
        AudioCalibration s=session();
        return s!=null && s.call==null && !s.failed && !s.ended && number!=null
                && matchesNumber(s.number,number);
    }

    private static synchronized void append(Context context,int profile,boolean strong,int method){
        int[] values=verified(context);
        var editor=context.getSharedPreferences(STORE,0).edit().putInt(key()+"/guard/"+profile,strong?1:0).putInt(key()+"/mute/"+profile,method);
        for(int value:values)if(profile==value){editor.apply();return;}
        for(int i=0;i<values.length;i++)editor.putInt(slot(i),values[i]);
        for(int i=values.length+1;i<73;i++)editor.remove(slot(i));
        editor.putInt(slot(values.length),profile).apply();
    }

    synchronized boolean confirmSend() {
        if (!live() || switching || unavailable || !heard || upFrames<5) return false;
        // A quiet handset only counts if speech still flows in the isolation step.
        downFrames=upFrames=rxLevel=txLevel=0;
        reverse=true;
        return true;
    }

    synchronized boolean confirmQuiet(Context context) {
        if (!reverse || !live() || switching) return false;
        quiet=true;
        try { return save(context,hasNext()); }
        finally { quiet=false; }
    }

    synchronized void reportLeak(Context context) {
        if (!reverse || switching || !live()) return;
        // A previously approved route must not be restored after a leak report.
        synchronized(AudioCalibration.class) {
            var prefs=context.getSharedPreferences(STORE,0);
            var editor=prefs.edit();
            for(int i=0;i<73;i++) if(prefs.getInt(slot(i),0)==profile) editor.remove(slot(i));
            editor.remove(key()+"/guard/"+profile).remove(key()+"/mute/"+profile);
            if(prefs.getInt(key()+"/manual",0)==profile) editor.remove(key()+"/manual");
            editor.apply();
        }
        quiet=false;
        reject();
    }

    synchronized boolean save(Context context) { return save(context,false); }

    synchronized boolean save(Context context, boolean more) {
        if (switching || unavailable || session()!=this || failed || !heard
                || !quiet || !reverse || downFrames<5 || upFrames<5 || profile<1 || profile>73
                || (!ended && !live()) || (more && (ended || !hasNext())))return false;
        append(context,profile,reinforced,muteMethod);
        if(more) {
            heard=reverse=quiet=false;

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
        if (!live() || switching || unavailable || digitalSilence || downFrames < 5 || heard) return;

        upStart = SystemClock.elapsedRealtime();

        upFrames=0;
        heard = true;
    }

    // Read-only activity gate. Only the listener can confirm intelligible speech.
    public synchronized void frame(byte[] pcm, boolean up) {
        if (switching || unavailable || !live()) return;

        int samples = pcm.length / 2;
        int low = 32767, high = -32768, active = 0;
        for (int i = 0; i < samples; i++) {
            int value = (pcm[2*i] & 255) | (pcm[2*i+1] << 8);
            low = Math.min(low, value);
            high = Math.max(high, value);
            if (Math.abs(value) > 400) active++;
        }
        if(!up && samples>0){
            if(high==0 && low==0)zeroSamples=Math.min(24000,zeroSamples+samples);
            else zeroSamples=0;
            digitalSilence=zeroSamples>=24000;
        }
        // Reject isolated clicks and constant offsets.
        if (active < Math.max(3, samples / 20) || high - low < 600) return;
        int peak=Math.max(Math.abs(low),Math.abs(high));
        int level=Math.min(100,(int)(100*Math.sqrt(peak/32768.0)));
        if(up){lastTx=SystemClock.elapsedRealtime();txLevel=level;}
        else{lastRx=SystemClock.elapsedRealtime();rxLevel=level;}
        if (up && (!heard || SystemClock.elapsedRealtime()-upStart<100)) return;
        if (up ? upFrames >= 5 : downFrames >= 5) return;
        if (up) upFrames++;
        else downFrames++;
    }
}
