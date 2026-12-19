package com.itamas;

import android.content.Context;
import java.nio.charset.StandardCharsets;
import java.util.HashMap;
import java.util.Map;
import org.json.JSONObject;

/** UI-only localization. Do not use for protocol keys, stored data or diagnostics. */
public final class AppLocalization {
    private static volatile String language = "fa";
    private static volatile Map<String, String> persian = java.util.Collections.emptyMap();
    private static boolean loaded;
    private AppLocalization() {}

    public static synchronized void initialize(Context context) {
        language = context.getSharedPreferences("airsim.language", Context.MODE_PRIVATE).getString("language", "fa");
        if (loaded) return;
        try (java.io.InputStream input = context.getAssets().open("localization-fa.json")) {
            java.io.ByteArrayOutputStream output = new java.io.ByteArrayOutputStream();
            byte[] bytes = new byte[8192];
            int count;
            while ((count = input.read(bytes)) != -1) output.write(bytes, 0, count);
            JSONObject json = new JSONObject(output.toString(StandardCharsets.UTF_8.name()));
            Map<String, String> values = new HashMap<>();
            java.util.Iterator<String> keys = json.keys();
            while (keys.hasNext()) { String key = keys.next(); values.put(key, json.getString(key)); }
            persian = java.util.Collections.unmodifiableMap(values);
            loaded = true;
        } catch (Exception ignored) {
            // Keep readable English if an installation has a missing or damaged catalog.
        }
    }
    public static boolean isPersian() { return "fa".equals(language); }
    public static void setLanguage(Context context, String value) {
        language = "fa".equals(value) ? "fa" : "en";
        context.getSharedPreferences("airsim.language", Context.MODE_PRIVATE).edit().putString("language", language).apply();
    }
    public static String asciiDigits(String text) {
        if (text == null) return "";
        StringBuilder result = new StringBuilder(text.length());
        for (int i = 0; i < text.length(); i++) {
            char c = text.charAt(i);
            if (c >= 0x06F0 && c <= 0x06F9) c = (char) ('0' + c - 0x06F0);
            else if (c >= 0x0660 && c <= 0x0669) c = (char) ('0' + c - 0x0660);
            result.append(c);
        }
        return result.toString();
    }

    public static String persianDigits(String text) {
        if (text == null) return "";
        StringBuilder result = new StringBuilder(text.length());
        for (int i = 0; i < text.length(); i++) {
            char c = text.charAt(i);
            if (c >= '0' && c <= '9') c = (char) (0x06F0 + (c - '0'));
            else if (c >= 0x0660 && c <= 0x0669) c = (char) (0x06F0 + (c - 0x0660));
            result.append(c);
        }
        return result.toString();
    }

    public static String localizedDigits(String text) {
        return isPersian() ? persianDigits(text) : asciiDigits(text);
    }
    public static String t(String key) {
        if (key == null) return "";
        return isPersian() ? persian.getOrDefault(key, key) : key;
    }
}
