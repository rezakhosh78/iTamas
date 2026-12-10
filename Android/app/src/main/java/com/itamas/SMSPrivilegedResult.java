package com.itamas;

/** Only a proven pre-dispatch failure permits trying another sender. */
final class SMSPrivilegedResult {
    private SMSPrivilegedResult() {}
    static String confirmed(SMSConfirmation.Outcome outcome, int segments) {
        if (!outcome.complete()) return "error:send_unknown:callback_timeout";
        if (!outcome.success()) return "error:sent:" + outcome.errorCode();
        return "ok:" + segments;
    }

    static String failureMessage(String result) {
        if (result != null && result.startsWith("error:sent:")) {
            try { return "System SMS sending failed (" + SMSResultCode.describe(Integer.parseInt(result.substring(11))) + "）"; }
            catch (NumberFormatException ignored) { }
        }
        return "SMS sending result has not been confirmed; to avoid repeated sending, have stopped retrying, please check the recipient first";
    }

    static String diagnosticClass(String result) {
        if (result == null || result.isEmpty()) return "missing";
        if ("unavailable".equals(result)) return "unavailable";
        if (result.startsWith("error:prepare:")) return diagnosticSuffix(result, "error:prepare:", "prepare");
        if (result.startsWith("error:send_unknown:")) return diagnosticSuffix(result, "error:send_unknown:", "send_unknown");
        if (result.startsWith("error:sent:")) return "sent_rejected";
        if ("error:timeout".equals(result)) return "timeout";
        if ("error:no_result".equals(result)) return "no_result";
        return "other";
    }

    private static String diagnosticSuffix(String result, String prefix, String fallback) {
        String suffix = result.substring(prefix.length());
        return suffix.matches("[A-Za-z0-9_]{1,40}") ? fallback + "_" + suffix : fallback;
    }

    static boolean mayFallback(String result) {
        return "unavailable".equals(result) || "error:no_context".equals(result)
                || "error:invalid".equals(result) || "error:no_service".equals(result)
                || "error:divide".equals(result)
                || (result != null && result.startsWith("error:prepare:"));
    }
}
