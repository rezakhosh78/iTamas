package com.itamas;

import android.app.Activity;
import android.app.AlertDialog;
import android.app.NotificationManager;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.graphics.Typeface;
import android.os.Build;
import android.provider.Settings;

final class DirectSetupDialog {
    private static String t(String s) { return AppLocalization.t(s); }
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
        AlertDialog dialog = new AlertDialog.Builder(activity)
                .setTitle(t("Audio bridge setup"))
                .setMessage(t("1. Tap Start pairing, then open Wireless debugging from Developer options.\n2. Open Pair device with pairing code. Keep that window open.\n3. Pull down notifications and enter the six-digit code in the iTamas notification.\nTo keep the audio bridge running after Wi-Fi is turned off, iTamas enables USB debugging. You can turn it off later in Developer options."))
                .setPositiveButton(t("Start pairing"), null)
                .setNegativeButton(android.R.string.cancel, null)
                .setOnDismissListener(d -> { if (dismissed != null && !activity.isFinishing()) dismissed.run(); })
                .create();
        dialog.setOnShowListener(d -> {
            applyPersianTypeface(activity, dialog);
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
