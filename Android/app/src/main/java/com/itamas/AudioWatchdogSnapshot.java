package com.itamas;

import java.io.IOException;
import java.util.HashMap;
import java.util.Map;

/** Observed OS flags, never an assertion that a physical speaker is acoustically silent. */
record AudioWatchdogSnapshot(boolean muted, int volume, int mode, boolean speaker, boolean pcm,
        String mediaEvidence, boolean minimumVolumePolicy, int minimumVolume, boolean requiresUnmutedCapture, boolean preservesVolume) {
    static AudioWatchdogSnapshot parse(String value) throws IOException {
        Map<String, String> fields = new HashMap<>();
        for (String item : (value == null ? "" : value).trim().split("\\s+")) {
            String[] pair = item.split("=", 2);
            if (pair.length == 2) fields.put(pair[0], pair[1]);
        }
        try {
            int volume = Integer.parseInt(fields.get("volume"));
            int mode = Integer.parseInt(fields.get("mode"));
            if (volume < 0) throw new IllegalArgumentException();
            boolean captureSafe = "minimum_nonzero_volume".equals(fields.get("output_policy"));
            boolean minimumPolicy = captureSafe || "minimum_volume".equals(fields.get("output_policy"));
            int minimum = Integer.parseInt(fields.getOrDefault("minimum_volume", "-1"));
            if (minimum < -1 || minimum > 1000) throw new IllegalArgumentException();
            String evidence = java.util.List.of("mic_muted", "virtual_hp", "pcm_event", "pcm_initialized", "pcm_capture", "pcm_route",
                    "pcm_chip", "pcm_tx_progress", "pcm_rx_signal", "pcm_tx_signal", "pcm_rx_rms", "pcm_tx_rms",
                    "pcm_failed_route", "pcm_auto_route", "pcm_alternate", "pcm_open_to_write_ms", "pcm_handset_patch", "pcm_route_observed", "pcm_capture_route",
                    "pcm_profile", "pcm_pstn_interceptable", "pcm_audio_mode", "pcm_mode_redirect", "pcm_tx_rebound", "pcm_poco_rx", "pcm_poco_mode", "pcm_tx_retry", "pcm_saved_route",
                    "pcm_down_bytes", "pcm_down_peak", "pcm_up_bytes", "pcm_up_peak", "output_policy",
                    "pcm_failure", "pcm_error_phase", "pcm_error_code", "pcm_error_class", "pcm_failure_count").stream()
                .filter(key -> fields.getOrDefault(key, "").matches("[-a-zA-Z0-9_.$]{1,64}"))
                .map(key -> key + "=" + fields.get(key)).collect(java.util.stream.Collectors.joining(" "));
            return new AudioWatchdogSnapshot(bool(fields, "muted"), volume, mode,
                    bool(fields, "speaker"), bool(fields, "pcm"), evidence, minimumPolicy, minimum, captureSafe, "preserve_volume".equals(fields.get("output_policy")));
        } catch (RuntimeException error) { throw new IOException("invalid audio snapshot", error); }
    }
    private static boolean bool(Map<String, String> fields, String key) {
        String value = fields.get(key);
        if (!"true".equals(value) && !"false".equals(value)) throw new IllegalArgumentException(key);
        return "true".equals(value);
    }
    String diagnostic() {
        return "muted=" + muted + " volume=" + volume + " mode=" + mode
                + " speaker=" + speaker + " pcm=" + pcm + " acoustic_check=unavailable " + mediaEvidence
                + (minimumVolumePolicy ? " minimum_volume=" + minimumVolume : "");
    }
    boolean targetSatisfied() {
        if (preservesVolume) return true; // User volume is not an output-policy fault.
        if (speaker) return false;
        if (pcm && mode == 2 && mediaEvidence != null
                && mediaEvidence.contains("pcm_profile=direct_pstn_redirection")
                && mediaEvidence.contains("pcm_initialized=true")) {
            return false;
        }
        boolean virtualHp = mediaEvidence != null && mediaEvidence.contains("virtual_hp=true");
        if (mediaEvidence != null && (mediaEvidence.contains("pcm_handset_patch=mic")
                || mediaEvidence.contains("pcm_handset_patch=output")
                || mediaEvidence.contains("pcm_handset_patch=both"))) return false;
        boolean pstnRedirectActive = (mode == 5 || mode == 4) && mediaEvidence != null
                && mediaEvidence.contains("pcm_mode_redirect=yes")
                && mediaEvidence.contains("pcm_initialized=true");
        boolean directTelephonyMuted = muted && mediaEvidence != null
                && mediaEvidence.contains("pcm_profile=direct_telephony_adaptive")
                && mediaEvidence.contains("pcm_initialized=true");
        return minimumVolumePolicy
                ? minimumVolume >= (requiresUnmutedCapture ? 1 : 0) && volume == minimumVolume
                    && (!requiresUnmutedCapture || !muted)
                : (virtualHp || pstnRedirectActive || directTelephonyMuted || (muted && volume <= 1) || volume == 0);
    }
}
