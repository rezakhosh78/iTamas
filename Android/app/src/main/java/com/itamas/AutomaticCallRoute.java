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
    private static int trialBit;
    static synchronized void watch(String key) {
        if (!key.isEmpty() && key.startsWith("[") && key.indexOf(']') > 1
                && watchKey.startsWith(key.substring(0, key.indexOf(']') + 1))) {
            watchKey = key;
            return;
        }
        if (key.isEmpty() && trialBit != 0 && !invalidated) {
            // A trial expires at the first full local handshake, even if opening fails.
            VoBLEPCMBridgeSession.scheduleTrial(trialBit);
            BridgeLog.info("audio_start_trial direction=" + (trialBit == 1 ? "in" : "out"));
        }
        trialBit = 0;
        watchKey = key;
        playbackMs = initialMode = 0;
        invalidated = scored = false;
        scoreKey = "";
    }

    public static synchronized void receipt(String id, int ms) {
        if (id != null && !id.isEmpty() && watchKey.startsWith("[" + id + "]")
                && ms > 0 && ms <= 5000 && playbackMs == 0) playbackMs = ms;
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

    static synchronized boolean prefersOutgoingScreening() {
        return (mask & 2) != 0;
    }

    static synchronized void initialize(Context app) {
        if (Build.VERSION.SDK_INT < 33 || !RuntimeMode.isStandalone(app)) return;
        String firmware = Build.MANUFACTURER + "/" + Build.MODEL + "/" + Build.HARDWARE
                + "/" + Build.FINGERPRINT + "/" + Build.VERSION.INCREMENTAL;
        prefs = app.getSharedPreferences("adaptive_pstn_v1", Context.MODE_PRIVATE);
        if (!firmware.equals(prefs.getString("firmware", ""))) {
            VoBLEPCMBridgeSession.clearTrials();
            trialBit = 0;
            prefs.edit().clear().putString("firmware", firmware).apply();
        }
        mask = prefs.getInt("screening", 0) & 3;
        VoBLEPCMBridgeSession.setAutomaticRoutes(mask);
    }

    static synchronized void learn(AudioWatchdogSnapshot sample) {
        if (prefs == null || !sample.pcm() || sample.mediaEvidence() == null) return;
        String e = sample.mediaEvidence();
        int mode = sample.mode();
        if (mode != 4 && mode != 5) return;
        if (initialMode == 0) initialMode = mode;
        String fault = "none";
        for (String token : e.split(" ")) {
            if (token.startsWith("pcm_failed_route=")) fault = token.substring("pcm_failed_route=".length());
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
        String dir = e.contains("pcm_auto_route=in" + mode) ? "in"
                : e.contains("pcm_auto_route=out" + mode) ? "out" : "";
        int open = opening(e);
        // A trial must beat a known route before replacing it permanently.
        if (!dir.isEmpty() && !invalidated && prefs.getInt("trial." + dir, 0) != 0
                && prefs.getInt("start." + dir + (9 - mode), 0) > 0) {
            next = mask;
        }
        if (!dir.isEmpty() && !invalidated && sample.muted() && e.contains("pcm_handset_patch=none_seen")
                && playbackMs > 0 && open >= 0 && open <= 15000) {
            int bit = dir.equals("in") ? 1 : 2;
            String key = "start." + dir + mode;
            int average = prefs.getInt(key, 0);
            int other = prefs.getInt("start." + dir + (9 - mode), 0);
            if (!scored) {
                int cost = open + playbackMs;
                average = average == 0 ? cost : (3 * average + cost) / 4;
                var update = prefs.edit().putInt(key, average);
                // Only explore when the bridge itself was slow. A delayed Bluetooth
                // frame alone should never trigger a change of Android audio mode.
                String tried = "trial." + dir;
                if (open >= 800 && other == 0 && e.contains("pcm_alternate=yes")
                        && prefs.getInt(tried, 0) == 0) {
                    trialBit = bit;
                    update.putInt(tried, 1);
                }
                update.apply();
                scoreKey = key;
                scored = true;
                BridgeLog.info("audio_start_learning route=" + dir + mode + " open_ms=" + open
                        + " playback_ms=" + playbackMs + " average_ms=" + average);
            }
            int current = mode == 4 ? mask | bit : mask & ~bit;
            if (other == 0 || average + 120 < other) next = current;
            else if (other + 120 < average) next = current ^ bit;
            else next = mask;
        }
        if (mask == next) return;
        mask = next;
        VoBLEPCMBridgeSession.setAutomaticRoutes(mask);
        prefs.edit().putInt("screening", mask).apply();
        BridgeLog.info("automatic_call_route incoming=" + ((mask & 1) != 0 ? 4 : 5)
                + " outgoing=" + ((mask & 2) != 0 ? 4 : 5));
    }
}
