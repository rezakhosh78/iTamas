package com.itamas;

import android.content.Context;
import android.content.pm.PackageInfo;

/** Installed package metadata shared by settings and local diagnostics. */
public final class AppInformation {
    private AppInformation() {}

    static int privilegedServiceVersion(Context context) {
        try {
            PackageInfo info = context.getPackageManager().getPackageInfo(context.getPackageName(), 0);
            long build = buildNumber(info);
            if (build > 9 && build <= Integer.MAX_VALUE) return (int) build;
        } catch (Exception ignored) { /* Never reuse the old fixed daemon version 9. */ }
        return 10;
    }

    static long buildNumber(PackageInfo info) {
        return android.os.Build.VERSION.SDK_INT >= 28 ? info.getLongVersionCode() : info.versionCode;
    }

    public static String version(Context context) {
        try {
            PackageInfo info = context.getPackageManager().getPackageInfo(context.getPackageName(), 0);
            String name = info.versionName == null || info.versionName.isEmpty()
                    ? "Unknown version" : info.versionName;
            return name + " (" + buildNumber(info) + ")";
        } catch (Exception ignored) {
            return "Unknown version";
        }
    }
}
