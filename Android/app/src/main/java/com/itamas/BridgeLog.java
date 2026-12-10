package com.itamas;

import android.content.Context;
import android.util.Log;

import java.io.ByteArrayOutputStream;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.nio.charset.StandardCharsets;
import java.time.Instant;

public final class BridgeLog {
    private static final String TAG = "iTamasBridge";
    private static final String FILE_NAME = "airsim-debug.log";
    private static final String PREVIOUS_FILE_NAME = "airsim-debug.previous.log";
    private static final long MAX_FILE_BYTES = 512L * 1024L;
    private static final Object LOCK = new Object();
    private static volatile Context applicationContext;
    private static volatile boolean debugEnabledCache;

    private BridgeLog() {}

    public static void initialize(Context context) {
        if (context != null) {
            Context app = context.getApplicationContext();
            applicationContext = app;
            try {
                debugEnabledCache = AppConfig.debugEnabled(app);
            } catch (RuntimeException ignored) {
                debugEnabledCache = false;
            }
        }
    }

    public static boolean isDebugEnabled() {
        return applicationContext != null && debugEnabledCache;
    }

    public static void setDebugEnabled(Context context, boolean enabled) {
        initialize(context);
        debugEnabledCache = enabled;
        if (applicationContext != null) {
            AppConfig.setDebugEnabled(applicationContext, enabled);
        }
        if (enabled) append("INFO", "debug_logging_enabled");
    }

    public static void debug(String message) {
        if (!isDebugEnabled()) return;
        String safe = DebugRedactor.sanitize(message);
        Log.d(TAG, safe);
        append("DEBUG", safe);
    }

    /** Bounded local diagnostic evidence; no identifiers, content or PCM are supplied by this caller. */
    public static void watchdog(String message) {
        if (!isDebugEnabled()) return;
        String safe = DebugRedactor.sanitize(message);
        Log.v(TAG, safe);
        append("VERBOSE", safe);
    }

    public static void info(String message) {
        if (!isDebugEnabled()) return;
        String safe = DebugRedactor.sanitize(message);
        Log.i(TAG, safe);
        append("INFO", safe);
    }

    public static void error(String message, Throwable error) {
        if (!isDebugEnabled()) return;
        String detail = message + " error=" + error.getClass().getSimpleName();
        if (error.getMessage() != null && !error.getMessage().isBlank()) detail += " detail=" + error.getMessage();
        String safe = DebugRedactor.sanitize(detail);
        Log.e(TAG, safe);
        append("ERROR", safe);
    }

    public static String read() {
        Context context = applicationContext;
        if (context == null) return "Logging has not been initialized";
        synchronized (LOCK) {
            String previous = readFile(new File(context.getFilesDir(), PREVIOUS_FILE_NAME));
            String current = readFile(new File(context.getFilesDir(), FILE_NAME));
            String value = previous + current;
            return value.isEmpty() ? "No debug logs yet" : DebugRedactor.withoutCjk(value);
        }
    }

    public static void clear() {
        Context context = applicationContext;
        if (context == null) return;
        synchronized (LOCK) {
            delete(new File(context.getFilesDir(), PREVIOUS_FILE_NAME));
            delete(new File(context.getFilesDir(), FILE_NAME));
        }
        info("debug_log_cleared");
    }

    private static void append(String level, String message) {
        Context context = applicationContext;
        if (context == null) return;
        synchronized (LOCK) {
            try {
                File current = new File(context.getFilesDir(), FILE_NAME);
                if (current.length() >= MAX_FILE_BYTES) {
                    File previous = new File(context.getFilesDir(), PREVIOUS_FILE_NAME);
                    delete(previous);
                    if (!current.renameTo(previous)) delete(current);
                }
                String line = Instant.now() + " " + level + " [" + Thread.currentThread().getName() + "] "
                        + DebugRedactor.sanitize(message).replace('\n', ' ') + "\n";
                try (FileOutputStream output = new FileOutputStream(current, true)) {
                    output.write(line.getBytes(StandardCharsets.UTF_8));
                }
            } catch (Exception error) {
                Log.e(TAG, "debug_log_write_failed error=" + error.getClass().getSimpleName());
            }
        }
    }

    private static String readFile(File file) {
        if (!file.isFile()) return "";
        try (FileInputStream input = new FileInputStream(file);
             ByteArrayOutputStream output = new ByteArrayOutputStream()) {
            byte[] buffer = new byte[8192];
            int count;
            while ((count = input.read(buffer)) >= 0) output.write(buffer, 0, count);
            return new String(output.toByteArray(), StandardCharsets.UTF_8);
        } catch (Exception error) {
            return "[Log reading failed: " + error.getClass().getSimpleName() + "]\n";
        }
    }

    private static void delete(File file) {
        if (file.exists() && !file.delete()) Log.w(TAG, "debug_log_delete_failed");
    }
}
