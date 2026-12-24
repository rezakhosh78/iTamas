package com.itamas.voble;

import java.util.LinkedHashMap;
import java.util.Locale;
import java.util.Map;

/** Deliberately excludes call numbers, credentials, nonces, tags, and media bytes. */
public final class VoBLEDiagnostics {
    public record Snapshot(
            String runtime, boolean authenticated, boolean pcmReady, String codec,
            long downlinkFrames, long uplinkFrames, long droppedFrames, String lastError) {
        public Map<String, String> sanitizedFields() {
            Map<String, String> values = new LinkedHashMap<>();
            values.put("runtime", safe(runtime));
            values.put("authenticated", Boolean.toString(authenticated));
            values.put("pcm_ready", Boolean.toString(pcmReady));
            values.put("codec", safe(codec));
            values.put("downlink_frames", Long.toString(Math.max(0, downlinkFrames)));
            values.put("uplink_frames", Long.toString(Math.max(0, uplinkFrames)));
            values.put("dropped_frames", Long.toString(Math.max(0, droppedFrames)));
            values.put("last_error", categorize(lastError));
            return Map.copyOf(values);
        }
    }

    private VoBLEDiagnostics() {}

    public static Snapshot idle(String runtime) {
        return new Snapshot(runtime, false, false, "G.711-mu/8000/mono", 0, 0, 0, "");
    }

    public static String summary(Snapshot value) {
        if (value == null) return "VoBLE to start";
        if (!value.authenticated()) return "VoBLE Waiting for Certification";
        if (!value.pcmReady()) return "VoBLE is certified · Audio Bridge to boot";
        return "VoBLE certified · Audio Bridge running · Frame lost " + Math.max(0, value.droppedFrames());
    }

    public static Map<String, String> sanitize(Map<String, String> input) {
        Map<String, String> output = new LinkedHashMap<>();
        if (input == null) return output;
        for (Map.Entry<String, String> entry : input.entrySet()) {
            String key = entry.getKey() == null ? "" : entry.getKey().toLowerCase(Locale.ROOT);
            if (key.contains("number") || key.contains("phone") || key.contains("secret")
                    || key.contains("nonce") || key.contains("tag") || key.contains("payload")
                    || key.contains("key")) continue;
            output.put(entry.getKey(), safe(entry.getValue()));
        }
        return output;
    }

    private static String categorize(String error) {
        String value = error == null ? "" : error.toLowerCase(Locale.ROOT);
        if (value.isBlank()) return "none";
        if (value.contains("auth") || (value.contains("authentication") || value.contains("\u8ba4\u8bc1")) || value.contains("key")) return "authentication";
        if (value.contains("pcm") || (value.contains("media") || value.contains("\u5a92\u4f53"))) return "pcm";
        if ((value.contains("timeout") || value.contains("\u8d85\u65f6")) || value.contains("timeout")) return "timeout";
        if ((value.contains("bluetooth") || value.contains("\u84dd\u7259")) || value.contains("bluetooth")) return "bluetooth";
        return "unknown";
    }

    private static String safe(String value) {
        if (value == null) return "";
        return value.substring(0, Math.min(96, value.length()));
    }
}
