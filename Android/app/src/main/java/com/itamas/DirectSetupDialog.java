package com.itamas;

import android.app.Activity;
import android.app.AlertDialog;
import android.app.NotificationManager;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.graphics.Typeface;
import android.os.Build;
import android.provider.Settings;
import android.text.InputFilter;
import android.text.InputType;
import android.view.Gravity;
import android.view.WindowManager;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.TextView;
import android.widget.Toast;

final class DirectSetupDialog {
    static final int REQ_PAIRING_NOTIFICATIONS = 7414;
    private static String t(String s) { return AppLocalization.t(s); }

    /**
     * Starts Wireless Debugging pairing immediately (used by Setup Wizard & startup prompt):
     * ensures notification permission, launches DirectPairingService so the 6-digit code
     * notification appears in the shade, then opens Developer Options / Wireless Debugging.
     */
    static boolean startWirelessPairingNow(Activity activity) {
        if (activity == null || activity.isFinishing() || activity.isDestroyed()) return false;
        if (Build.VERSION.SDK_INT < 30) {
            show(activity, null);
            return false;
        }
        if (Build.VERSION.SDK_INT >= 33
                && activity.checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS)
                != PackageManager.PERMISSION_GRANTED) {
            activity.requestPermissions(new String[]{android.Manifest.permission.POST_NOTIFICATIONS},
                    REQ_PAIRING_NOTIFICATIONS);
            return false;
        }
        NotificationManager nm = activity.getSystemService(NotificationManager.class);
        if (nm != null && !nm.areNotificationsEnabled()) {
            try {
                activity.startActivity(new Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                        .putExtra(Settings.EXTRA_APP_PACKAGE, activity.getPackageName()));
            } catch (Exception ignored) { }
            return false;
        }
        try {
            ItamasBridgeManager manager = ItamasBridgeManager.get(activity);
            manager.pauseDirectChannelForWirelessSettings();
            activity.getSharedPreferences("direct_adb", 0).edit()
                    .putBoolean("pairing_in_progress", true).apply();
            manager.setPrivilegeChannel(PrivilegeChannelPreference.Channel.ADB);
            Intent svc = new Intent(activity, DirectPairingService.class)
                    .setAction(DirectPairingService.BEGIN);
            if (Build.VERSION.SDK_INT >= 26) activity.startForegroundService(svc);
            else activity.startService(svc);
            // Give DirectPairingService 220ms to post the pairing-code notification cleanly
            // before transitioning to Developer Options / Wireless Debugging.
            new android.os.Handler(android.os.Looper.getMainLooper()).postDelayed(() -> {
                if (!activity.isFinishing() && !activity.isDestroyed()) {
                    try { openWirelessDebuggingSettings(activity); }
                    catch (Exception fallback) {
                        try { activity.startActivity(new Intent(Settings.ACTION_SETTINGS)); }
                        catch (Exception ignored) { }
                    }
                }
            }, 220L);
            return true;
        } catch (Exception error) {
            activity.getSharedPreferences("direct_adb", 0).edit()
                    .putBoolean("pairing_in_progress", false).apply();
            ItamasBridgeManager.get(activity).resumeDirectChannelAfterWirelessSettings();
            show(activity, null);
            return false;
        }
    }
    static void show(Activity activity) { show(activity, null); }
    static void show(Activity activity, Runnable dismissed) {
        if (Build.VERSION.SDK_INT < 30) {
            AlertDialog unsupported = new AlertDialog.Builder(activity)
                    .setMessage(t("Direct wireless setup requires Android 11 or newer."))
                    .setPositiveButton(android.R.string.ok, null).create();
            unsupported.setOnShowListener(ignored -> applyPersianTypeface(activity, unsupported));
            unsupported.show();
            return;
        }
        boolean fa = AppLocalization.isPersian();
        AlertDialog dialog = new AlertDialog.Builder(activity)
                .setTitle(t("Audio bridge setup"))
                .setMessage(t("1. Tap Start pairing, then open Wireless debugging from Developer options.\n2. Open Pair device with pairing code. Keep that window open.\n3. Pull down notifications and enter the six-digit code in the iTamas notification.\nTo keep the audio bridge running after Wi-Fi is turned off, iTamas enables USB debugging. You can turn it off later in Developer options."))
                .setPositiveButton(t("Start pairing"), null)
                .setNeutralButton(fa ? "اتصال با پورت ۵ رقمی" : "Connect by Port", null)
                .setNegativeButton(android.R.string.cancel, null)
                .setOnDismissListener(d -> { if (dismissed != null && !activity.isFinishing()) dismissed.run(); })
                .create();
        dialog.setOnShowListener(d -> {
            applyPersianTypeface(activity, dialog);
            dialog.getButton(AlertDialog.BUTTON_NEUTRAL).setOnClickListener(v -> {
                dialog.dismiss();
                showManualPortDialog(activity, dismissed);
            });
            dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener(v -> {
                if (Build.VERSION.SDK_INT >= 33 && activity.checkSelfPermission(android.Manifest.permission.POST_NOTIFICATIONS)
                        != PackageManager.PERMISSION_GRANTED) {
                    activity.requestPermissions(new String[]{android.Manifest.permission.POST_NOTIFICATIONS}, 7413);
                    dialog.setMessage(t("Allow notifications, then tap Start pairing again.")); return;
                }
                if (!activity.getSystemService(NotificationManager.class).areNotificationsEnabled()) {
                    activity.startActivity(new Intent(Settings.ACTION_APP_NOTIFICATION_SETTINGS)
                            .putExtra(Settings.EXTRA_APP_PACKAGE, activity.getPackageName())); return;
                }
                try {
                    ItamasBridgeManager manager = ItamasBridgeManager.get(activity);
                    manager.pauseDirectChannelForWirelessSettings();
                    activity.getSharedPreferences("direct_adb", 0).edit()
                            .putBoolean("pairing_in_progress", true).apply();
                    // The pairing flow owns its shell bridge even on upgrades whose saved
                    // preference still points at an external iTamas installation.
                    manager.setPrivilegeChannel(PrivilegeChannelPreference.Channel.ADB);
                    activity.startForegroundService(new Intent(activity, DirectPairingService.class)
                            .setAction(DirectPairingService.BEGIN));
                    // The notification owns pairing from here. Close the setup sheet
                    // so Back from Settings returns to iTamas without reopening it.
                    dialog.dismiss();
                    openWirelessDebuggingSettings(activity);
                    // The ongoing notification keeps the pairing code available in Settings.
                } catch (Exception error) {
                    activity.getSharedPreferences("direct_adb", 0).edit()
                            .putBoolean("pairing_in_progress", false).apply();
                    ItamasBridgeManager.get(activity).resumeDirectChannelAfterWirelessSettings();
                    if (dialog.isShowing()) dialog.setMessage(t(
                            "Could not start pairing notification. Check notification access and retry."));
                }
            });
        });
        dialog.show();
    }

    static void showManualPortDialog(Activity activity, Runnable dismissed) {
        boolean fa = AppLocalization.isPersian();
        float d = activity.getResources().getDisplayMetrics().density;
        LinearLayout container = new LinearLayout(activity);
        container.setOrientation(LinearLayout.VERTICAL);
        int pad = Math.round(20 * d);
        container.setPadding(pad, Math.round(12 * d), pad, Math.round(4 * d));

        TextView msg = new TextView(activity);
        msg.setText(fa
                ? "اگر قبلاً جفت‌سازی با کد ۶ رقمی را انجام داده‌اید و اتصال خودکار برقرار نشد، پورت ۵ رقمی زیر بخش «IP address & Port» در صفحه Wireless debugging را وارد کنید:"
                : "If you already paired with the 6-digit code and auto-connect did not find the service, enter the 5-digit port shown under IP address & Port in Wireless debugging:");
        msg.setTextSize(13f);
        container.addView(msg);

        EditText portInput = new EditText(activity);
        portInput.setInputType(InputType.TYPE_CLASS_NUMBER);
        portInput.setHint("39421");
        portInput.setGravity(Gravity.CENTER);
        portInput.setTextSize(24f);
        portInput.setFilters(new InputFilter[]{new InputFilter.LengthFilter(21)});
        int savedPort = activity.getSharedPreferences("direct_adb", 0).getInt("last_connect_port", -1);
        if (savedPort >= 1024 && savedPort <= 65535) {
            portInput.setText(String.valueOf(savedPort));
            portInput.selectAll();
        }
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        lp.topMargin = Math.round(12 * d);
        container.addView(portInput, lp);

        TextView statusView = new TextView(activity);
        statusView.setTextSize(12f);
        LinearLayout.LayoutParams slp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        slp.topMargin = Math.round(8 * d);
        container.addView(statusView, slp);

        AlertDialog dialog = new AlertDialog.Builder(activity)
                .setTitle(fa ? "اتصال دستی با پورت ۵ رقمی" : "Connect by 5-digit Port")
                .setView(container)
                .setPositiveButton(fa ? "اتصال مستقیم" : "Connect", null)
                .setNeutralButton(fa ? "باز کردن تنظیمات توسعه‌دهنده" : "Developer options", null)
                .setNegativeButton(android.R.string.cancel, null)
                .setOnDismissListener(ignored -> { if (dismissed != null && !activity.isFinishing()) dismissed.run(); })
                .create();

        dialog.setOnShowListener(ignored -> {
            applyPersianTypeface(activity, dialog);
            portInput.requestFocus();
            if (dialog.getWindow() != null) {
                dialog.getWindow().setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_STATE_ALWAYS_VISIBLE);
            }
            dialog.getButton(AlertDialog.BUTTON_NEUTRAL).setOnClickListener(v -> openWirelessDebuggingSettings(activity));
            dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener(v -> {
                String raw = portInput.getText() == null ? "" : portInput.getText().toString().trim();
                int port = PairingCode.normalizePort(raw);
                if (port < 0) {
                    portInput.setError(fa ? "پورت ۵ رقمی معتبر وارد کنید (مثلاً 39421)" : "Enter a valid port (1024-65535)");
                    return;
                }
                v.setEnabled(false);
                statusView.setText(fa ? "در حال اتصال مستقیم به پورت " + port + "…" : "Connecting directly to port " + port + "…");
                ItamasBridgeManager.get(activity).connectDirectPort(port, resultMsg -> {
                    if (activity.isFinishing()) return;
                    if ("Connected".equals(resultMsg)) {
                        Toast.makeText(activity, fa ? "پل صوتی مستقیم با موفقیت متصل شد!" : "Direct audio bridge connected!", Toast.LENGTH_LONG).show();
                        if (dialog.isShowing()) dialog.dismiss();
                    } else {
                        v.setEnabled(true);
                        statusView.setText(resultMsg);
                    }
                });
            });
        });
        dialog.show();
    }

    private static void applyPersianTypeface(Activity activity, AlertDialog dialog) {
        if (!AppLocalization.isPersian() || dialog.getWindow() == null) return;
        try {
            Typeface regular = Typeface.createFromAsset(activity.getAssets(), "fonts/Vazirmatn-Regular.ttf");
            Typeface bold = Typeface.createFromAsset(activity.getAssets(), "fonts/Vazirmatn-Bold.ttf");
            applyPersianTypeface(dialog.getWindow().getDecorView(), regular, bold);
        } catch (RuntimeException ignored) { }
    }

    private static void applyPersianTypeface(android.view.View view, Typeface regular, Typeface bold) {
        if (view instanceof android.widget.TextView text) {
            CharSequence value = text.getText();
            boolean containsPersian = false;
            for (int index = 0; value != null && index < value.length(); index++) {
                char character = value.charAt(index);
                if ((character >= '\u0600' && character <= '\u06FF')
                        || (character >= '\u0750' && character <= '\u077F')
                        || (character >= '\u08A0' && character <= '\u08FF')) {
                    containsPersian = true;
                    break;
                }
            }
            if (containsPersian) text.setTypeface(text.getTypeface() != null && text.getTypeface().isBold()
                    ? bold : regular);
        }
        if (view instanceof android.view.ViewGroup group) {
            for (int index = 0; index < group.getChildCount(); index++) {
                applyPersianTypeface(group.getChildAt(index), regular, bold);
            }
        }
    }

    private static void openWirelessDebuggingSettings(Activity activity) {
        // Opening private Settings fragments or QS tile preferences on some
        // OEMs creates a broken back stack. The public Developer options
        // action leaves normal Settings navigation and Back intact.
        activity.startActivity(new Intent(Settings.ACTION_APPLICATION_DEVELOPMENT_SETTINGS));
    }

}
