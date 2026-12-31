package com.itamas;

import android.content.Context;
import android.content.SharedPreferences;
import android.os.Build;
import com.itamas.voble.VoBLEPCMBridgeSession;

/** Store firmware-scoped latency averages. Call IDs stay in memory only. */
public final class AutomaticCallRoute {
    private static String watchKey = "";
    private static int playbackMs, initialMode;
    private static String scoreKey = "";
    private static boolean invalidated, scored;
    static synchronized void watch(String key) {
        watchKey = key;
        playbackMs = initialMode = 0;
        invalidated = scored = false;
        scoreKey = "";
    }

    public static synchronized void receipt(String id, int ms) {
        if (id != null && !id.isEmpty() && watchKey.startsWith("[" + id + "]")
                && ms > 0 && ms <= 2000 && playbackMs == 0) playbackMs = ms;
    }

    private static int opening(String evidence) {
        for (String token : evidence.split(" ")) {
            if (token.startsWith("pcm_open_to_write_ms=")) {
                try { return Integer.parseInt(token.substring(token.indexOf('=') + 1)); }
                catch (NumberFormatException ignored) { return -1; }
            }
        }
        return -1;
    }
    private static SharedPreferences prefs;
    private static int mask;
    private AutomaticCallRoute() {}

    static synchronized void initialize(Context app) {
        if (Build.VERSION.SDK_INT < 33 || !RuntimeMode.isStandalone(app)) return;
        String firmware = Build.MANUFACTURER + "/" + Build.MODEL + "/" + Build.HARDWARE
                + "/" + Build.FINGERPRINT + "/" + Build.VERSION.INCREMENTAL;
        prefs = app.getSharedPreferences("adaptive_pstn_v1", Context.MODE_PRIVATE);
        if (!firmware.equals(prefs.getString("firmware", ""))) {
            prefs.edit().clear().putString("firmware", firmware).apply();
        }
        mask = prefs.getInt("screening", 0) & 983;
        VoBLEPCMBridgeSession.setAutomaticRoutes(mask);
    }

    private static boolean testing;
    static synchronized void testing(boolean value) { testing = value; }
    static synchronized int selected() { return prefs == null ? 0 : prefs.getInt("checked",0); }
    static synchronized int evidence() { return prefs == null ? 0 : prefs.getInt("proof",0); }
    static synchronized boolean saveTest(int mode, int proof) {
        boolean validMode = (mode >= 4 && mode <= 6)
                || (mode >= 8 && mode <= 11)
                || (mode == 7 && "samsung".equalsIgnoreCase(Build.MANUFACTURER));
        if (prefs == null || !validMode || proof < evidence()) return false;
        mask = switch (mode) {
            case 4 -> 3;
            case 6 -> 4;
            case 7 -> 16;
            case 8 -> 64;
            case 9 -> 128;
            case 10 -> 256;
            case 11 -> 512;
            default -> 0;
        };
        prefs.edit().putInt("checked", mode).putInt("proof", proof).putInt("screening", mask).apply();
        VoBLEPCMBridgeSession.setAutomaticRoutes(mask);
        return true;
    }
    // Beta(1,1) posterior for success on this firmware. Bound old evidence so
    // recent changes in carrier routing can outweigh stale observations.
    static synchronized int priority(int mode) {
        if(prefs==null)return 0;
        int ok=prefs.getInt("ok."+mode,0), bad=prefs.getInt("bad."+mode,0);
        return (ok+1)*10000/(ok+bad+2)-Math.min(1500,prefs.getInt("delay."+mode,250));
    }
    static synchronized void observe(int mode,boolean good,int ms) {
        if(prefs==null)return;
        int ok=prefs.getInt("ok."+mode,0), bad=prefs.getInt("bad."+mode,0);
        if(ok+bad>=30){ok/=2;bad/=2;}
        var e=prefs.edit().putInt("ok."+mode,ok+(good?1:0)).putInt("bad."+mode,bad+(good?0:1));
        if(good)e.putInt("delay."+mode,(3*prefs.getInt("delay."+mode,ms)+ms)/4);
        e.apply();
    }
    static synchronized void forgetTest() {
        if (prefs == null) return;
        for (int m = 4; m <= 11; m++) prefs.edit().putInt("ok." + m, 0).putInt("bad." + m, 0).putInt("delay." + m, 250).apply();
        prefs.edit().putInt("checked", 0).putInt("proof", 0).putInt("screening", 0).apply();
        mask = 0;
        VoBLEPCMBridgeSession.setAutomaticRoutes(mask);
    }

    static synchronized void learn(AudioWatchdogSnapshot sample) {
        if (testing) return;
        if (prefs == null || !sample.pcm() || sample.mediaEvidence() == null) return;
        String e = sample.mediaEvidence();
        int mode = sample.mode();
        if (mode != 4 && mode != 5) return;
        if (initialMode == 0) initialMode = mode;
        String fault = "none";
        for (String token : e.split(" ")) {
            if (token.startsWith("pcm_failed_route=")) fault = token.substring("pcm_failed_route=".length());
        }
        if (selected() != 0) {
            int expectedMode = (selected() == 6 || selected() == 8 || selected() == 10) ? 5
                    : selected() == 9 ? 4 : selected();
            if (!fault.equals("both") && !fault.matches("(in|out)" + expectedMode)) return;
            forgetTest();
        }
        if (fault.matches("(in|out)[45]")) {
            invalidated = true;
            String bad = "start." + fault;
            if (prefs.getInt(bad, 0) > 0) prefs.edit().putInt(bad, 0).apply();
            // The alternative becomes eligible only after fresh bidirectional PCM evidence.
            if (fault.endsWith(String.valueOf(mode))) return;
        } else if (fault.equals("both")) {
            invalidated = true;
            return;
        }
        boolean conflict = sample.speaker() || e.contains("pcm_handset_patch=mic")
                || e.contains("pcm_handset_patch=output") || e.contains("pcm_handset_patch=both");
        if (initialMode != mode || conflict || e.contains("pcm_tx_progress=stalled")) {
            invalidated = true;
            if (!scoreKey.isEmpty()) {
                prefs.edit().putInt(scoreKey, 0).apply();
                scoreKey = "";
            }
        }
        if (conflict || e.contains("pcm_tx_progress=stalled")) return;
        int next = mask;
        for (String token : sample.mediaEvidence().split(" ")) {
            next = switch (token) {
                case "pcm_auto_route=in4" -> sample.mode() == 4 ? mask | 1 : mask;
                case "pcm_auto_route=in5" -> sample.mode() == 5 ? mask & ~1 : mask;
                case "pcm_auto_route=out4" -> sample.mode() == 4 ? mask | 2 : mask;
                case "pcm_auto_route=out5" -> sample.mode() == 5 ? mask & ~2 : mask;
                default -> next;
            };
        }
        // Never experiment during a call. Compare only modes previously observed
        // to work for this direction, with no handset patch and real playback.
        String dir = e.contains("pcm_auto_route=in" + mode) ? "in"
                : e.contains("pcm_auto_route=out" + mode) ? "out" : "";
        int open = opening(e);
        if (!dir.isEmpty() && !invalidated && sample.muted() && e.contains("pcm_handset_patch=none_seen")
                && playbackMs > 0 && open >= 0 && open <= 3000) {
            String key = "start." + dir + mode;
            int average = prefs.getInt(key, 0);
            if (!scored) {
                int cost = open + playbackMs;
                average = average == 0 ? cost : (3 * average + cost) / 4;
                prefs.edit().putInt(key, average).apply();
                scoreKey = key;
                scored = true;
            }
            int other = prefs.getInt("start." + dir + (9 - mode), 0);
            if (other > 0 && other + 120 < average) next ^= dir.equals("in") ? 1 : 2;
        }
        if (mask == next) return;
        mask = next;
        VoBLEPCMBridgeSession.setAutomaticRoutes(mask);
        prefs.edit().putInt("screening", mask).apply();
        BridgeLog.info("automatic_call_route incoming=" + ((mask & 1) != 0 ? 4 : 5)
                + " outgoing=" + ((mask & 2) != 0 ? 4 : 5));
    }
}
