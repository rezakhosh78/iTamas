package com.itamas;

import android.app.Activity;
import android.content.Intent;
import android.content.res.ColorStateList;
import android.graphics.Color;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.telecom.Call;
import android.view.Gravity;
import android.view.View;
import android.widget.Button;
import android.widget.GridLayout;
import android.widget.LinearLayout;
import android.widget.TextView;

/** Dedicated full-screen Android call UI for incoming and local Keypad outgoing calls. */
public final class CallScreenActivity extends Activity {
    static final String EXTRA_CALL_ID = "com.itamas.SCREEN_CALL_ID";
    private static volatile CallScreenActivity activeInstance;

    static void dismissForRemoteCall() {
        CallScreenActivity current = activeInstance;
        if (current != null) {
            current.runOnUiThread(() -> {
                if (!current.isFinishing() && !CallRepository.isLocallyOwnedOnAndroid(current.callId)) {
                    current.finish();
                }
            });
        }
    }

    private final Handler handler = new Handler(Looper.getMainLooper());
    private final Runnable refresh = new Runnable() {
        @Override public void run() {
            updateCall();
            if (!isFinishing()) handler.postDelayed(this, 500);
        }
    };

    private String callId = "";
    private TextView title;
    private TextView subtitle;
    private TextView dtmfBanner;
    private LinearLayout ringingControls;
    private LinearLayout activeControls;
    private LinearLayout dtmfContainer;
    private Button muteBtn;
    private Button speakerBtn;
    private Button keypadBtn;
    private Button endBtn;
    private boolean keypadVisible = false;
    private String dtmfTyped = "";

    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        AppLocalization.initialize(this);
        getWindow().getDecorView().setLayoutDirection(
                AppLocalization.isPersian() ? View.LAYOUT_DIRECTION_RTL : View.LAYOUT_DIRECTION_LTR);
        setShowWhenLocked(true);
        setTurnScreenOn(true);
        activeInstance = this;
        callId = getIntent().getStringExtra(EXTRA_CALL_ID);
        if (callId == null || callId.isEmpty()) { finish(); return; }

        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setGravity(Gravity.CENTER_HORIZONTAL);
        root.setPadding(dp(24), dp(64), dp(24), dp(42));
        GradientDrawable bg = new GradientDrawable(
                GradientDrawable.Orientation.TOP_BOTTOM,
                new int[]{Color.rgb(9, 22, 46), Color.rgb(5, 12, 26)});
        root.setBackground(bg);

        title = new TextView(this);
        title.setTextColor(Color.WHITE);
        title.setTextSize(30);
        title.setTypeface(Typeface.DEFAULT_BOLD);
        title.setGravity(Gravity.CENTER);
        root.addView(title, new LinearLayout.LayoutParams(-1, -2));

        subtitle = new TextView(this);
        subtitle.setTextColor(Color.rgb(168, 192, 220));
        subtitle.setTextSize(16);
        subtitle.setGravity(Gravity.CENTER);
        LinearLayout.LayoutParams subLp = new LinearLayout.LayoutParams(-1, -2);
        subLp.topMargin = dp(10);
        root.addView(subtitle, subLp);

        dtmfBanner = new TextView(this);
        dtmfBanner.setTextColor(Color.rgb(125, 211, 252));
        dtmfBanner.setTextSize(20);
        dtmfBanner.setGravity(Gravity.CENTER);
        dtmfBanner.setVisibility(View.GONE);
        LinearLayout.LayoutParams dtmfBannerLp = new LinearLayout.LayoutParams(-1, -2);
        dtmfBannerLp.topMargin = dp(10);
        root.addView(dtmfBanner, dtmfBannerLp);

        View topSpacer = new View(this);
        root.addView(topSpacer, new LinearLayout.LayoutParams(-1, 0, 1f));

        dtmfContainer = buildDtmfPad();
        dtmfContainer.setVisibility(View.GONE);
        root.addView(dtmfContainer, new LinearLayout.LayoutParams(-1, -2));

        ringingControls = new LinearLayout(this);
        ringingControls.setOrientation(LinearLayout.HORIZONTAL);
        ringingControls.setGravity(Gravity.CENTER);
        Button answer = pillButton(AppLocalization.t("Accept"), Color.rgb(34, 197, 94), "answer");
        Button reject = pillButton(AppLocalization.t("Decline"), Color.rgb(239, 68, 68), "reject");
        LinearLayout.LayoutParams halfLp = new LinearLayout.LayoutParams(0, dp(58), 1f);
        halfLp.setMargins(dp(8), dp(12), dp(8), dp(12));
        ringingControls.addView(answer, halfLp);
        ringingControls.addView(reject, halfLp);
        root.addView(ringingControls, new LinearLayout.LayoutParams(-1, -2));

        activeControls = new LinearLayout(this);
        activeControls.setOrientation(LinearLayout.VERTICAL);
        activeControls.setGravity(Gravity.CENTER_HORIZONTAL);

        LinearLayout toolsRow = new LinearLayout(this);
        toolsRow.setOrientation(LinearLayout.HORIZONTAL);
        toolsRow.setGravity(Gravity.CENTER);

        muteBtn = actionChip(AppLocalization.isPersian() ? "بی‌صدا" : "Mute", () -> {
            iTamasInCallService.toggleLocalMicMute();
            handler.postDelayed(this::updateCall, 120);
        });
        keypadBtn = actionChip(AppLocalization.isPersian() ? "شماره‌گیر" : "Keypad", () -> {
            keypadVisible = !keypadVisible;
            dtmfContainer.setVisibility(keypadVisible ? View.VISIBLE : View.GONE);
            updateCall();
        });
        speakerBtn = actionChip(AppLocalization.isPersian() ? "بلندگو" : "Speaker", () -> {
            iTamasInCallService.toggleLocalSpeaker();
            handler.postDelayed(this::updateCall, 120);
        });

        LinearLayout.LayoutParams chipLp = new LinearLayout.LayoutParams(0, dp(52), 1f);
        chipLp.setMargins(dp(6), dp(8), dp(6), dp(16));
        toolsRow.addView(muteBtn, chipLp);
        toolsRow.addView(keypadBtn, chipLp);
        toolsRow.addView(speakerBtn, chipLp);
        activeControls.addView(toolsRow, new LinearLayout.LayoutParams(-1, -2));

        endBtn = pillButton(AppLocalization.isPersian() ? "پایان تماس" : AppLocalization.t("End"),
                Color.rgb(239, 68, 68), "end");
        LinearLayout.LayoutParams endLp = new LinearLayout.LayoutParams(-1, dp(58));
        endLp.topMargin = dp(8);
        activeControls.addView(endBtn, endLp);
        root.addView(activeControls, new LinearLayout.LayoutParams(-1, -2));

        setContentView(root);
        updateCall();
    }

    private LinearLayout buildDtmfPad() {
        LinearLayout wrap = new LinearLayout(this);
        wrap.setOrientation(LinearLayout.VERTICAL);
        wrap.setGravity(Gravity.CENTER);
        wrap.setPadding(0, dp(8), 0, dp(12));
        GridLayout grid = new GridLayout(this);
        grid.setColumnCount(3);
        grid.setRowCount(4);
        String[] keys = {"1","2","3","4","5","6","7","8","9","*","0","#"};
        for (String key : keys) {
            Button b = new Button(this);
            b.setText(key);
            b.setTextSize(20);
            b.setTextColor(Color.WHITE);
            b.setBackgroundTintList(ColorStateList.valueOf(Color.rgb(28, 46, 78)));
            b.setOnClickListener(v -> {
                dtmfTyped = (dtmfTyped + key);
                if (dtmfTyped.length() > 24) dtmfTyped = dtmfTyped.substring(dtmfTyped.length() - 24);
                dtmfBanner.setText(dtmfTyped);
                dtmfBanner.setVisibility(View.VISIBLE);
                new Thread(() -> CallRepository.execute(
                        getApplicationContext(),
                        new AgentCommand(java.util.UUID.randomUUID().toString(), "dtmf", callId, key)
                ), "itamas-local-dtmf").start();
            });
            GridLayout.LayoutParams lp = new GridLayout.LayoutParams();
            lp.width = dp(86);
            lp.height = dp(52);
            lp.setMargins(dp(6), dp(6), dp(6), dp(6));
            grid.addView(b, lp);
        }
        wrap.addView(grid, new LinearLayout.LayoutParams(-2, -2));
        return wrap;
    }

    @Override protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        setIntent(intent);
        callId = intent.getStringExtra(EXTRA_CALL_ID);
        updateCall();
    }

    @Override protected void onResume() {
        super.onResume();
        handler.removeCallbacks(refresh);
        handler.post(refresh);
    }

    @Override protected void onPause() {
        handler.removeCallbacks(refresh);
        super.onPause();
    }

    @Override protected void onDestroy() {
        if (activeInstance == this) activeInstance = null;
        super.onDestroy();
    }

    private void updateCall() {
        if (callId == null || callId.isEmpty()) { finish(); return; }
        int state = CallRepository.state(callId);
        if (state == -1 || state == Call.STATE_DISCONNECTED || state == Call.STATE_DISCONNECTING) {
            finish();
            return;
        }
        if (!CallRepository.isLocallyOwnedOnAndroid(callId)
                && RemoteAudioSessionRegistry.ownsCall(java.util.Collections.singletonList(callId))) {
            finish();
            return;
        }
        boolean ringing = "incoming".equals(TelecomStateMapper.toWireState(state));
        boolean dialing = state == Call.STATE_DIALING || state == Call.STATE_CONNECTING;
        String number = CallRepository.number(callId);
        title.setText(number.isEmpty()
                ? (ringing ? AppLocalization.t("iTamas Incoming Call") : AppLocalization.t("iTamas on call"))
                : number);
        if (ringing) {
            subtitle.setText(AppLocalization.isPersian()
                    ? "تماس ورودی · پاسخ روی اندروید یا آیفون"
                    : "Incoming call · Answer on Android or iPhone");
        } else if (dialing) {
            subtitle.setText(AppLocalization.isPersian() ? "در حال شماره‌گیری…" : "Calling…");
        } else {
            long connectAt = CallRepository.connectTimeMillis(callId);
            if (connectAt > 0L) {
                long sec = Math.max(0L, (System.currentTimeMillis() - connectAt) / 1000L);
                long mins = sec / 60L;
                long rem = sec % 60L;
                subtitle.setText(String.format(java.util.Locale.US, "%02d:%02d", mins, rem));
            } else {
                subtitle.setText(AppLocalization.isPersian() ? "در حال مکالمه روی اندروید" : "Active on Android");
            }
        }
        ringingControls.setVisibility(ringing ? View.VISIBLE : View.GONE);
        activeControls.setVisibility(ringing ? View.GONE : View.VISIBLE);
        if (!ringing) {
            boolean muted = iTamasInCallService.isLocalMicMuted();
            boolean spk = iTamasInCallService.isLocalSpeakerOn();
            muteBtn.setBackgroundTintList(ColorStateList.valueOf(
                    muted ? Color.rgb(234, 88, 12) : Color.rgb(30, 48, 82)));
            speakerBtn.setBackgroundTintList(ColorStateList.valueOf(
                    spk ? Color.rgb(37, 99, 235) : Color.rgb(30, 48, 82)));
            keypadBtn.setBackgroundTintList(ColorStateList.valueOf(
                    keypadVisible ? Color.rgb(37, 99, 235) : Color.rgb(30, 48, 82)));
        }
    }

    private Button pillButton(String text, int color, String action) {
        Button button = new Button(this);
        button.setText(text);
        button.setAllCaps(false);
        button.setTextSize(17);
        button.setTextColor(Color.WHITE);
        button.setBackgroundTintList(ColorStateList.valueOf(color));
        button.setOnClickListener(ignored -> {
            if ("answer".equals(action)) {
                CallRepository.markLocalAndroidOwned(callId);
                subtitle.setText(AppLocalization.isPersian() ? "در حال پاسخ روی اندروید…" : "Answering on Android…");
            } else {
                subtitle.setText(AppLocalization.t("It is being dealt with..."));
            }
            sendBroadcast(CallNotificationActionReceiver.actionIntent(this, callId, action));
        });
        return button;
    }

    private Button actionChip(String text, Runnable onClick) {
        Button button = new Button(this);
        button.setText(text);
        button.setAllCaps(false);
        button.setTextSize(14);
        button.setTextColor(Color.WHITE);
        button.setBackgroundTintList(ColorStateList.valueOf(Color.rgb(30, 48, 82)));
        button.setOnClickListener(ignored -> onClick.run());
        return button;
    }

    private int dp(int value) {
        return Math.round(getResources().getDisplayMetrics().density * value);
    }
}
