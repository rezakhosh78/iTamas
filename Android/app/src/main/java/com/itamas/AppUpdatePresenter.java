package com.itamas;

import android.app.Activity;
import android.content.Context;
import android.content.SharedPreferences;
import android.content.pm.PackageInfo;
import android.os.Handler;
import android.os.Looper;

import org.json.JSONArray;
import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.ArrayList;
import java.util.List;
import java.util.Locale;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.function.BooleanSupplier;
import java.util.function.Consumer;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/**
 * Checks the official GitHub repository (rezakhosh78/iTamas) for new releases,
 * caches the latest release metadata locally, triggers an automatic popup when
 * a newer version is published, and powers the modern App Updates settings screen.
 * Downloads open safely in the system browser (zero REQUEST_INSTALL_PACKAGES).
 */
final class AppUpdatePresenter {
    static final String GITHUB_REPO = "rezakhosh78/iTamas";
    static final String LATEST_RELEASE_API = "https://api.github.com/repos/" + GITHUB_REPO + "/releases/latest";
    static final String ALL_RELEASES_API = "https://api.github.com/repos/" + GITHUB_REPO + "/releases?per_page=1";
    static final String RELEASES_WEB_URL = "https://github.com/" + GITHUB_REPO + "/releases";

    private static final String PREFS = "itamas_github_updates";
    private static final String KEY_AUTO_CHECK = "auto_check_enabled";
    private static final String KEY_LAST_CHECK_MS = "last_check_ms";
    private static final String KEY_TAG = "latest_tag";
    private static final String KEY_TITLE = "latest_title";
    private static final String KEY_NOTES = "latest_notes";
    private static final String KEY_HTML_URL = "latest_html_url";
    private static final String KEY_APK_URL = "latest_apk_url";
    private static final String KEY_APK_NAME = "latest_apk_name";
    private static final String KEY_APK_SIZE = "latest_apk_size";
    private static final String KEY_PUBLISHED = "latest_published";
    private static final String KEY_SKIPPED_TAG = "skipped_tag";
    private static final String KEY_SKIPPED_AT_MS = "skipped_at_ms";

    private static final long AUTO_CHECK_COOLDOWN_MS = 2L * 60L * 60L * 1000L; // 2 hours
    private static final long POPUP_REMIND_COOLDOWN_MS = 24L * 60L * 60L * 1000L; // 24 hours after "Later"

    static final class ReleaseInfo {
        final String tagName;
        final String title;
        final String notes;
        final String htmlUrl;
        final String apkDownloadUrl;
        final String apkName;
        final long apkSizeBytes;
        final String publishedDate;
        final boolean updateAvailable;
        final long checkedAtMs;

        ReleaseInfo(
                String tagName,
                String title,
                String notes,
                String htmlUrl,
                String apkDownloadUrl,
                String apkName,
                long apkSizeBytes,
                String publishedDate,
                boolean updateAvailable,
                long checkedAtMs) {
            this.tagName = tagName;
            this.title = title;
            this.notes = notes;
            this.htmlUrl = htmlUrl;
            this.apkDownloadUrl = apkDownloadUrl;
            this.apkName = apkName;
            this.apkSizeBytes = apkSizeBytes;
            this.publishedDate = publishedDate;
            this.updateAvailable = updateAvailable;
            this.checkedAtMs = checkedAtMs;
        }

        String bestDownloadUrl() {
            if (apkDownloadUrl != null && !apkDownloadUrl.isEmpty()) return apkDownloadUrl;
            if (htmlUrl != null && !htmlUrl.isEmpty()) return htmlUrl;
            return RELEASES_WEB_URL;
        }

        String formattedSize() {
            if (apkSizeBytes <= 0) return "";
            double mb = apkSizeBytes / (1024.0 * 1024.0);
            if (mb >= 1.0) return String.format(Locale.US, "%.1f MB", mb);
            double kb = apkSizeBytes / 1024.0;
            return String.format(Locale.US, "%.0f KB", kb);
        }
    }

    private final Activity activity;
    private final BooleanSupplier idle;
    private final Handler main = new Handler(Looper.getMainLooper());
    private final ExecutorService executor = Executors.newSingleThreadExecutor();
    private volatile boolean destroyed = false;
    private volatile boolean checking = false;
    private volatile String lastError = "";
    private volatile ReleaseInfo latest;
    private boolean popupShownThisSession = false;
    private Runnable onStateChanged;
    private Consumer<ReleaseInfo> onPopupRequested;

    static boolean configured() { return true; }

    AppUpdatePresenter(Activity activity, BooleanSupplier idle) {
        this.activity = activity;
        this.idle = idle;
        this.latest = loadCachedRelease(activity);
    }

    void setOnStateChanged(Runnable listener) {
        this.onStateChanged = listener;
    }

    void setOnPopupRequested(Consumer<ReleaseInfo> listener) {
        this.onPopupRequested = listener;
    }

    boolean isChecking() {
        return checking;
    }

    String lastError() {
        return lastError == null ? "" : lastError;
    }

    ReleaseInfo latestRelease() {
        return latest;
    }

    boolean hasUpdate() {
        ReleaseInfo info = latest;
        return info != null && info.updateAvailable;
    }

    boolean isAutoCheckEnabled() {
        return prefs().getBoolean(KEY_AUTO_CHECK, true);
    }

    void setAutoCheckEnabled(boolean enabled) {
        prefs().edit().putBoolean(KEY_AUTO_CHECK, enabled).apply();
        notifyStateChanged();
    }

    void markDismissedForNow(String tagName) {
        popupShownThisSession = true;
        if (tagName != null && !tagName.isEmpty()) {
            prefs().edit()
                    .putString(KEY_SKIPPED_TAG, tagName)
                    .putLong(KEY_SKIPPED_AT_MS, System.currentTimeMillis())
                    .apply();
        }
    }

    String status() {
        boolean fa = AppLocalization.isPersian();
        if (checking) return fa ? "در حال بررسی…" : "Checking…";
        ReleaseInfo info = latest;
        if (info != null && info.updateAvailable) {
            return fa ? ("نسخه جدید " + info.tagName + " موجود است!") : ("New version " + info.tagName + " available!");
        }
        return fa
                ? ("نسخه فعلی " + currentVersionName(activity) + " · گیت‌هاب")
                : ("Current " + currentVersionName(activity) + " · GitHub");
    }

    boolean showStartupNotes(Runnable after) {
        return false;
    }

    void foreground() {
        if (destroyed || !isAutoCheckEnabled()) return;
        ReleaseInfo cached = latest;
        if (cached != null && cached.updateAvailable && shouldShowPopupFor(cached)) {
            schedulePopup(cached);
        }
        long lastMs = prefs().getLong(KEY_LAST_CHECK_MS, 0L);
        if (System.currentTimeMillis() - lastMs >= AUTO_CHECK_COOLDOWN_MS) {
            check(false);
        }
    }

    void check(boolean manual) {
        if (destroyed || checking) return;
        checking = true;
        lastError = "";
        notifyStateChanged();
        final boolean showPopupIfNew = !manual;
        executor.execute(() -> {
            try {
                JSONObject release = fetchLatestReleaseJson();
                if (release == null) {
                    throw new IllegalStateException("NO_RELEASES");
                }
                ReleaseInfo parsed = parseRelease(activity, release, System.currentTimeMillis());
                saveCachedRelease(activity, parsed);
                latest = parsed;
                lastError = "";
                checking = false;
                main.post(() -> {
                    if (destroyed) return;
                    notifyStateChanged();
                    if (parsed.updateAvailable && (manual || (showPopupIfNew && shouldShowPopupFor(parsed)))) {
                        schedulePopup(parsed);
                    }
                });
            } catch (Exception error) {
                BridgeLog.error("github_update_check_failed", error);
                boolean fa = AppLocalization.isPersian();
                String msg;
                if ("NO_RELEASES".equals(error.getMessage())) {
                    msg = fa ? "هنوز هیچ انتشاری در گیت‌هاب ثبت نشده است." : "No GitHub releases published yet.";
                } else {
                    msg = fa
                            ? "امکان بررسی نسخه جدید از گیت‌هاب نبود؛ اتصال اینترنت را بررسی کنید."
                            : "Could not reach GitHub Releases; please check your internet connection.";
                }
                lastError = msg;
                checking = false;
                main.post(() -> {
                    if (!destroyed) notifyStateChanged();
                });
            }
        });
    }

    void pause() {}

    void destroy() {
        destroyed = true;
        executor.shutdownNow();
    }

    private SharedPreferences prefs() {
        return activity.getSharedPreferences(PREFS, Context.MODE_PRIVATE);
    }

    private void notifyStateChanged() {
        Runnable cb = onStateChanged;
        if (cb != null && !destroyed) {
            if (Looper.myLooper() == Looper.getMainLooper()) cb.run();
            else main.post(() -> { if (!destroyed) cb.run(); });
        }
    }

    private boolean shouldShowPopupFor(ReleaseInfo info) {
        if (info == null || !info.updateAvailable || popupShownThisSession) return false;
        SharedPreferences p = prefs();
        String skippedTag = p.getString(KEY_SKIPPED_TAG, "");
        long skippedAt = p.getLong(KEY_SKIPPED_AT_MS, 0L);
        if (info.tagName.equalsIgnoreCase(skippedTag)
                && (System.currentTimeMillis() - skippedAt) < POPUP_REMIND_COOLDOWN_MS) {
            return false;
        }
        return true;
    }

    private void schedulePopup(ReleaseInfo info) {
        main.postDelayed(() -> {
            if (destroyed || activity.isFinishing() || activity.isDestroyed()) return;
            if (idle != null && !idle.getAsBoolean()) return;
            Consumer<ReleaseInfo> cb = onPopupRequested;
            if (cb != null) {
                popupShownThisSession = true;
                cb.accept(info);
            }
        }, 450);
    }

    private static JSONObject fetchLatestReleaseJson() throws Exception {
        HttpResult latestRes = httpGet(LATEST_RELEASE_API);
        if (latestRes.status == 200 && !latestRes.body.isEmpty()) {
            return new JSONObject(latestRes.body);
        }
        // Fallback when repository only has pre-releases or non-latest tagged releases
        if (latestRes.status == 404) {
            HttpResult listRes = httpGet(ALL_RELEASES_API);
            if (listRes.status == 200 && !listRes.body.isEmpty()) {
                JSONArray arr = new JSONArray(listRes.body);
                if (arr.length() > 0) return arr.optJSONObject(0);
                return null;
            }
        }
        throw new IllegalStateException("HTTP " + latestRes.status);
    }

    private static final class HttpResult {
        final int status;
        final String body;
        HttpResult(int status, String body) { this.status = status; this.body = body; }
    }

    private static HttpResult httpGet(String urlString) throws Exception {
        HttpURLConnection conn = (HttpURLConnection) new URL(urlString).openConnection();
        try {
            conn.setRequestMethod("GET");
            conn.setConnectTimeout(10_000);
            conn.setReadTimeout(15_000);
            conn.setRequestProperty("Accept", "application/vnd.github+json");
            conn.setRequestProperty("User-Agent", "iTamas-Android-Updater");
            int status = conn.getResponseCode();
            InputStream stream = (status >= 200 && status < 400) ? conn.getInputStream() : conn.getErrorStream();
            ByteArrayOutputStream baos = new ByteArrayOutputStream();
            if (stream != null) {
                try (InputStream in = stream) {
                    byte[] buf = new byte[4096];
                    int n;
                    while ((n = in.read(buf)) >= 0) baos.write(buf, 0, n);
                }
            }
            return new HttpResult(status, new String(baos.toByteArray(), StandardCharsets.UTF_8).trim());
        } finally {
            conn.disconnect();
        }
    }

    private static ReleaseInfo parseRelease(Context context, JSONObject obj, long checkedAtMs) {
        String tag = obj.optString("tag_name", "").trim();
        String name = obj.optString("name", "").trim();
        if (name.isEmpty()) name = tag;
        String body = cleanReleaseNotes(obj.optString("body", ""));
        String htmlUrl = obj.optString("html_url", RELEASES_WEB_URL).trim();
        String publishedRaw = obj.optString("published_at", "").trim();
        String published = publishedRaw.length() >= 10 ? publishedRaw.substring(0, 10) : publishedRaw;

        String apkUrl = "";
        String apkName = "";
        long apkSize = 0L;
        JSONArray assets = obj.optJSONArray("assets");
        if (assets != null) {
            int bestScore = -1;
            for (int i = 0; i < assets.length(); i++) {
                JSONObject a = assets.optJSONObject(i);
                if (a == null) continue;
                String aName = a.optString("name", "").trim();
                String dlUrl = a.optString("browser_download_url", "").trim();
                if (!aName.toLowerCase(Locale.US).endsWith(".apk") || dlUrl.isEmpty()) continue;
                int score = 1;
                String low = aName.toLowerCase(Locale.US);
                if (low.contains("free")) score += 4;
                if (low.contains("android")) score += 2;
                if (low.contains("itamas")) score += 2;
                if (low.contains("client")) score -= 3;
                if (score > bestScore) {
                    bestScore = score;
                    apkUrl = dlUrl;
                    apkName = aName;
                    apkSize = a.optLong("size", 0L);
                }
            }
        }

        boolean newer = isNewerThanInstalled(context, tag, name);
        return new ReleaseInfo(tag, name, body, htmlUrl, apkUrl, apkName, apkSize, published, newer, checkedAtMs);
    }

    private static void saveCachedRelease(Context context, ReleaseInfo info) {
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit()
                .putLong(KEY_LAST_CHECK_MS, info.checkedAtMs)
                .putString(KEY_TAG, info.tagName)
                .putString(KEY_TITLE, info.title)
                .putString(KEY_NOTES, info.notes)
                .putString(KEY_HTML_URL, info.htmlUrl)
                .putString(KEY_APK_URL, info.apkDownloadUrl)
                .putString(KEY_APK_NAME, info.apkName)
                .putLong(KEY_APK_SIZE, info.apkSizeBytes)
                .putString(KEY_PUBLISHED, info.publishedDate)
                .apply();
    }

    private static ReleaseInfo loadCachedRelease(Context context) {
        SharedPreferences p = context.getSharedPreferences(PREFS, Context.MODE_PRIVATE);
        String tag = p.getString(KEY_TAG, "");
        if (tag == null || tag.isEmpty()) return null;
        String title = p.getString(KEY_TITLE, tag);
        String notes = p.getString(KEY_NOTES, "");
        String htmlUrl = p.getString(KEY_HTML_URL, RELEASES_WEB_URL);
        String apkUrl = p.getString(KEY_APK_URL, "");
        String apkName = p.getString(KEY_APK_NAME, "");
        long apkSize = p.getLong(KEY_APK_SIZE, 0L);
        String published = p.getString(KEY_PUBLISHED, "");
        long checkedAt = p.getLong(KEY_LAST_CHECK_MS, 0L);
        boolean newer = isNewerThanInstalled(context, tag, title);
        return new ReleaseInfo(tag, title, notes, htmlUrl, apkUrl, apkName, apkSize, published, newer, checkedAt);
    }

    static String currentVersionName(Context context) {
        try {
            PackageInfo pi = context.getPackageManager().getPackageInfo(context.getPackageName(), 0);
            return (pi.versionName == null || pi.versionName.isEmpty()) ? "1.0.0" : pi.versionName;
        } catch (Exception ignored) {
            return "1.0.0";
        }
    }

    static long currentVersionCode(Context context) {
        try {
            PackageInfo pi = context.getPackageManager().getPackageInfo(context.getPackageName(), 0);
            return AppInformation.buildNumber(pi);
        } catch (Exception ignored) {
            return 0L;
        }
    }

    static boolean isNewerThanInstalled(Context context, String remoteTag, String remoteTitle) {
        String installedName = currentVersionName(context);
        long installedCode = currentVersionCode(context);
        List<Integer> remoteNums = extractVersionNumbers(remoteTag);
        if (remoteNums.isEmpty()) remoteNums = extractVersionNumbers(remoteTitle);
        if (remoteNums.isEmpty()) return false;

        // If tag is a single integer like "v195" or "195", compare directly against versionCode
        if (remoteNums.size() == 1 && remoteNums.get(0) >= 50) {
            return remoteNums.get(0) > installedCode;
        }

        List<Integer> localNums = extractVersionNumbers(installedName);
        int maxLen = Math.max(remoteNums.size(), localNums.size());
        for (int i = 0; i < maxLen; i++) {
            int r = i < remoteNums.size() ? remoteNums.get(i) : 0;
            int l = i < localNums.size() ? localNums.get(i) : 0;
            if (r != l) return r > l;
        }
        return false;
    }

    private static List<Integer> extractVersionNumbers(String raw) {
        List<Integer> out = new ArrayList<>();
        if (raw == null || raw.isEmpty()) return out;
        // Prefer dotted semantic version (e.g. 1.1.6 or 2.0) first
        Matcher dotted = Pattern.compile("(\\d+(?:\\.\\d+)+)").matcher(raw);
        if (dotted.find()) {
            String[] parts = dotted.group(1).split("\\.");
            for (String p : parts) {
                try { out.add(Integer.parseInt(p)); } catch (Exception ignored) { }
            }
            return out;
        }
        // Fallback single integer tag (e.g. v195)
        Matcher single = Pattern.compile("\\b[vV]?(\\d+)\\b").matcher(raw);
        if (single.find()) {
            try { out.add(Integer.parseInt(single.group(1))); } catch (Exception ignored) { }
        }
        return out;
    }

    private static String cleanReleaseNotes(String body) {
        if (body == null) return "";
        String cleaned = body.replace("\r\n", "\n").replace("\r", "\n");
        cleaned = cleaned.replaceAll("(?m)^#{1,6}\\s*", "• ");
        cleaned = cleaned.replaceAll("\\*\\*(.+?)\\*\\*", "$1");
        cleaned = cleaned.replaceAll("__(.+?)__", "$1");
        cleaned = cleaned.replaceAll("`([^`]+)`", "$1");
        cleaned = cleaned.replaceAll("(?m)^[-*]\\s+", "• ");
        cleaned = cleaned.replaceAll("\n{3,}", "\n\n").trim();
        if (cleaned.length() > 1600) {
            cleaned = cleaned.substring(0, 1600) + "…";
        }
        return cleaned;
    }
}
