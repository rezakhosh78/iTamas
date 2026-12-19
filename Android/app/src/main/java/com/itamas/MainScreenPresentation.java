package com.itamas;

public final class MainScreenPresentation {
    private MainScreenPresentation() {}

    public static String connectionModeTitle(
            boolean vowlanReady,
            boolean cloudEnabled,
            boolean relayConfigured,
            String lastError) {
        if (vowlanReady) return "VoWLAN Mode";
        if (cloudEnabled && relayConfigured && lastError != null && !lastError.isBlank()) {
            return "Cloud connection error";
        }
        if (cloudEnabled && relayConfigured) return "Cloud Mode";
        if (cloudEnabled) return "Cloud not configured yet";
        return "VoWLAN is not connected";
    }

    public static String connectionModeDetail(
            boolean vowlanReady,
            boolean cloudEnabled,
            boolean relayConfigured,
            String lastError) {
        if (vowlanReady) return "Samsung LAN control and Audio Bridge ready; calls go VoWLAN first";
        if (cloudEnabled && relayConfigured && lastError != null && !lastError.isBlank()) {
            return "Relay / Agent Recent Errors:" + lastError;
        }
        if (cloudEnabled && relayConfigured) return "Cloud relay configured; waiting for an Agent heartbeat";
        if (cloudEnabled) return "Cloud is on, but Relay or device registration is incomplete";
        return "Connect to the same Wi-Fi / Samsung hotspot, or turn on and configure Cloud Relay";
    }

    public static String formatPairingCode(String code) {
        if (code == null) return "--- ---";
        String digits = AppLocalization.asciiDigits(code).replaceAll("[^0-9]", "");
        if (digits.length() != 6) return "--- ---";
        return digits.substring(0, 3) + " " + digits.substring(3);
    }

    public static String formatLocalizedPairingCode(String code) {
        String formatted = formatPairingCode(code);
        return "--- ---".equals(formatted) ? formatted : AppLocalization.localizedDigits(formatted);
    }

    public static String voBLEAuthenticationStatus(
            boolean credentialStored, boolean authenticated, String pairingCode) {
        if (authenticated) return "Authenticated and connected";
        if (!"--- ---".equals(formatPairingCode(pairingCode))) return "Enter the 6-digit security code on your iPhone";
        if (credentialStored) return "Authentication credentials saved · Waiting for iPhone to connect";
        return "Waiting for the first pairing request from iPhone";
    }

    public static String voBLEPairingCode(String pairingCode) {
        String formatted = formatPairingCode(pairingCode);
        return "--- ---".equals(formatted) ? "Waiting for a pairing request from iPhone" : formatted;
    }

    public static String recentLogLines(String log, String filter, int maximum) {
        if (log == null || log.isBlank() || maximum <= 0) return "No debug logs yet";
        String category = filter == null ? "" : filter.trim();
        String[] lines = log.split("\\R");
        StringBuilder visible = new StringBuilder();
        int count = 0;
        for (int index = lines.length - 1; index >= 0 && count < maximum; index--) {
            String line = lines[index].trim();
            if (line.isEmpty()) continue;
            if (!category.isEmpty() && !"All".equals(category)
                    && !line.toLowerCase(java.util.Locale.ROOT)
                    .contains(category.toLowerCase(java.util.Locale.ROOT))) continue;
            if (visible.length() > 0) visible.append('\n');
            visible.append(line);
            count++;
        }
        return visible.length() == 0 ? "No log for this category" : visible.toString();
    }

    public static String recentMatchingLogLines(String log, int maximum, String... keywords) {
        if (log == null || log.isBlank() || maximum <= 0) return "No related logs yet";
        String[] lines = log.split("\\R");
        StringBuilder visible = new StringBuilder();
        int count = 0;
        for (int index = lines.length - 1; index >= 0 && count < maximum; index--) {
            String line = lines[index].trim();
            if (line.isEmpty() || !matchesAny(line, keywords)) continue;
            if (visible.length() > 0) visible.append('\n');
            visible.append(line);
            count++;
        }
        return visible.length() == 0 ? "No related logs yet" : visible.toString();
    }

    public static String latestContaining(String log, String keyword) {
        if (log == null || log.isBlank() || keyword == null || keyword.isBlank()) return "";
        String[] lines = log.split("\\R");
        for (int index = lines.length - 1; index >= 0; index--) {
            if (lines[index].contains(keyword)) return lines[index].trim();
        }
        return "";
    }

    private static boolean matchesAny(String line, String... keywords) {
        if (keywords == null || keywords.length == 0) return true;
        String lower = line.toLowerCase(java.util.Locale.ROOT);
        for (String keyword : keywords) {
            if (keyword != null && !keyword.isBlank()
                    && lower.contains(keyword.toLowerCase(java.util.Locale.ROOT))) return true;
        }
        return false;
    }

    public static String activitySummary(String line) {
        if (line == null || line.isBlank()) return "No event content";
        String value = line.toLowerCase(java.util.Locale.ROOT);
        if (value.contains("pairing_completed")) return "VoWLAN pairing completed";
        if (value.contains("pairing_started")) return "Waiting for iPhone to pair";
        if (value.contains("watchdog_created")) return "Agent watchdog service started";
        if (value.contains("watchdog_configuration_available")) return "Linux Agent configuration is loaded";
        if (value.contains("application_started")) return "Application service is launched";
        if (value.contains("itamas_user_service_connected")) return "iTamas Audio Bridge connected";
        if (value.contains("itamas_binder_received")) return "iTamas is connected";
        if (value.contains("itamas_permission_granted")) return "iTamas Permission has been granted";
        if (value.contains("vowlan_service_created")) return "VoWLAN service started";
        if (value.contains("vowlan_service_start_requested")) return "VoWLAN service initiation";
        if (value.contains("vowlan_ready")) return "VoWLAN LAN service is ready";
        if (value.contains("vowlan_state") && value.contains("paired=true")
                && value.contains("agent_ready=true") && value.contains("pcm_ready=true")) {
            return "VoWLAN Health Check Passed";
        }
        if (value.contains("http_request_finished") && value.contains("status=200")
                && value.contains("/api/android/status")) {
            return "Linux Agent Status Interface Returns HTTP 200";
        }
        if (value.contains("telecom_call_added")) return "System call is connected";
        if (value.contains("telecom_call_removed")) return "System call is over";
        if (value.contains("command_result") && value.contains("success=true")) {
            return "Android instruction executed successfully";
        }
        String event = eventBody(line).split("\\s+", 2)[0];
        if (event.isBlank()) return "No event content";
        return event;
    }

    public static String logMetadata(String line) {
        if (line == null) return "";
        String[] fields = line.trim().split("\\s+", 4);
        if (fields.length >= 3 && isLogLevel(fields[1]) && fields[2].startsWith("[")) {
            return fields[0] + " · " + fields[1] + " · " + fields[2];
        }
        return "Original record";
    }

    public static String eventBody(String line) {
        if (line == null) return "";
        String value = line.trim();
        String[] fields = value.split("\\s+", 4);
        if (fields.length == 4 && isLogLevel(fields[1]) && fields[2].startsWith("[")) {
            return fields[3];
        }
        return value;
    }

    public static boolean isErrorLog(String line) {
        return line != null && line.matches("(?s)^\\S+ ERROR \\[.*");
    }

    private static boolean isLogLevel(String value) {
        return "DEBUG".equals(value) || "INFO".equals(value) || "ERROR".equals(value);
    }
}
