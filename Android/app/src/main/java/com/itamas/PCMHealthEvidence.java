package com.itamas;

/** Whitelisted, non-audio evidence from the privileged helper for local TXT diagnostics. */
final class PCMHealthEvidence {
    private static final java.util.regex.Pattern FIELD = java.util.regex.Pattern.compile(
        "\"(event|result|chip|rx_signal|tx_signal|rx_rms|tx_rms|tx_progress|call_direction|alternate_supported|open_to_write_ms|error_phase|error_code|error_class|downlink_bytes|downlink_peak|uplink_bytes|uplink_peak|capability_query|tx_route|rx_route|tx_format|route_kind|capture_route|capture_silenced|profile|pstn_interceptable|audio_mode|mode_redirect|legacy_diag)\"\\s*:\\s*(?:\"([A-Za-z0-9_.,:;/$=-]{1,180})\"|(-?\\d{1,18}))");
    private static final java.util.Set<String> EVENTS = java.util.Set.of("first_pcm_write", "handset_fault", "handset_patch", "bridge_listening", "bridge_error", "audio_initializing", "audio_initialized",
        "poco_rx_retry", "poco_mode_retry", "universal_tx_retry", "route_persisted", "persistent_route_loaded", "direct_telephony_silent_reset", "client_ready", "pcm_stats", "voice_tx_route_verified", "voice_tx_route_unverified",
        "session_error", "uplink_error", "downlink_error", "client_closed", "audio_capabilities", "voice_tx_route_observed", "capture_route_observed", "audio_profile", "direct_audio_fallback", "pstn_probe", "incoming_tx_rebound", "legacy_audio_probe", "legacy_capture_selected", "legacy_capture_exhausted");
    private boolean alternateSupported;
    private long openToWriteMs = -1;
    private String direction = "unknown";
    private String failedRoute = "none";
    private int advancingSamples;
    private String chip = "unknown", rxSignal = "unknown", txSignal = "unknown", txProgress = "unknown";
    private long rxRms, txRms, lastRx = -1, lastTx = -1;
    private void resetSignals() {
        rxSignal = txSignal = txProgress = "unknown";
        rxRms = txRms = 0;
        lastRx = lastTx = -1;
        advancingSamples = 0;
        learned = "pending";
    }
    private String learned = "pending";
    private String handsetPatch = "unknown";
    private String event = "waiting";
    private boolean initialized, routeVerified;
    private long downBytes, downPeak, upBytes, upPeak;
    private String failureEvent = "none", failurePhase = "unknown", failureCode = "unknown", failureClass = "unknown";
    private String directFallbackClass = "none";
    private String directFallbackPhase = "unknown", directFallbackCode = "unknown";
    private int failures;
    private String capabilityQuery = "unknown", txRoute = "unknown", rxRoute = "unknown", txFormat = "unknown";
    private String observedRoute = "unknown";
    private String captureRoute = "unknown", captureSilenced = "unknown", profile = "unknown";
    private String pocoRx = "none", pocoMode = "none", universalTx = "none", savedRoute = "default";
    private String pstnInterceptable = "unknown", modeRedirect = "unknown", audioMode = "unknown", txRebound = "none";
    private String legacyDiag = "none";
    private final java.util.function.LongSupplier clock;
    private long readyAt, statsAt, downAdvancedAt, upAdvancedAt;
    private boolean hasStats;

    PCMHealthEvidence() { this(() -> System.nanoTime() / 1_000_000L); }
    PCMHealthEvidence(java.util.function.LongSupplier clock) { this.clock = clock; }

    synchronized void reset() {
        event = "waiting"; clearAudio(); clearFailure();
        capabilityQuery = txRoute = rxRoute = txFormat = "unknown";
        directFallbackClass = "none";
        directFallbackPhase = directFallbackCode = "unknown";
        legacyDiag = "none";
    }
    private void clearAudio() {
        handsetPatch = "unknown";
        direction = "unknown";
        failedRoute = "none";
        resetSignals();
        alternateSupported = false;
        openToWriteMs = -1;
        initialized = false; routeVerified = false;
        downBytes = 0; downPeak = 0; upBytes = 0; upPeak = 0;
        observedRoute = "unknown"; hasStats = false;
        captureRoute = captureSilenced = profile = "unknown";
        modeRedirect = "unknown"; txRebound = "none";
        pocoRx = pocoMode = universalTx = "none";
        readyAt = statsAt = downAdvancedAt = upAdvancedAt = 0;
    }
    private void clearFailure() {
        failureEvent = "none"; failurePhase = "unknown"; failureCode = "unknown"; failureClass = "unknown";
        failures = 0;
    }
    synchronized void observe(String line) {
        if (line == null || line.length() > 4096 || !line.startsWith("{")) return;
        java.util.Map<String,String> fields = new java.util.HashMap<>();
        var matcher = FIELD.matcher(line);
        while (matcher.find()) fields.put(matcher.group(1), matcher.group(2) != null ? matcher.group(2) : matcher.group(3));
        String next = fields.get("event");
        if (!EVENTS.contains(next == null ? "" : next)) return;
        if (next.equals("first_pcm_write")) {
            alternateSupported = "yes".equals(fields.get("alternate_supported"));
            openToWriteMs = number(fields, "open_to_write_ms", -1);
            return;
        }
        if (next.equals("handset_fault")) {
            String failed = choice(fields.get("audio_mode"), "4", "5");
            if (!direction.equals("unknown") && !failed.equals("unknown")) {
                String route = direction + failed;
                if (failedRoute.equals("none")) failedRoute = route;
                else if (!failedRoute.equals(route)) failedRoute = "both";
            }
            resetSignals();
            return;
        }
        if (next.equals("handset_patch")) {
            if (!audioMode.equals(fields.get("audio_mode"))) {
                resetSignals();
            }
            handsetPatch = choice(fields.get("result"), "mic", "output", "both", "none_seen", "unknown");
            audioMode = choice(fields.get("audio_mode"), "4", "5");
            return;
        }
        if (next.equals("audio_capabilities")) {
            capabilityQuery = choice(fields.get("capability_query"), "ok", "unavailable");
            txRoute = choice(fields.get("tx_route"), "samsung_tag", "telephony", "missing");
            rxRoute = choice(fields.get("rx_route"), "present", "not_exposed");
            txFormat = choice(fields.get("tx_format"), "native", "conversion");
            return; // Capability discovery must not replace the live media event.
        }
        if (next.equals("pstn_probe")) {
            pstnInterceptable = choice(fields.get("pstn_interceptable"), "yes", "no", "unsupported", "error");
            String observedMode = fields.get("audio_mode");
            if (observedMode != null && observedMode.matches("-?\\d{1,3}")) audioMode = observedMode;
            return;
        }
        if (next.equals("legacy_audio_probe")
                || next.equals("legacy_capture_selected")
                || next.equals("legacy_capture_exhausted")) {
            String diag = fields.get("legacy_diag");
            if (diag != null && !diag.isEmpty()) {
                legacyDiag = diag;
            }
            return;
        }
        if (next.equals("audio_profile")) {
            direction = choice(fields.get("call_direction"), "in", "out");
            resetSignals();
            profile = choice(fields.get("profile"), "standard", "redmi9_mtk_experimental",
                    "direct_pstn_redirection", "direct_telephony_adaptive",
                    "legacy_api30_voice_downlink", "legacy_api30_voice_call",
                    "legacy_api31_voice_downlink", "legacy_api31_voice_call",
                    "legacy_api32_voice_downlink", "legacy_api32_voice_call");
            if (fields.containsKey("pstn_interceptable")) {
                pstnInterceptable = choice(fields.get("pstn_interceptable"), "yes", "no", "unsupported", "error");
            }
            if (fields.containsKey("mode_redirect")) {
                modeRedirect = choice(fields.get("mode_redirect"), "yes", "no");
            }
            String observedMode = fields.get("audio_mode");
            if (observedMode != null && observedMode.matches("-?\\d{1,3}")) audioMode = observedMode;
            return;
        }
        if (next.equals("direct_audio_fallback")) {
            directFallbackClass = fields.getOrDefault("error_class", "unknown");
            directFallbackPhase = label(fields.get("error_phase"));
            directFallbackCode = label(fields.get("error_code"));
            if (fields.containsKey("pstn_interceptable")) {
                pstnInterceptable = choice(fields.get("pstn_interceptable"), "yes", "no", "unsupported", "error");
            }
            String observedMode = fields.get("audio_mode");
            if (observedMode != null && observedMode.matches("-?\\d{1,3}")) audioMode = observedMode;
            return;
        }
        if (next.equals("capture_route_observed")) {
            captureRoute = choice(fields.get("capture_route"), "telephony", "other");
            captureSilenced = choice(fields.get("capture_silenced"), "yes", "no");
            return;
        }
        if (next.equals("poco_rx_retry")) {
            pocoRx = fields.getOrDefault("result", "unknown");
            return;
        }
        if (next.equals("poco_mode_retry")) {
            pocoMode = fields.getOrDefault("result", "unknown");
            return;
        }
        if (next.equals("universal_tx_retry")) {
            universalTx = fields.getOrDefault("result", "unknown");
            return;
        }
        if (next.equals("route_persisted") || next.equals("persistent_route_loaded")) {
            savedRoute = fields.getOrDefault("result", "default");
            return;
        }
        if (next.equals("direct_telephony_silent_reset")) {
            savedRoute = "default";
            return;
        }
        if (next.equals("incoming_tx_rebound")) {
            txRebound = choice(fields.get("result"), "ok", "not_recording", "error");
            return;
        }
        if (next.equals("bridge_listening")) reset();
        if (next.equals("audio_initializing") || next.equals("audio_initialized")) clearAudio();
        event = next;
        if (next.equals("client_ready")) {
            initialized = true; clearFailure();
            readyAt = downAdvancedAt = upAdvancedAt = clock.getAsLong();
        }
        if (next.equals("voice_tx_route_observed")) {
            observedRoute = choice(fields.get("route_kind"), "telephony", "other");
            routeVerified = "telephony".equals(observedRoute);
        }
        if (next.equals("voice_tx_route_verified")) {
            routeVerified = true;
            observedRoute = "telephony";
        }
        if (next.equals("voice_tx_route_unverified")) routeVerified = false;
        if (next.endsWith("_error")) {
            initialized = false;
            failureEvent = next;
            failurePhase = label(fields.get("error_phase"));
            failureCode = label(fields.get("error_code"));
            String type = fields.getOrDefault("error_class", "");
            failureClass = type.matches("[A-Za-z_$][A-Za-z_.$]{0,48}(Exception|Error)") ? type : "unknown";
            failures = Math.min(1000, failures + 1);
        }
        if (next.equals("client_closed")) initialized = false;
        long newDown = number(fields, "downlink_bytes", downBytes);
        long newUp = number(fields, "uplink_bytes", upBytes);
        if (next.equals("pcm_stats") && initialized) {
            statsAt = clock.getAsLong(); hasStats = true;
            if (newDown > downBytes) downAdvancedAt = statsAt;
            if (newUp > upBytes) upAdvancedAt = statsAt;
            chip = choice(fields.get("chip"), "mtk", "qualcomm", "exynos", "kirin", "generic");
            rxSignal = choice(fields.get("rx_signal"), "active", "quiet");
            txSignal = choice(fields.get("tx_signal"), "active", "quiet");
            txProgress = choice(fields.get("tx_progress"), "advancing", "stalled");
            rxRms = number(fields, "rx_rms", 0);
            txRms = number(fields, "tx_rms", 0);
            boolean usable = "direct_pstn_redirection".equals(profile)
                    && !"unknown".equals(direction) && ("4".equals(audioMode) || "5".equals(audioMode))
                    && ("none_seen".equals(handsetPatch) || "unknown".equals(handsetPatch))
                    && !"yes".equals(captureSilenced) && newDown > downBytes && newUp > upBytes
                    && "advancing".equals(txProgress);
            if (!usable) {
                lastRx = lastTx = -1;
                advancingSamples = 0;
            } else {
                // A conversation alternates speakers. Neither side has to talk over the other.
                if ("active".equals(rxSignal)) lastRx = statsAt;
                if ("active".equals(txSignal)) lastTx = statsAt;
                if ("active".equals(rxSignal) || "active".equals(txSignal))
                    advancingSamples = Math.min(2, advancingSamples + 1);
            }
            learned = advancingSamples >= 2 && lastRx >= 0 && lastTx >= 0
                    && statsAt - lastRx <= 6000 && statsAt - lastTx <= 6000 ? direction + audioMode : "pending";
        }
        downBytes = newDown;
        downPeak = number(fields, "downlink_peak", downPeak);
        upBytes = newUp;
        upPeak = number(fields, "uplink_peak", upPeak);
    }
    private static String choice(String value, String... allowed) {
        for (String candidate : allowed) if (candidate.equals(value)) return candidate;
        return "unknown";
    }
    private static String label(String value) {
        return value != null && value.matches("[a-z][a-z_]{0,39}") ? value : "unknown";
    }
    private static long number(java.util.Map<String,String> fields, String name, long fallback) {
        try { return Long.parseLong(fields.get(name)); }
        catch (NumberFormatException ignored) { return fallback; }
    }
    synchronized boolean isInitialized() {
        return initialized;
    }

    synchronized String snapshot() {
        long now = clock.getAsLong();
        // Peaks are cumulative PCM16 magnitudes. 0/1 is silence/quantization noise,
        // not evidence of audible speech. A larger peak still does not prove playback.
        String capture = downBytes == 0 ? "not_observed" : downPeak == 0 ? "all_zero"
            : downPeak == 1 ? "near_zero" : "observed";
        return "pcm_event=" + event + " pcm_initialized=" + initialized + " pcm_capture=" + capture
            + " pcm_auto_route=" + (initialized && !"yes".equals(captureSilenced)
                    && ("none_seen".equals(handsetPatch) || "unknown".equals(handsetPatch)) ? learned : "pending")
            + " pcm_chip=" + chip + " pcm_tx_progress=" + txProgress
            + " pcm_rx_signal=" + rxSignal + " pcm_tx_signal=" + txSignal
            + " pcm_rx_rms=" + rxRms + " pcm_tx_rms=" + txRms
            + " pcm_alternate=" + (alternateSupported ? "yes" : "no")
            + " pcm_open_to_write_ms=" + openToWriteMs
            + " pcm_failed_route=" + failedRoute
            + " pcm_handset_patch=" + handsetPatch
            + " pcm_route=" + (routeVerified ? "verified" : "unverified")
            + " pcm_down_bytes=" + downBytes + " pcm_down_peak=" + downPeak
            + " pcm_up_bytes=" + upBytes + " pcm_up_peak=" + upPeak
            + " pcm_failure=" + failureEvent + " pcm_error_phase=" + failurePhase
            + " pcm_error_code=" + failureCode + " pcm_error_class=" + failureClass
            + " pcm_failure_count=" + failures
            + " pcm_direct_fallback=" + directFallbackClass
            + " pcm_direct_fallback_phase=" + directFallbackPhase
            + " pcm_direct_fallback_code=" + directFallbackCode
            + " pcm_cap_query=" + capabilityQuery + " pcm_cap_tx=" + txRoute
            + " pcm_cap_rx=" + rxRoute + " pcm_cap_format=" + txFormat
            + " pcm_route_observed=" + observedRoute
            + " pcm_profile=" + profile + " pcm_pstn_interceptable=" + pstnInterceptable + " pcm_audio_mode=" + audioMode + " pcm_mode_redirect=" + modeRedirect + " pcm_poco_rx=" + pocoRx + " pcm_poco_mode=" + pocoMode + " pcm_tx_retry=" + universalTx + " pcm_saved_route=" + savedRoute + " pcm_tx_rebound=" + txRebound + " pcm_capture_route=" + captureRoute + " pcm_capture_silenced=" + captureSilenced
            + ("none".equals(legacyDiag) ? "" : " pcm_legacy=" + legacyDiag)
            + " pcm_session_age_ms=" + (initialized ? Math.max(0, now - readyAt) : 0)
            + " pcm_stats_age_ms=" + (hasStats ? Math.max(0, now - statsAt) : -1)
            + " pcm_down_idle_ms=" + (initialized ? Math.max(0, now - downAdvancedAt) : 0)
            + " pcm_up_idle_ms=" + (initialized ? Math.max(0, now - upAdvancedAt) : 0);
    }
}
