package com.itamas;

import java.util.Locale;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/** Only act on a named, readable operation. Vendor numeric IDs vary across ROMs. */
final class BackgroundAccessPolicy {
    enum Family { XIAOMI, SAMSUNG, HUAWEI, OTHER }
    static Family family(String manufacturer, String brand) {
        for (String item : new String[]{manufacturer, brand}) {
            if (item == null) continue;
            switch (item.trim().toLowerCase(Locale.ROOT)) {
                case "xiaomi", "poco", "redmi" -> { return Family.XIAOMI; }
                case "samsung" -> { return Family.SAMSUNG; }
                case "huawei", "honor" -> { return Family.HUAWEI; }
            }
        }
        return Family.OTHER;
    }

    interface Shell { String run(String... args); }
    private static final String APP = "com.itamas";
    private static final Pattern MODE = Pattern.compile("(?m)^\\s*AUTO_START:\\s*(allow|ignore|deny|default)(?=;|\\s|$)");

    private static String readAutoStart(Shell shell) {
        String reply = shell.run("cmd", "appops", "get", "--user", "current", APP, "AUTO_START");
        if (reply == null) return "";
        Matcher m = MODE.matcher(reply);
        if (!m.find()) return "";
        String mode = m.group(1);
        return m.find() ? "" : mode;
    }

    static String apply(Family family, Shell shell) {
        // App Standby is dynamic. Only request a change for rare/restricted apps.
        String bucket = shell.run("am", "get-standby-bucket", "--user", "current", APP);
        if (bucket != null && bucket.trim().matches("40|45|50"))
            shell.run("am", "set-standby-bucket", "--user", "current", APP, "active");
        if (family != Family.XIAOMI) return "unknown";
        String before = readAutoStart(shell);
        if (before.isEmpty()) return "unknown";
        if ("allow".equals(before)) return "allowed";
        shell.run("cmd", "appops", "set", "--user", "current", APP, "AUTO_START", "allow");
        String after = readAutoStart(shell);
        return "allow".equals(after) ? "allowed" : after.isEmpty() ? "unknown" : "unconfirmed";
    }
}
