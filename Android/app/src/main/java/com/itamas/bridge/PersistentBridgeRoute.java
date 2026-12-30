package com.itamas.bridge;

import android.os.Build;
import java.io.File;
import java.io.FileInputStream;
import java.io.FileOutputStream;
import java.io.IOException;
import java.util.Properties;

/**
 * Firmware-scoped persistent storage for the winning audio bridge route.
 * Stored in shell-owned /data/local/tmp so learned 16/48 kHz PSTN formats or
 * Direct Telephony fallback survive app restarts and phone reboots (0ms startup
 * from Call #2 onward) and automatically invalidate on any ROM/OTA update.
 */
final class PersistentBridgeRoute {
    private static final File DEFAULT_FILE = new File("/data/local/tmp/itamas-bridge-route-v1.properties");
    private static volatile File storageFile = DEFAULT_FILE;
    private static volatile Profile cached;

    static final Profile DEFAULT = new Profile(false, 8000, 1, 8000, 1, false, 16000, 1, false);

    record Profile(
            boolean directTelephony,
            int rxRate,
            int rxChannels,
            int txRate,
            int txChannels,
            boolean rxExplicit,
            int legacyRxRate,
            int legacyRxChannels,
            boolean legacyRxBind) {
        boolean isDefault() {
            return !directTelephony && rxRate == 8000 && rxChannels == 1
                    && txRate == 8000 && txChannels == 1 && !rxExplicit;
        }

        boolean isCustomPstn() {
            return !directTelephony && (rxRate != 8000 || rxChannels != 1
                    || txRate != 8000 || txChannels != 1 || rxExplicit);
        }

        String summary() {
            if (directTelephony) {
                return "direct_tel_" + legacyRxRate + "x" + legacyRxChannels + (legacyRxBind ? "_rx" : "");
            }
            if (isCustomPstn()) {
                return "pstn_rx" + rxRate + "x" + rxChannels
                        + "_tx" + txRate + "x" + txChannels
                        + (rxExplicit ? "_exp" : "");
            }
            return "default";
        }
    }

    private PersistentBridgeRoute() {}

    static synchronized void setStorageFileForTest(File file) {
        storageFile = file == null ? DEFAULT_FILE : file;
        cached = null;
    }

    static String currentFirmware() {
        String maker = Build.MANUFACTURER == null ? "" : Build.MANUFACTURER;
        String model = Build.MODEL == null ? "" : Build.MODEL;
        String hw = Build.HARDWARE == null ? "" : Build.HARDWARE;
        String fp = Build.FINGERPRINT == null ? "" : Build.FINGERPRINT;
        String inc = Build.VERSION.INCREMENTAL == null ? "" : Build.VERSION.INCREMENTAL;
        return maker + "/" + model + "/" + hw + "/" + fp + "/" + inc;
    }

    static synchronized Profile current() {
        Profile p = cached;
        return p != null ? p : load();
    }

    static synchronized Profile load() {
        File file = storageFile;
        if (file == null || !file.isFile()) {
            cached = DEFAULT;
            return DEFAULT;
        }
        Properties props = new Properties();
        try (FileInputStream in = new FileInputStream(file)) {
            props.load(in);
        } catch (IOException | RuntimeException ignored) {
            cached = DEFAULT;
            return DEFAULT;
        }
        String savedFw = props.getProperty("firmware", "");
        if (!currentFirmware().equals(savedFw)) {
            try { file.delete(); } catch (SecurityException ignored) { }
            cached = DEFAULT;
            return DEFAULT;
        }
        boolean directTel = "direct_telephony".equals(props.getProperty("backend", "pstn"));
        int rxRate = validRate(parseInt(props.getProperty("pstn_rx_rate"), 8000), 8000);
        int rxCh = validCh(parseInt(props.getProperty("pstn_rx_ch"), 1), 1);
        int txRate = validRate(parseInt(props.getProperty("pstn_tx_rate"), 8000), 8000);
        int txCh = validCh(parseInt(props.getProperty("pstn_tx_ch"), 1), 1);
        boolean rxExplicit = "true".equals(props.getProperty("pstn_rx_explicit", "false"));
        int legRate = validRate(parseInt(props.getProperty("legacy_rx_rate"), 16000), 16000);
        int legCh = validCh(parseInt(props.getProperty("legacy_rx_ch"), 1), 1);
        boolean legBind = "true".equals(props.getProperty("legacy_rx_bind", "false"));
        Profile loaded = new Profile(directTel, rxRate, rxCh, txRate, txCh, rxExplicit, legRate, legCh, legBind);
        cached = loaded;
        return loaded;
    }

    static synchronized Profile savePstnFormat(int rxRate, int rxCh, int txRate, int txCh, boolean rxExplicit) {
        Profile next = new Profile(
                false,
                validRate(rxRate, 8000),
                validCh(rxCh, 1),
                validRate(txRate, 8000),
                validCh(txCh, 1),
                rxExplicit,
                16000,
                1,
                false);
        if (next.equals(cached)) return next;
        cached = next;
        writeAtomic(next);
        return next;
    }

    static synchronized Profile saveDirectTelephony(int legacyRxRate, int legacyRxCh, boolean legacyRxBind) {
        Profile next = new Profile(
                true,
                8000,
                1,
                8000,
                1,
                false,
                validRate(legacyRxRate, 16000),
                validCh(legacyRxCh, 1),
                legacyRxBind);
        if (next.equals(cached)) return next;
        cached = next;
        writeAtomic(next);
        return next;
    }

    static synchronized void clear() {
        cached = DEFAULT;
        File file = storageFile;
        if (file != null) {
            try { file.delete(); } catch (SecurityException ignored) { }
        }
    }

    private static void writeAtomic(Profile profile) {
        File file = storageFile;
        if (file == null) return;
        Properties props = new Properties();
        props.setProperty("firmware", currentFirmware());
        props.setProperty("backend", profile.directTelephony() ? "direct_telephony" : "pstn");
        props.setProperty("pstn_rx_rate", String.valueOf(profile.rxRate()));
        props.setProperty("pstn_rx_ch", String.valueOf(profile.rxChannels()));
        props.setProperty("pstn_tx_rate", String.valueOf(profile.txRate()));
        props.setProperty("pstn_tx_ch", String.valueOf(profile.txChannels()));
        props.setProperty("pstn_rx_explicit", String.valueOf(profile.rxExplicit()));
        props.setProperty("legacy_rx_rate", String.valueOf(profile.legacyRxRate()));
        props.setProperty("legacy_rx_ch", String.valueOf(profile.legacyRxChannels()));
        props.setProperty("legacy_rx_bind", String.valueOf(profile.legacyRxBind()));
        File tmp = new File(file.getParentFile(), file.getName() + ".tmp");
        try {
            try (FileOutputStream out = new FileOutputStream(tmp)) {
                props.store(out, "iTamas persistent audio bridge route");
                out.getFD().sync();
            }
            if (!tmp.renameTo(file)) {
                try (FileOutputStream direct = new FileOutputStream(file)) {
                    props.store(direct, "iTamas persistent audio bridge route");
                }
                tmp.delete();
            }
        } catch (IOException | RuntimeException ignored) {
            try { tmp.delete(); } catch (SecurityException ignored2) { }
        }
    }

    private static int parseInt(String value, int fallback) {
        if (value == null || value.isEmpty()) return fallback;
        try { return Integer.parseInt(value.trim()); }
        catch (NumberFormatException ignored) { return fallback; }
    }

    private static int validRate(int rate, int fallback) {
        return (rate == 8000 || rate == 16000 || rate == 48000) ? rate : fallback;
    }

    private static int validCh(int ch, int fallback) {
        return (ch == 1 || ch == 2) ? ch : fallback;
    }
}
