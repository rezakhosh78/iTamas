package com.itamas.bridge;

import java.lang.reflect.Method;
import java.util.ArrayList;

/** Independent of AudioTrack/AudioRecord route reporting. Read-only, no audio samples. */
final class HandsetPatchProbe {
    static final int UNKNOWN = -1, NONE_SEEN = 0, MIC = 1, OUTPUT = 2;
    private static final int FRONT = 0x80000004, BACK = 0x80000080;
    private static final int MODEM_RX = 0x80000040, MODEM_TX = 0x10000;
    private final Method list, sources, sinks, port, type;
    private final Class<?> device;

    static HandsetPatchProbe create() {
        try { return new HandsetPatchProbe(); }
        catch (ReflectiveOperationException | RuntimeException | LinkageError unavailable) { return null; }
    }

    private HandsetPatchProbe() throws ReflectiveOperationException {
        list = Class.forName("android.media.AudioManager").getMethod("listAudioPatches", ArrayList.class);
        Class<?> patch = Class.forName("android.media.AudioPatch");
        sources = patch.getMethod("sources");
        sinks = patch.getMethod("sinks");
        port = Class.forName("android.media.AudioPortConfig").getMethod("port");
        device = Class.forName("android.media.AudioDevicePort");
        type = device.getMethod("type");
    }

    private int deviceType(Object config) throws ReflectiveOperationException {
        Object endpoint = port.invoke(config);
        return device.isInstance(endpoint) ? (Integer) type.invoke(endpoint) : 0;
    }

    static int path(int from, int to) {
        if ((from == FRONT || from == BACK) && to == MODEM_TX) return MIC;
        if (from == MODEM_RX && (to == 1 || to == 2 || to == 0x400000)) return OUTPUT;
        return NONE_SEEN;
    }

    int read() {
        try {
            ArrayList<Object> patches = new ArrayList<>();
            if (!Integer.valueOf(0).equals(list.invoke(null, patches)) || patches.isEmpty()) return UNKNOWN;
            int result = NONE_SEEN;
            for (Object patch : patches) {
                Object[] ins = (Object[]) sources.invoke(patch);
                Object[] outs = (Object[]) sinks.invoke(patch);
                for (Object in : ins) {
                    int from = deviceType(in);
                    if (from != FRONT && from != BACK && from != MODEM_RX) continue;
                    for (Object out : outs) result |= path(from, deviceType(out));
                }
            }
            return result;
        } catch (ReflectiveOperationException | RuntimeException | LinkageError unavailable) {
            return UNKNOWN;
        }
    }

    static boolean permitsForwarding(int mask) {
        return mask == NONE_SEEN;
    }

    static String label(int mask) {
        return switch (mask) {
            case MIC -> "mic";
            case OUTPUT -> "output";
            case MIC | OUTPUT -> "both";
            case NONE_SEEN -> "none_seen";
            default -> "unknown";
        };
    }
}
