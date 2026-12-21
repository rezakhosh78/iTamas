package com.itamas;

import android.content.Context;
final class LocalCallAudioController {
    private final ItamasBridgeManager privilegedBridge;
    private boolean silencing;
    private String transport = PrivilegedBridgeProtocol.TRANSPORT_VOWLAN;
    private long lastSilenceDispatchAtMs;

    LocalCallAudioController(Context context) {
        privilegedBridge = ItamasBridgeManager.get(context);
    }

    /**
     * @param transport current remote audio owner; output/capture volume preference
     *                  is applied independently by the privileged coordinator.
     */
    synchronized void update(boolean shouldSilence, String transport) {
        String next = PrivilegedBridgeProtocol.TRANSPORT_VOBLE.equals(transport)
                ? PrivilegedBridgeProtocol.TRANSPORT_VOBLE
                : PrivilegedBridgeProtocol.TRANSPORT_VOWLAN;
        boolean transportChanged = !next.equals(this.transport);
        this.transport = next;
        // Re-apply when the transport swaps policies even if silence stays requested,
        // except back-to-back vowlan->voble transitions within 1s on Android 13+ where
        // both transports share the same mute/virtual-headset policy (avoids AudioService contention).
        if (shouldSilence == silencing) {
            if (!transportChanged) return;
            if (shouldSilence && android.os.Build.VERSION.SDK_INT >= 33
                    && (android.os.SystemClock.elapsedRealtime() - lastSilenceDispatchAtMs) < 1_000L) {
                return;
            }
        }
        silencing = shouldSilence;
        if (shouldSilence) {
            lastSilenceDispatchAtMs = android.os.SystemClock.elapsedRealtime();
        } else {
            lastSilenceDispatchAtMs = 0L;
        }
        privilegedBridge.setLocalOutputMuted(shouldSilence, next);

        BridgeLog.info("local_call_output_requested target_suppressed=" + shouldSilence
                + " transport=" + next
                + " policy=selected_in_privileged_coordinator"
                + " backend=privileged");
    }

    synchronized void update(boolean shouldSilence) {
        update(shouldSilence, transport);
    }

    synchronized void reassertIfSilencing() {
        if (!silencing) return;
        long now = android.os.SystemClock.elapsedRealtime();
        if (android.os.Build.VERSION.SDK_INT >= 33 && (now - lastSilenceDispatchAtMs) < 600L) return;
        lastSilenceDispatchAtMs = now;
        privilegedBridge.setLocalOutputMuted(true, transport);
    }

    synchronized void forceReassertIfSilencing() {
        if (!silencing) return;
        lastSilenceDispatchAtMs = android.os.SystemClock.elapsedRealtime();
        privilegedBridge.setLocalOutputMuted(true, transport);
    }

    void setMicMuted(boolean muted) {
        privilegedBridge.setLocalMicMuted(muted);
    }

    void sleepScreen() {
        privilegedBridge.sleepScreen();
    }

    void updateWatchdog(boolean active, String key, String transports) {
        privilegedBridge.updateAudioWatchdog(active, key, transports);
    }
}
