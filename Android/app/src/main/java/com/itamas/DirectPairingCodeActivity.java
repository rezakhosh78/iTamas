package com.itamas;

import android.app.Activity;
import android.app.AlertDialog;
import android.content.Intent;
import android.os.Bundle;
import android.text.InputFilter;
import android.text.InputType;
import android.view.Gravity;
import android.view.WindowManager;
import android.widget.EditText;
import android.widget.LinearLayout;
import android.widget.TextView;

/**
 * Fallback dialog launched from the Wireless Debugging notification.
 * Supports both 6-digit pairing code mode ("pair") and 5-digit direct connect port mode ("port").
 */
public final class DirectPairingCodeActivity extends Activity {
    static final String EXTRA_MODE = "mode";
    static final String MODE_PAIR = "pair";
    static final String MODE_PORT = "port";

    @Override protected void onCreate(Bundle savedInstanceState) {
        super.onCreate(savedInstanceState);
        String session = getIntent() == null ? null : getIntent().getStringExtra("session");
        String mode = getIntent() == null ? null : getIntent().getStringExtra(EXTRA_MODE);
        if (MODE_PORT.equals(mode)) {
            showPortDialog(session);
        } else {
            showPairDialog(session);
        }
    }

    private void showPairDialog(String session) {
        boolean fa = AppLocalization.isPersian();
        float d = getResources().getDisplayMetrics().density;
        LinearLayout container = new LinearLayout(this);
        container.setOrientation(LinearLayout.VERTICAL);
        int pad = Math.round(20 * d);
        container.setPadding(pad, Math.round(12 * d), pad, Math.round(4 * d));

        TextView hint = new TextView(this);
        hint.setText(fa
                ? "کد ۶ رقمی نمایش‌داده‌شده در بخش «Pair device with pairing code» را وارد کنید:"
                : "Enter the 6-digit pairing code shown in Wireless debugging:");
        hint.setTextSize(13f);
        container.addView(hint);

        EditText input = new EditText(this);
        input.setInputType(InputType.TYPE_CLASS_NUMBER);
        input.setHint("000000");
        input.setGravity(Gravity.CENTER);
        input.setTextSize(24f);
        input.setFilters(new InputFilter[]{new InputFilter.LengthFilter(6)});
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        lp.topMargin = Math.round(12 * d);
        container.addView(input, lp);

        AlertDialog dialog = new AlertDialog.Builder(this)
                .setTitle(fa ? "ورود کد جفت‌سازی" : "Enter pairing code")
                .setView(container)
                .setPositiveButton(fa ? "تأیید و اتصال" : "Pair", null)
                .setNeutralButton(fa ? "ورود پورت ۵ رقمی" : "Enter 5-digit port", (d1, w) -> showPortDialog(session))
                .setNegativeButton(android.R.string.cancel, (d1, w) -> finish())
                .setOnCancelListener(d1 -> finish())
                .create();

        dialog.setOnShowListener(d1 -> {
            input.requestFocus();
            if (dialog.getWindow() != null) {
                dialog.getWindow().setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_STATE_ALWAYS_VISIBLE);
            }
            dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener(v -> {
                String raw = input.getText() == null ? "" : input.getText().toString().trim();
                if (PairingCode.normalize(raw) == null) {
                    input.setError(fa ? "کد ۶ رقمی معتبر وارد کنید" : "Enter a valid 6-digit code");
                    return;
                }
                Intent forward = new Intent(this, DirectPairingService.class)
                        .setAction(DirectPairingService.REPLY)
                        .putExtra("session", session)
                        .putExtra(DirectPairingService.CODE_EXTRA, raw);
                try {
                    startForegroundService(forward);
                } catch (RuntimeException error) {
                    try { startService(forward); } catch (RuntimeException ignored) { }
                }
                dialog.dismiss();
                finish();
            });
        });
        dialog.show();
    }

    private void showPortDialog(String session) {
        boolean fa = AppLocalization.isPersian();
        float d = getResources().getDisplayMetrics().density;
        LinearLayout container = new LinearLayout(this);
        container.setOrientation(LinearLayout.VERTICAL);
        int pad = Math.round(20 * d);
        container.setPadding(pad, Math.round(12 * d), pad, Math.round(4 * d));

        TextView hint = new TextView(this);
        hint.setText(fa
                ? "پورت ۵ رقمی زیر بخش «IP address & Port» در صفحه Wireless debugging را وارد کنید (مثلاً 39421):"
                : "Enter the 5-digit port shown under IP address & Port in Wireless debugging (e.g. 39421):");
        hint.setTextSize(13f);
        container.addView(hint);

        EditText input = new EditText(this);
        input.setInputType(InputType.TYPE_CLASS_NUMBER);
        input.setHint("39421");
        input.setGravity(Gravity.CENTER);
        input.setTextSize(24f);
        input.setFilters(new InputFilter[]{new InputFilter.LengthFilter(21)});
        int lastPort = getSharedPreferences("direct_adb", MODE_PRIVATE).getInt("last_connect_port", -1);
        if (lastPort >= 1024 && lastPort <= 65535) {
            input.setText(String.valueOf(lastPort));
            input.selectAll();
        }
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT);
        lp.topMargin = Math.round(12 * d);
        container.addView(input, lp);

        AlertDialog dialog = new AlertDialog.Builder(this)
                .setTitle(fa ? "اتصال با پورت ۵ رقمی" : "Connect by 5-digit port")
                .setView(container)
                .setPositiveButton(fa ? "اتصال مستقیم" : "Connect", null)
                .setNegativeButton(android.R.string.cancel, (d1, w) -> finish())
                .setOnCancelListener(d1 -> finish())
                .create();

        dialog.setOnShowListener(d1 -> {
            input.requestFocus();
            if (dialog.getWindow() != null) {
                dialog.getWindow().setSoftInputMode(WindowManager.LayoutParams.SOFT_INPUT_STATE_ALWAYS_VISIBLE);
            }
            dialog.getButton(AlertDialog.BUTTON_POSITIVE).setOnClickListener(v -> {
                String raw = input.getText() == null ? "" : input.getText().toString().trim();
                int port = PairingCode.normalizePort(raw);
                if (port < 0) {
                    input.setError(fa ? "پورت ۵ رقمی معتبر وارد کنید (1024 تا 65535)" : "Enter a valid port (1024-65535)");
                    return;
                }
                Intent forward = new Intent(this, DirectPairingService.class)
                        .setAction(DirectPairingService.CONNECT_PORT)
                        .putExtra("session", session)
                        .putExtra(DirectPairingService.PORT_EXTRA, String.valueOf(port));
                try {
                    startForegroundService(forward);
                } catch (RuntimeException error) {
                    try { startService(forward); } catch (RuntimeException ignored) { }
                }
                dialog.dismiss();
                finish();
            });
        });
        dialog.show();
    }
}
