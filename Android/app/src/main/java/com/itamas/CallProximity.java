package com.itamas;

import android.os.PowerManager;

/** Owned by InCallService, so screen-off/onPause cannot cancel proximity. */
final class CallProximity {
    private PowerManager.WakeLock lock;

    void update(PowerManager pm, boolean localConversation, boolean earpiece) {
        if (!localConversation || !earpiece || pm == null) {
            release();
            return;
        }
        try {
            if (lock == null) {
                if (!pm.isWakeLockLevelSupported(PowerManager.PROXIMITY_SCREEN_OFF_WAKE_LOCK)) return;
                lock = pm.newWakeLock(PowerManager.PROXIMITY_SCREEN_OFF_WAKE_LOCK, "iTamas:CallProximity");
                lock.setReferenceCounted(false);
            }
            // No timer: calls may run for hours. Release on every exit and service teardown.
            if (!lock.isHeld()) lock.acquire();
        } catch (RuntimeException unavailable) {
            release();
        }
    }

    void release() {
        if (lock == null) return;
        try {
            if (lock.isHeld()) lock.release();
        } catch (RuntimeException ignored) {
            // A vendor power service failure must not interrupt a call.
        }
    }
}
