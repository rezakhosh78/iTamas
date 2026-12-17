package com.itamas;
/** Bounded diagnostics: never include command payloads, credentials, SMS or tokens. */
final class BridgeFailure {
    static String describe(Throwable error) {
        StringBuilder out = new StringBuilder();
        for (int n = 0; error != null && n < 4; n++, error = error.getCause()) {
            if (out.length() > 0) out.append(" <- ");
            out.append(error.getClass().getSimpleName());
            for (StackTraceElement frame : error.getStackTrace()) {
                if (frame.getClassName().startsWith("com.itamas") || frame.getClassName().startsWith("org.bouncycastle.tls")) {
                    out.append('@').append(frame.getClassName()).append('.').append(frame.getMethodName())
                            .append(':').append(frame.getLineNumber()); break;
                }
            }
            String message = error.getMessage();
            if (message != null && (message.startsWith("pairing_") || message.startsWith("connection_service_")
                    || message.startsWith("discovery_") || message.startsWith("AVF interface unavailable")
                    || message.startsWith("Address already in use") || message.startsWith("Direct bridge launch failed:")
                    || message.startsWith("Direct audio service did not start")
                    || message.matches("[a-z_]+\\([0-9]+\\)"))) {
                String safe = message.replaceAll("[0-9a-fA-F]{48}", "[redacted]")
                        .replaceAll("[\\r\\n\\t]", " ");
                out.append(' ').append(safe.length() > 180 ? safe.substring(0, 180) : safe);
            }
        }
        return out.toString();
    }
}
