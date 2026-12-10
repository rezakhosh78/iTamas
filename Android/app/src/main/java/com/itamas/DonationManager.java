package com.itamas;

import android.app.Activity;
import android.content.Intent;
import android.net.Uri;
import android.os.Handler;
import android.os.Looper;

import org.json.JSONObject;

import java.io.ByteArrayOutputStream;
import java.io.InputStream;
import java.io.OutputStream;
import java.net.HttpURLConnection;
import java.net.URL;
import java.nio.charset.StandardCharsets;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.function.Consumer;

/**
 * Handles voluntary custom-amount TetraPay donations via the official iTamas server
 * (keeps the TetraPay API key exclusively server-side).
 */
public final class DonationManager {
    public static final String WEBSITE_URL = "https://itamas.ir";
    public static final String GITHUB_URL = "https://github.com/rezakhosh78/iTamas";
    public static final String DONATE_PAGE_URL = WEBSITE_URL + "/donate.php";
    public static final String DONATE_API_URL = WEBSITE_URL + "/donate_api.php";
    public static final String SUPPORT_TELEGRAM_ID = "@itamas_sup";
    public static final String SUPPORT_TELEGRAM_URL = "https://t.me/itamas_sup";
    public static final String APP_DONATE_SCHEME = "itamas";
    public static final String APP_DONATE_HOST = "donate";
    public static final long MIN_DONATION_TOMAN = 10_000L;
    public static final long MAX_DONATION_TOMAN = 100_000_000L;

    private final Handler main = new Handler(Looper.getMainLooper());
    private final ExecutorService executor = Executors.newSingleThreadExecutor();
    private volatile boolean destroyed = false;

    public void startDonation(
            Activity activity,
            long amountToman,
            String donorName,
            String note,
            Runnable onLaunched,
            Consumer<String> onError) {
        if (destroyed) return;
        boolean fa = AppLocalization.isPersian();
        if (amountToman < MIN_DONATION_TOMAN) {
            postError(onError, fa
                    ? "حداقل مبلغ حمایت مالی ۱۰,۰۰۰ تومان است."
                    : "Minimum donation amount is 10,000 Toman.");
            return;
        }
        if (amountToman > MAX_DONATION_TOMAN) {
            postError(onError, fa
                    ? "حداکثر مبلغ قابل پرداخت در هر تراکنش ۱۰۰,۰۰۰,۰۰۰ تومان است."
                    : "Maximum amount per transaction is 100,000,000 Toman.");
            return;
        }
        executor.execute(() -> {
            try {
                JSONObject req = new JSONObject();
                req.put("action", "create_donation");
                req.put("amount_toman", amountToman);
                req.put("donor_name", donorName == null ? "" : donorName.trim());
                req.put("note", note == null ? "" : note.trim());
                req.put("source", "app");

                JSONObject resp = postJson(DONATE_API_URL, req);
                if (!resp.optBoolean("ok", false)) {
                    String err = resp.optString("error", fa
                            ? "خطا در ایجاد لینک پرداخت تتراپی."
                            : "Could not create TetraPay donation link.");
                    postError(onError, err);
                    return;
                }
                String paymentUrl = resp.optString("payment_url", "");
                if (paymentUrl.isEmpty()) {
                    postError(onError, fa
                            ? "لینک پرداخت از سرور دریافت نشد."
                            : "Payment URL missing from server response.");
                    return;
                }
                main.post(() -> {
                    if (destroyed || activity == null || activity.isFinishing() || activity.isDestroyed()) return;
                    try {
                        activity.startActivity(new Intent(Intent.ACTION_VIEW, Uri.parse(paymentUrl)));
                        if (onLaunched != null) onLaunched.run();
                    } catch (Exception err) {
                        if (onError != null) onError.accept(fa
                                ? "مرورگر برای باز کردن صفحه پرداخت تتراپی یافت نشد."
                                : "No browser available to open TetraPay checkout.");
                    }
                });
            } catch (Exception error) {
                BridgeLog.error("donation_create_failed", error);
                postError(onError, fa
                        ? "خطا در اتصال به سرور پرداخت؛ لطفاً اینترنت گوشی را بررسی کنید."
                        : "Could not reach donation server; please check your internet connection.");
            }
        });
    }

    public void destroy() {
        destroyed = true;
        executor.shutdownNow();
    }

    private void postError(Consumer<String> onError, String message) {
        if (onError != null && !destroyed) {
            main.post(() -> { if (!destroyed) onError.accept(message); });
        }
    }

    private static JSONObject postJson(String urlString, JSONObject payload) throws Exception {
        HttpURLConnection conn = (HttpURLConnection) new URL(urlString).openConnection();
        try {
            conn.setRequestMethod("POST");
            conn.setConnectTimeout(12_000);
            conn.setReadTimeout(20_000);
            conn.setDoOutput(true);
            conn.setRequestProperty("Content-Type", "application/json; charset=utf-8");
            conn.setRequestProperty("Accept", "application/json");
            conn.setRequestProperty("User-Agent", "iTamas-Android-Free");
            byte[] body = payload.toString().getBytes(StandardCharsets.UTF_8);
            try (OutputStream out = conn.getOutputStream()) {
                out.write(body);
            }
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
            String text = new String(baos.toByteArray(), StandardCharsets.UTF_8).trim();
            if (text.isEmpty()) throw new IllegalStateException("HTTP " + status);
            return new JSONObject(text);
        } finally {
            conn.disconnect();
        }
    }
}
