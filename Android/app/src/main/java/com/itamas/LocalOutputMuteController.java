package com.itamas;

import java.io.IOException;

/** One remote-call mute cycle; the backend runs with iTamas shell/root identity. */
final class LocalOutputMuteController {
    enum Strategy { MUTE, MINIMUM_VOLUME, MINIMUM_NONZERO_VOLUME, PRESERVE_VOLUME }
    static Strategy configuredStrategy(String selection, String manufacturer, String model) {
        if ("preserve".equals(selection)) return Strategy.PRESERVE_VOLUME;
        if ("minimum".equals(selection)) return Strategy.MINIMUM_NONZERO_VOLUME;
        if ("mute".equals(selection)) return Strategy.MUTE;
        // Issue #26 reports Pixel 6 specifically. Do not infer other HALs from
        // chipset/vendor alone or detect coupling from a moment of silent PCM.
        if ("google".equalsIgnoreCase(manufacturer) && "pixel 6".equalsIgnoreCase(model))
            return Strategy.PRESERVE_VOLUME;
        return strategyForManufacturer(manufacturer);
    }
    static Strategy wireStrategy(String policy) throws IOException {
        if ("preserve_volume".equals(policy)) return Strategy.PRESERVE_VOLUME;
        if ("minimum_nonzero_volume".equals(policy)) return Strategy.MINIMUM_NONZERO_VOLUME;
        if ("minimum_volume".equals(policy)) return Strategy.MINIMUM_VOLUME;
        if ("mute".equals(policy)) return Strategy.MUTE;
        throw new IOException("unsupported audio volume policy");
    }
    static Strategy strategyForManufacturer(String manufacturer) {
        // Default to full local mute (paired with MODE_CALL_REDIRECT PSTN redirection).
        return Strategy.MUTE;
    }

    /** Legacy reduction policy. User/device capture preference is resolved separately. */
    static Strategy vobleStrategy() {
        return strategyForManufacturer(android.os.Build.MANUFACTURER);
    }

    static Strategy vowlanStrategy() {
        return strategyForManufacturer(android.os.Build.MANUFACTURER);
    }
    interface Backend {
        boolean isMuted() throws Exception;
        int volume() throws Exception;
        void setMuted(boolean muted) throws Exception;
        void setVolume(int volume) throws Exception;
        default int minimumVolume() throws Exception { throw new IOException("minimum volume unsupported"); }
        default int maxVolume() throws Exception { return 7; }
        default void setSpeakerphoneOff() throws Exception {}
        default void restoreSpeakerphone() throws Exception {}
        default String enableVirtualHeadphone() throws Exception { return "unused"; }
        default void disableVirtualHeadphone() throws Exception {}
        default void prepareOutputMute(boolean originalMuted) throws Exception {}
        default void applyOutputMute() throws Exception {}
        default void restoreOutputMute() throws Exception {}
        default boolean isOutputPolicyApplied() { return false; }
    }

    private final Backend backend;
    private final Strategy strategy;
    private boolean started;
    private boolean previousMuted;
    private int previousVolume;
    private volatile boolean verifiedMuted;
    private volatile boolean verifiedMinimum;
    private volatile int targetMinimum = -1;

    LocalOutputMuteController(Backend backend) { this(backend, Strategy.MUTE); }
    LocalOutputMuteController(Backend backend, Strategy strategy) {
        this.backend = backend; this.strategy = strategy;
    }
    boolean isVerifiedMuted() { return verifiedMuted; }
    boolean isVerifiedMinimum() { return verifiedMinimum; }
    boolean usesMinimumVolume() { return strategy == Strategy.MINIMUM_VOLUME || strategy == Strategy.MINIMUM_NONZERO_VOLUME; }
    /** Exposes the exact OS boundary this controller owns (tests and diagnostics). */
    Backend backend() { return backend; }
    private boolean requiresUnmutedCapture() { return strategy == Strategy.MINIMUM_NONZERO_VOLUME; }
    static String policyName(Strategy strategy) {
        return switch (strategy) {
            case PRESERVE_VOLUME -> "preserve_volume";
            case MUTE -> "mute";
            case MINIMUM_VOLUME -> "minimum_volume";
            case MINIMUM_NONZERO_VOLUME -> "minimum_nonzero_volume";
        };
    }
    String policyName() { return policyName(strategy); }
    int targetMinimumVolume() { return targetMinimum; }
    String setMuted(boolean muted) throws Exception {
        if (strategy == Strategy.PRESERVE_VOLUME) {
            started = muted;
            // Neither the initial request, watchdog nor hangup owns the user's
            // volume/mute in this mode. Manual adjustments must survive all three.
            return "local_output_preserve_volume local_output_suppressed=false independent_output_control=false";
        }
        if (!muted) return restore();
        boolean alreadySuppressed = started && verifiedMuted;
        if (!started) {
            // Finish all reads before marking the snapshot usable or changing system audio.
            boolean originalMuted = backend.isMuted();
            int originalVolume = backend.volume();
            if (usesMinimumVolume()) {
                int minimum = backend.minimumVolume();
                if (minimum < 0 || minimum > 1000) throw new IOException("invalid call minimum volume");
                targetMinimum = requiresUnmutedCapture() ? Math.max(1, minimum) : minimum;
            } else { backend.prepareOutputMute(originalMuted); }
            previousMuted = originalMuted;
            previousVolume = originalVolume;
            started = true;
        }
        try {
            if (usesMinimumVolume()) {
                try { backend.setSpeakerphoneOff(); } catch (Exception ignored) { }
                verifiedMinimum = false;
                // Lowest NONZERO unmuted stream fallback for capture-coupled HALs.
                backend.setVolume(targetMinimum);
                if (requiresUnmutedCapture()) {
                    if (backend.isMuted()) backend.setMuted(false);
                } else if (previousMuted && !backend.isMuted()) backend.setMuted(true);
                if (backend.volume() != targetMinimum || (requiresUnmutedCapture()
                        ? backend.isMuted() : previousMuted && !backend.isMuted()))
                    throw new IOException("System not accepting minimum call volume");
                verifiedMinimum = true;
                return "local_output_" + policyName() + " minimum_volume=" + targetMinimum
                    + (requiresUnmutedCapture() ? " capture_stream_unmuted=true" : "")
                    + " volume_verified=true acoustic_check=unavailable";
            }
            // Complete silence: route cellular downlink away from built-in speaker & earpiece
            // via virtual wired headphone (iTell method) and zero OUT_EARPIECE + OUT_SPEAKER indices.
            // When virtual_hp=ok, keep STREAM_VOICE_CALL unmuted at level 1 on the unconnected
            // virtual headphone sink so capture-coupled MediaTek HALs deliver full VOICE_DOWNLINK.
            // Snapshot is complete. Suppress built-in sinks before any slow route IPC.
            // Avoid selecting the earpiece as an intermediate communication device.
            try { backend.applyOutputMute(); } catch (Exception ignored) { }
            String virtualHp = "unused";
            try { virtualHp = backend.enableVirtualHeadphone(); } catch (Exception ignored) { virtualHp = "err"; }
            boolean virtualOk = virtualHp != null && virtualHp.startsWith("ok");
            boolean pstnDeferred = "deferred_until_redirect".equals(virtualHp);
            boolean pstnRedirectFast = "skipped_pstn_redirect".equals(virtualHp) || pstnDeferred;
            if (!virtualOk && !pstnRedirectFast) {
                try { backend.setSpeakerphoneOff(); } catch (Exception ignored) { }
            }
            if (virtualOk || ("skipped_pstn_redirect".equals(virtualHp) && android.os.Build.VERSION.SDK_INT >= 33)) {
                // Keep STREAM_VOICE_CALL unmuted at level >= 2 so MediaTek & Qualcomm
                // VOICE_DOWNLINK capture stays at full volume while per-device OUT_EARPIECE /
                // OUT_SPEAKER / OUT_SPEAKER_SAFE indices remain zeroed (and MODE_CALL_REDIRECT
                // hardware-decouples built-in earpiece/speaker + mic).
                try {
                    int minVol = 1;
                    int maxVol = 7;
                    try { minVol = Math.max(1, backend.minimumVolume()); } catch (Exception ignored) { }
                    try { maxVol = Math.max(minVol, backend.maxVolume()); } catch (Exception ignored) { }
                    int captureVol = Math.min(maxVol, Math.max(2, minVol));
                    // Do not reopen an already zeroed built-in sink on a route recheck.
                    if (!alreadySuppressed || virtualOk || !backend.isOutputPolicyApplied()) {
                        if (backend.volume() != captureVol) backend.setVolume(captureVol);
                    }
                    if (backend.isMuted()) backend.setMuted(false);
                } catch (Exception ignored) { }
                try { backend.applyOutputMute(); } catch (Exception ignored) { }
            } else if (android.os.Build.VERSION.SDK_INT >= 33) {
                // On Android 13+ with MODE_CALL_REDIRECT (especially MediaTek HALs), muting or
                // zeroing global STREAM_VOICE_CALL zeroes VOICE_DOWNLINK capture for 3+ seconds!
                // In Stage 1 (deferred_until_redirect during STATE_RINGING), avoid raising or unmuting
                // global STREAM_VOICE_CALL; immediately silence built-in earpiece/speaker per-device
                // so the first 300-500ms of STATE_ACTIVE never leaks through the local earpiece.
                if (!pstnDeferred) {
                    try {
                        if (backend.isMuted()) backend.setMuted(false);
                    } catch (Exception ignored) { }
                    try { backend.applyOutputMute(); } catch (Exception ignored) { }
                }
            } else {
                // Legacy Android 10-12 fallback when virtual headphone is unsupported.
                try { backend.setVolume(0); } catch (Exception ignored) { }
                try { backend.setMuted(true); } catch (Exception ignored) { }
                try { backend.applyOutputMute(); } catch (Exception ignored) { }
            }
            boolean streamMuted = false;
            try { streamMuted = backend.isMuted(); } catch (Exception ignored) { }
            int currentVol = -1;
            try { currentVol = backend.volume(); } catch (Exception ignored) { }
            boolean policyApplied = backend.isOutputPolicyApplied();
            verifiedMuted = streamMuted || currentVol == 0 || policyApplied || virtualOk;
            if (!verifiedMuted) {
                // Even if the ROM clamps min volume to 1 and ignores stream mute, keep it at minimum
                // instead of throwing and rolling back to loud volume.
                verifiedMinimum = currentVol >= 0;
                return "local_output_mute_clamped volume=" + currentVol
                        + " stream_muted=false policy_zero=false virtual_hp=" + virtualHp
                        + " acoustic_check=unavailable";
            }
            return "local_output_muted previous_muted=" + previousMuted
                    + " stream_muted=" + streamMuted
                    + " volume=" + currentVol
                    + " policy_zero=" + policyApplied
                    + " virtual_hp=" + virtualHp
                    + " framework_verified=true acoustic_check=unavailable";
        } catch (Exception failure) {
            verifiedMuted = false;
            verifiedMinimum = false;
            try { restore(); }
            catch (Exception restoreFailure) { failure.addSuppressed(restoreFailure); }
            throw failure;
        }
    }

    /** Drops this controller's snapshot when another policy now owns the same stream. */
    void suspend() {
        started = false;
        verifiedMuted = false;
        verifiedMinimum = false;
        targetMinimum = -1;
    }

    private String restore() throws Exception {
        if (!started) return "local_output_unchanged";
        verifiedMuted = false;
        verifiedMinimum = false;
        Exception policyFailure = null;
        try { backend.disableVirtualHeadphone(); } catch (Exception ignored) { }
        try { backend.restoreSpeakerphone(); } catch (Exception ignored) { }
        try { if (!usesMinimumVolume()) backend.restoreOutputMute(); }
        catch (Exception error) { policyFailure = error; }
        // Keep the snapshot until EVERY restoration check succeeds so disconnect/destroy can retry.
        // A positive volume write may unmute the stream: restore its mute bit LAST.
        try {
            if (backend.volume() != previousVolume) backend.setVolume(previousVolume);
        } catch (Exception error) {
            if (policyFailure == null) policyFailure = error;
            else policyFailure.addSuppressed(error);
        }
        try {
            if (backend.isMuted() != previousMuted) backend.setMuted(previousMuted);
        } catch (Exception error) {
            if (policyFailure == null) policyFailure = error;
            else policyFailure.addSuppressed(error);
        }
        if (backend.isMuted() != previousMuted || backend.volume() != previousVolume) {
            throw new IOException("Local call sound state recovery did not pass check");
        }
        if (policyFailure != null) throw policyFailure;
        boolean restoredMuted = previousMuted;
        started = false;
        verifiedMuted = false;
        targetMinimum = -1;
        return "local_output_restored previous_muted=" + restoredMuted + " verified=true";
    }
}
