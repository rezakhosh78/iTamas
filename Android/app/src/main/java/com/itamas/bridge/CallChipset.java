package com.itamas.bridge;

import java.util.Locale;

/** Rank only formats the modem endpoint advertises and the bridge can convert. */
final class CallChipset {
    enum Family { MTK, QUALCOMM, EXYNOS, KIRIN, GENERIC }
    final Family family;
    final boolean samsung;
    private CallChipset(Family family, boolean samsung) {
        this.family = family;
        this.samsung = samsung;
    }
    static CallChipset detect(String manufacturer, String hardware, String board, String model) {
        String maker = manufacturer.toLowerCase(Locale.ROOT);
        String id = (hardware+" "+board+" "+model).toLowerCase(Locale.ROOT);
        Family family = id.contains("mediatek") || id.contains("dimensity") || id.matches(".*\\bmt[0-9]{4}.*")
                ? Family.MTK : id.contains("qcom") || id.contains("qualcomm") || id.contains("snapdragon")
                || id.matches(".*\\b(sm|msm|sdm)[0-9]{3,}.*") ? Family.QUALCOMM
                : id.contains("exynos") || id.contains("universal98") || id.contains("s5e") ? Family.EXYNOS
                : id.contains("kirin") || id.contains("hisilicon") || id.matches(".*\\bhi[0-9]{4}.*")
                ? Family.KIRIN : Family.GENERIC;
        return new CallChipset(family, maker.equals("samsung"));
    }

    // Only used after sustained digital silence. Keep a redirected retry last.
    boolean tryExplicitRx(int retry) {
        return retry == ((family == Family.QUALCOMM || family == Family.KIRIN) ? 1 : 2);
    }

    boolean affectedPoco(String model, int sdk) {
        return family == Family.MTK && sdk == 36 && "2409FPCC4G".equalsIgnoreCase(model);
    }

    Format recoveryRx(int[] rates, int[] channels, int[] encodings) {
        if (rates == null || channels == null || encodings == null || !offers(encodings, 2)) return null;
        for (int rate : new int[]{16000, 48000}) {
            if (rates.length == 0 || !offers(rates, rate)) continue;
            if (offers(channels, 1)) return new Format(rate, 1);
            if (offers(channels, 2)) return new Format(rate, 2);
        }
        return null;
    }

    Format recoveryTx(int[] rates, int[] channels, int[] encodings) {
        if (encodings != null && encodings.length > 0 && !offers(encodings, 2)) return null;
        boolean monoFirst = family == Family.KIRIN || family == Family.EXYNOS;
        for (int rate : new int[]{16000, 48000}) {
            if (rates != null && rates.length > 0 && !offers(rates, rate)) continue;
            int first = (!monoFirst && rate == 48000 && channels != null && channels.length > 0 && offers(channels, 2)) ? 2 : 1;
            if (offers(channels, first)) return new Format(rate, first);
            if (offers(channels, 3 - first)) return new Format(rate, 3 - first);
        }
        return null;
    }

    static boolean silentReturn(BridgeStats.Snapshot sample) {
        // Count actual PCM, not Bluetooth packets or the reported routing device.
        return silentReturnSince(sample, 100, 50);
    }

    static boolean silentReturnSince(BridgeStats.Snapshot sample, long minDownFrames, long minUpFrames) {
        return sample.downlinkFrames() >= minDownFrames && sample.downlinkPeak() == 0
                && sample.uplinkFrames() >= minUpFrames && sample.uplinkPeak() >= 256;
    }

    record Format(int rate, int channels) {}
    private static boolean offers(int[] values, int n) {
        if (values == null || values.length == 0) return true;
        for (int v : values) if (v == n) return true;
        return false;
    }
    Format choose(int[] rates, int[] channels, int[] encodings) {
        if (!offers(encodings, 2)) return null; // PCM 16 bit
        if (offers(rates,8000) && offers(channels,1)) return new Format(8000,1);
        // Prefer mono voice on Kirin/Exynos. MTK and Qualcomm bridges often
        // expose a 48 kHz stereo modem port. Respect explicit lists in all cases.
        boolean mono = family == Family.KIRIN || family == Family.EXYNOS;
        int[] order = mono ? new int[]{16000,48000,8000} : new int[]{48000,16000,8000};
        for (int rate : order) {
            if (!offers(rates,rate)) continue;
            int first = !mono && rate == 48000 && channels != null && channels.length > 0 ? 2 : 1;
            if (offers(channels, first)) return new Format(rate,first);
            if (offers(channels, 3-first)) return new Format(rate,3-first);
        }
        return null;
    }
}
