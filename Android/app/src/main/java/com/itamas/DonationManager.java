package com.itamas;

import android.app.Activity;
import android.content.Intent;
import android.net.Uri;

import java.util.function.Consumer;

/**
 * Handles voluntary donations directly via Coffeete without requiring a paid backend host.
 */
public final class DonationManager {
    public static final String WEBSITE_URL = "https://itamas.ir";
    public static final String GITHUB_URL = "https://github.com/rezakhosh78/iTamas";
    public static final String DONATE_PAGE_URL = "https://www.coffeete.ir/pingplas";
    public static final String DONATE_DISPLAY_URL = "coffeete.ir/pingplas";
    public static final String TELEGRAM_CHANNEL_ID = "@pingplas_channel";
    public static final String TELEGRAM_CHANNEL_URL = "https://t.me/pingplas_channel";
    public static final String APP_DONATE_SCHEME = "itamas";
    public static final String APP_DONATE_HOST = "donate";

    public void openDonationPage(Activity activity, Consumer<String> onError) {
        if (activity == null || activity.isFinishing() || activity.isDestroyed()) return;
        boolean fa = AppLocalization.isPersian();
        try {
            activity.startActivity(new Intent(Intent.ACTION_VIEW, Uri.parse(DONATE_PAGE_URL)));
        } catch (Exception err) {
            BridgeLog.error("donation_open_failed", err);
            if (onError != null) {
                onError.accept(fa
                        ? "مرورگر برای باز کردن صفحه حمایت کافیته یافت نشد."
                        : "No browser available to open the Coffeete donation page.");
            }
        }
    }

    public void destroy() {
        // No background network executor required for direct Coffeete link.
    }
}
