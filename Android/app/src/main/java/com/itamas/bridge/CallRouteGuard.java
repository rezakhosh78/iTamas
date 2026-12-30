package com.itamas.bridge;

import android.media.AudioDeviceInfo;
import android.media.AudioRouting;
import android.os.Build;
import java.io.IOException;
import java.lang.reflect.Method;

/** Check observed routes only. Some vendor telephony endpoints have no public device ID. */
final class CallRouteGuard {
    private static final Method MULTIPLE = multipleRoutes();
    private CallRouteGuard() {}

    // Keep compileSdk 35 and older Android releases compatible with Android 16.
    private static Method multipleRoutes() {
        if (Build.VERSION.SDK_INT >= 36) {
            try { return AudioRouting.class.getMethod("getRoutedDevices"); }
            catch (ReflectiveOperationException | RuntimeException ignored) { }
        }
        return null;
    }

    static void checkPlayback(AudioRouting stream) throws IOException { check(stream, false); }
    static void checkCapture(AudioRouting stream) throws IOException { check(stream, true); }

    private static void check(AudioRouting stream, boolean capture) throws IOException {
        if (MULTIPLE != null) {
            try {
                Object result = MULTIPLE.invoke(stream);
                if (result instanceof java.util.List<?> routes && !routes.isEmpty()) {
                    for (Object device : routes) {
                        if (device instanceof AudioDeviceInfo info) rejectLocal(info, capture);
                    }
                    return;
                }
            } catch (ReflectiveOperationException | RuntimeException ignored) { }
        }
        try { rejectLocal(stream.getRoutedDevice(), capture); }
        catch (RuntimeException ignored) { /* Unavailable route metadata. */ }
    }

    private static void rejectLocal(AudioDeviceInfo info, boolean capture) throws IOException {
        if (info == null) return;
        int type = info.getType();
        if (capture ? type == AudioDeviceInfo.TYPE_BUILTIN_MIC
                    : type == AudioDeviceInfo.TYPE_BUILTIN_EARPIECE
                      || type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER
                      || type == AudioDeviceInfo.TYPE_BUILTIN_SPEAKER_SAFE) {
            throw new IOException(capture ? "PSTN capture switched to built-in mic"
                                          : "PSTN injection switched to local output");
        }
    }
}
