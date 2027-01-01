package com.itamas.bridge;

import java.util.Locale;

/** Rank only formats the modem endpoint advertises and the bridge can convert. */
public final class CallChipset {
    enum Family { MTK, QUALCOMM, EXYNOS, KIRIN, GENERIC }
    final Family family;
    final boolean samsung;
    private CallChipset(Family family, boolean samsung) {
        this.family = family;
        this.samsung = samsung;
    }
    public static CallChipset detect(String manufacturer, String hardware, String board, String model) {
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

    public boolean deferEarlyCapture(int sdk) { return sdk>=33 && family==Family.MTK; }

    int nextRecoveryFrame(boolean incoming,int attempts) {
        if(attempts<0 || attempts>2)return -1;
        if(family==Family.MTK) {
            if(!incoming) return switch(attempts){case 0->5;case 1->35;default->85;};
            return switch(attempts){case 0->20;case 1->55;default->105;};
        }
        return 60+50*attempts;
    }

    // Only used after sustained digital silence. Keep a redirected retry last.
    static final int REBIND_PSTN = 4;
    int recoveryMethod(boolean incoming, boolean redirectBuilder, int retry) {
        if (family == Family.MTK) {
            if (redirectBuilder) return retry == 1 ? REBIND_PSTN : retry == 2 ? 2 : 3;
            return retry == 1 ? 1 : retry == 2 ? 3 : 2;
        }
        return tryExplicitRx(retry) ? 2 : 1;
    }

    boolean tryExplicitRx(int retry) {
        return retry == ((family == Family.QUALCOMM || family == Family.KIRIN) ? 1 : 2);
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
