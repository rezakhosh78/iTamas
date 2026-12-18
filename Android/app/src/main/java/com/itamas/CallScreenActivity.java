package com.itamas;

import android.Manifest;
import android.animation.ObjectAnimator;
import android.animation.ValueAnimator;
import android.app.Activity;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.database.Cursor;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.LinearGradient;
import android.graphics.Paint;
import android.graphics.Path;
import android.graphics.RadialGradient;
import android.graphics.Rect;
import android.graphics.RectF;
import android.graphics.Shader;
import android.graphics.Typeface;
import android.graphics.drawable.Drawable;
import android.graphics.drawable.GradientDrawable;
import android.graphics.drawable.LayerDrawable;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.provider.ContactsContract;
import android.telecom.Call;
import android.text.TextUtils;
import android.view.Gravity;
import android.view.HapticFeedbackConstants;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewGroup;
import android.view.WindowManager;
import android.view.animation.AccelerateDecelerateInterpolator;
import android.widget.FrameLayout;
import android.widget.GridLayout;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.TextView;

/**
 * Modern iOS 27 Liquid Glass full-screen Android call UI for incoming and local Keypad calls.
 */
public final class CallScreenActivity extends Activity {
    private static final java.util.concurrent.ExecutorService tones =
            java.util.concurrent.Executors.newSingleThreadExecutor(r -> new Thread(r, "itamas-local-dtmf"));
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
    private String lastLookedUpNumber = "";
    private String resolvedContactName = "";
    private Typeface fontRegular;
    private Typeface fontBold;

    private LiquidGlassBackdropView backdropView;
    private TextView avatarText;
    private FrameLayout avatarBadge;
    private TextView titleView;
    private TextView numberSubtitle;
    private LinearLayout statusPill;
    private View statusDot;
    private TextView statusLabel;
    private TextView dtmfBanner;

    private LinearLayout ringingControls;
    private LinearLayout activeControls;
    private LinearLayout dtmfContainer;
    private View acceptPulseRing;
    private ObjectAnimator acceptPulseAnim;

    private GlassActionButton muteButton;
    private GlassActionButton keypadButton;
    private GlassActionButton speakerButton;

    private boolean keypadVisible = false;
    private String dtmfTyped = "";

    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        AppLocalization.initialize(this);
        loadFonts();
        configureImmersiveWindow();
        getWindow().getDecorView().setLayoutDirection(
                AppLocalization.isPersian() ? View.LAYOUT_DIRECTION_RTL : View.LAYOUT_DIRECTION_LTR);
        setShowWhenLocked(true);
        setTurnScreenOn(true);
        activeInstance = this;
        callId = getIntent().getStringExtra(EXTRA_CALL_ID);
        if (callId == null || callId.isEmpty()) { finish(); return; }

        FrameLayout outer = new FrameLayout(this);
        backdropView = new LiquidGlassBackdropView(this);
        outer.addView(backdropView, new FrameLayout.LayoutParams(-1, -1));

        LinearLayout content = new LinearLayout(this);
        content.setOrientation(LinearLayout.VERTICAL);
        content.setGravity(Gravity.CENTER_HORIZONTAL);
        content.setPadding(dp(24), dp(72), dp(24), dp(44));

        // 1. Live Status / Timer Frosted Glass Capsule (top, iOS 27 style)
        statusPill = new LinearLayout(this);
        statusPill.setOrientation(LinearLayout.HORIZONTAL);
        statusPill.setGravity(Gravity.CENTER_VERTICAL);
        statusPill.setPadding(dp(14), dp(7), dp(14), dp(7));
        statusPill.setBackground(liquidGlassPill(Color.argb(38, 255, 255, 255), Color.argb(72, 255, 255, 255), 999));

        statusDot = new View(this);
        GradientDrawable dotBg = new GradientDrawable();
        dotBg.setShape(GradientDrawable.OVAL);
        dotBg.setColor(Color.rgb(52, 211, 153));
        statusDot.setBackground(dotBg);
        LinearLayout.LayoutParams dotLp = new LinearLayout.LayoutParams(dp(8), dp(8));
        dotLp.setMarginEnd(dp(8));
        statusPill.addView(statusDot, dotLp);

        statusLabel = new TextView(this);
        statusLabel.setTextColor(Color.argb(238, 241, 245, 249));
        statusLabel.setTextSize(13.5f);
        statusLabel.setTypeface(fontBold);
        statusPill.addView(statusLabel);
        content.addView(statusPill, new LinearLayout.LayoutParams(-2, -2));

        // 2. Caller Frosted Glass Monogram Avatar
        avatarBadge = new FrameLayout(this);
        avatarBadge.setBackground(liquidGlassCircle(
                Color.argb(54, 255, 255, 255),
                Color.argb(24, 148, 163, 184),
                Color.argb(110, 255, 255, 255)));
        avatarBadge.setElevation(dp(8));
        avatarText = new TextView(this);
        avatarText.setTextColor(Color.WHITE);
        avatarText.setTextSize(34);
        avatarText.setTypeface(fontBold);
        avatarText.setGravity(Gravity.CENTER);
        avatarBadge.addView(avatarText, new FrameLayout.LayoutParams(-1, -1));
        LinearLayout.LayoutParams avLp = new LinearLayout.LayoutParams(dp(92), dp(92));
        avLp.topMargin = dp(28);
        content.addView(avatarBadge, avLp);

        // 3. Large Caller Name / Number Title
        titleView = new TextView(this);
        titleView.setTextColor(Color.WHITE);
        titleView.setTextSize(31);
        titleView.setTypeface(fontBold);
        titleView.setGravity(Gravity.CENTER);
        titleView.setMaxLines(2);
        titleView.setEllipsize(TextUtils.TruncateAt.END);
        titleView.setShadowLayer(12f, 0f, 3f, Color.argb(90, 0, 0, 0));
        LinearLayout.LayoutParams titleLp = new LinearLayout.LayoutParams(-1, -2);
        titleLp.topMargin = dp(18);
        content.addView(titleView, titleLp);

        // 4. Secondary Phone Number (shown cleanly when Contact Name matched)
        numberSubtitle = new TextView(this);
        numberSubtitle.setTextColor(Color.argb(185, 226, 232, 240));
        numberSubtitle.setTextSize(16);
        numberSubtitle.setTypeface(fontRegular);
        numberSubtitle.setGravity(Gravity.CENTER);
        numberSubtitle.setTextDirection(View.TEXT_DIRECTION_LTR);
        numberSubtitle.setVisibility(View.GONE);
        LinearLayout.LayoutParams numLp = new LinearLayout.LayoutParams(-1, -2);
        numLp.topMargin = dp(6);
        content.addView(numberSubtitle, numLp);

        // 5. Typed DTMF Frosted Pill
        dtmfBanner = new TextView(this);
        dtmfBanner.setTextColor(Color.WHITE);
        dtmfBanner.setTextSize(22);
        dtmfBanner.setTypeface(fontBold);
        dtmfBanner.setGravity(Gravity.CENTER);
        dtmfBanner.setTextDirection(View.TEXT_DIRECTION_LTR);
        dtmfBanner.setPadding(dp(18), dp(8), dp(18), dp(8));
        dtmfBanner.setBackground(liquidGlassPill(Color.argb(38, 255, 255, 255), Color.argb(75, 255, 255, 255), 18));
        dtmfBanner.setVisibility(View.GONE);
        LinearLayout.LayoutParams dtmfBannerLp = new LinearLayout.LayoutParams(-2, -2);
        dtmfBannerLp.topMargin = dp(14);
        content.addView(dtmfBanner, dtmfBannerLp);

        View topSpacer = new View(this);
        content.addView(topSpacer, new LinearLayout.LayoutParams(-1, 0, 1f));

        // 6. iOS 27 Circular Glass DTMF Pad (hidden until Keypad tapped)
        dtmfContainer = buildDtmfPad();
        dtmfContainer.setVisibility(View.GONE);
        content.addView(dtmfContainer, new LinearLayout.LayoutParams(-1, -2));

        // 7. Incoming Call Dual Circular Liquid Glass Controls
        ringingControls = buildRingingControls();
        content.addView(ringingControls, new LinearLayout.LayoutParams(-1, -2));

        // 8. Active / Outgoing Call Controls (iOS 27 Glass Action Circles + Red End Circle)
        activeControls = buildActiveControls();
        content.addView(activeControls, new LinearLayout.LayoutParams(-1, -2));

        outer.addView(content, new FrameLayout.LayoutParams(-1, -1));
        setContentView(outer);
        updateCall();
    }

    private void configureImmersiveWindow() {
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_DRAWS_SYSTEM_BAR_BACKGROUNDS);
        getWindow().setStatusBarColor(Color.TRANSPARENT);
        getWindow().setNavigationBarColor(Color.TRANSPARENT);
        if (Build.VERSION.SDK_INT >= 30) {
            getWindow().setDecorFitsSystemWindows(false);
        } else {
            getWindow().getDecorView().setSystemUiVisibility(
                    View.SYSTEM_UI_FLAG_LAYOUT_STABLE
                            | View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN
                            | View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION);
        }
    }

    private void loadFonts() {
        try {
            fontRegular = Typeface.createFromAsset(getAssets(), "fonts/Vazirmatn-Regular.ttf");
            fontBold = Typeface.createFromAsset(getAssets(), "fonts/Vazirmatn-Bold.ttf");
        } catch (Throwable ignored) {
            fontRegular = Typeface.DEFAULT;
            fontBold = Typeface.DEFAULT_BOLD;
        }
    }

    private LinearLayout buildRingingControls() {
        boolean fa = AppLocalization.isPersian();
        LinearLayout row = new LinearLayout(this);
        row.setOrientation(LinearLayout.HORIZONTAL);
        row.setLayoutDirection(View.LAYOUT_DIRECTION_LTR);
        row.setGravity(Gravity.CENTER);
        row.setPadding(dp(12), dp(10), dp(12), dp(12));

        // Decline (Red Circular Handset)
        LinearLayout declineCol = new LinearLayout(this);
        declineCol.setOrientation(LinearLayout.VERTICAL);
        declineCol.setGravity(Gravity.CENTER_HORIZONTAL);
        FrameLayout declineCircle = buildCallCircle(
                Color.rgb(255, 69, 58), Color.rgb(215, 32, 42), 135f, () -> dispatchCallAction("reject"));
        declineCol.addView(declineCircle, new LinearLayout.LayoutParams(dp(78), dp(78)));
        TextView declineLbl = controlCaption(fa ? "رد تماس" : AppLocalization.t("Decline"));
        declineCol.addView(declineLbl, topMarginParams(10));

        // Accept (Emerald Circular Handset with subtle breathing pulse ring)
        LinearLayout acceptCol = new LinearLayout(this);
        acceptCol.setOrientation(LinearLayout.VERTICAL);
        acceptCol.setGravity(Gravity.CENTER_HORIZONTAL);
        FrameLayout acceptWrap = new FrameLayout(this);
        acceptPulseRing = new View(this);
        GradientDrawable pulseBg = new GradientDrawable();
        pulseBg.setShape(GradientDrawable.OVAL);
        pulseBg.setColor(Color.argb(65, 52, 211, 102));
        acceptPulseRing.setBackground(pulseBg);
        acceptWrap.addView(acceptPulseRing, new FrameLayout.LayoutParams(dp(78), dp(78), Gravity.CENTER));
        FrameLayout acceptCircle = buildCallCircle(
                Color.rgb(52, 211, 102), Color.rgb(22, 163, 74), 0f, () -> dispatchCallAction("answer"));
        acceptWrap.addView(acceptCircle, new FrameLayout.LayoutParams(dp(78), dp(78), Gravity.CENTER));
        acceptCol.addView(acceptWrap, new LinearLayout.LayoutParams(dp(96), dp(96)));
        TextView acceptLbl = controlCaption(fa ? "پاسخ" : AppLocalization.t("Accept"));
        acceptCol.addView(acceptLbl, topMarginParams(2));

        // Align decline circle vertically with acceptWrap center
        LinearLayout.LayoutParams decWrapLp = new LinearLayout.LayoutParams(0, -2, 1f);
        decWrapLp.topMargin = dp(9);
        row.addView(declineCol, decWrapLp);
        row.addView(acceptCol, new LinearLayout.LayoutParams(0, -2, 1f));
        return row;
    }

    private LinearLayout buildActiveControls() {
        boolean fa = AppLocalization.isPersian();
        LinearLayout container = new LinearLayout(this);
        container.setOrientation(LinearLayout.VERTICAL);
        container.setGravity(Gravity.CENTER_HORIZONTAL);

        // Frosted Glass Dock holding the 3 circular action controls
        LinearLayout toolsDock = new LinearLayout(this);
        toolsDock.setOrientation(LinearLayout.HORIZONTAL);
        toolsDock.setLayoutDirection(View.LAYOUT_DIRECTION_LTR);
        toolsDock.setGravity(Gravity.CENTER);
        toolsDock.setPadding(dp(14), dp(18), dp(14), dp(16));
        toolsDock.setBackground(liquidGlassPill(Color.argb(26, 255, 255, 255), Color.argb(58, 255, 255, 255), 32));

        muteButton = new GlassActionButton(fa ? "بی‌صدا" : "Mute", CallControlIconView.ICON_MUTE, () -> {
            iTamasInCallService.toggleLocalMicMute();
            handler.postDelayed(this::updateCall, 120);
        });
        keypadButton = new GlassActionButton(fa ? "شماره‌گیر" : "Keypad", CallControlIconView.ICON_KEYPAD, () -> {
            keypadVisible = !keypadVisible;
            dtmfContainer.setVisibility(keypadVisible ? View.VISIBLE : View.GONE);
            avatarBadge.setVisibility(keypadVisible ? View.GONE : View.VISIBLE);
            updateCall();
        });
        speakerButton = new GlassActionButton(fa ? "بلندگو" : "Speaker", CallControlIconView.ICON_SPEAKER, () -> {
            iTamasInCallService.toggleLocalSpeaker();
            handler.postDelayed(this::updateCall, 120);
        });

        LinearLayout.LayoutParams itemLp = new LinearLayout.LayoutParams(0, -2, 1f);
        toolsDock.addView(muteButton.root, itemLp);
        toolsDock.addView(keypadButton.root, new LinearLayout.LayoutParams(0, -2, 1f));
        toolsDock.addView(speakerButton.root, new LinearLayout.LayoutParams(0, -2, 1f));
        container.addView(toolsDock, new LinearLayout.LayoutParams(-1, -2));

        // Vibrant Red Circular End Call Button
        FrameLayout endCircle = buildCallCircle(
                Color.rgb(255, 69, 58), Color.rgb(215, 32, 42), 135f, () -> dispatchCallAction("end"));
        LinearLayout.LayoutParams endLp = new LinearLayout.LayoutParams(dp(78), dp(78));
        endLp.topMargin = dp(26);
        container.addView(endCircle, endLp);

        TextView endCaption = controlCaption(fa ? "پایان تماس" : AppLocalization.t("End"));
        container.addView(endCaption, topMarginParams(8));
        return container;
    }

    private LinearLayout buildDtmfPad() {
        boolean fa = AppLocalization.isPersian();
        LinearLayout wrap = new LinearLayout(this);
        wrap.setOrientation(LinearLayout.VERTICAL);
        wrap.setGravity(Gravity.CENTER_HORIZONTAL);
        wrap.setPadding(0, dp(4), 0, dp(14));

        GridLayout grid = new GridLayout(this);
        grid.setLayoutDirection(View.LAYOUT_DIRECTION_LTR);
        grid.setColumnCount(3);
        grid.setRowCount(4);

        String[] digits = {"1", "2", "3", "4", "5", "6", "7", "8", "9", "*", "0", "#"};
        String[] letters = {"", "ABC", "DEF", "GHI", "JKL", "MNO", "PQRS", "TUV", "WXYZ", "", "+", ""};
        for (int idx = 0; idx < digits.length; idx++) {
            final String key = digits[idx];
            LinearLayout keyCircle = new LinearLayout(this);
            keyCircle.setOrientation(LinearLayout.VERTICAL);
            keyCircle.setGravity(Gravity.CENTER);
            keyCircle.setBackground(liquidGlassCircle(
                    Color.argb(52, 255, 255, 255),
                    Color.argb(26, 255, 255, 255),
                    Color.argb(95, 255, 255, 255)));

            TextView digitTv = new TextView(this);
            digitTv.setText(key);
            digitTv.setTextColor(Color.WHITE);
            digitTv.setTextSize(26f);
            digitTv.setTypeface(Typeface.create("sans-serif-light", Typeface.NORMAL));
            digitTv.setIncludeFontPadding(false);
            digitTv.setGravity(Gravity.CENTER);
            keyCircle.addView(digitTv, new LinearLayout.LayoutParams(-2, -2));

            if (!letters[idx].isEmpty()) {
                TextView sub = new TextView(this);
                sub.setText(letters[idx]);
                sub.setTextColor(Color.argb(175, 255, 255, 255));
                sub.setTextSize(8.5f);
                sub.setLetterSpacing(0.16f);
                sub.setTypeface(Typeface.DEFAULT_BOLD);
                sub.setIncludeFontPadding(false);
                sub.setGravity(Gravity.CENTER);
                keyCircle.addView(sub, new LinearLayout.LayoutParams(-2, -2));
            }

            attachSpringPress(keyCircle);
            keyCircle.setOnClickListener(v -> {
                v.performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP);
                dtmfTyped = dtmfTyped + key;
                if (dtmfTyped.length() > 24) dtmfTyped = dtmfTyped.substring(dtmfTyped.length() - 24);
                dtmfBanner.setText(dtmfTyped);
                dtmfBanner.setVisibility(View.VISIBLE);
                tones.execute(() -> CallRepository.execute(
                        getApplicationContext(),
                        new AgentCommand(java.util.UUID.randomUUID().toString(), "dtmf", callId, key)
                ));
            });

            GridLayout.LayoutParams lp = new GridLayout.LayoutParams();
            lp.width = dp(68);
            lp.height = dp(68);
            lp.setMargins(dp(11), dp(6), dp(11), dp(6));
            grid.addView(keyCircle, lp);
        }
        wrap.addView(grid, new LinearLayout.LayoutParams(-2, -2));

        TextView hideBtn = new TextView(this);
        hideBtn.setText(fa ? "پنهان کردن صفحه‌کلید" : "Hide Keypad");
        hideBtn.setTextColor(Color.argb(215, 255, 255, 255));
        hideBtn.setTextSize(13f);
        hideBtn.setTypeface(fontBold);
        hideBtn.setPadding(dp(18), dp(7), dp(18), dp(7));
        hideBtn.setBackground(liquidGlassPill(Color.argb(30, 255, 255, 255), Color.argb(65, 255, 255, 255), 999));
        attachSpringPress(hideBtn);
        hideBtn.setOnClickListener(v -> {
            keypadVisible = false;
            dtmfContainer.setVisibility(View.GONE);
            avatarBadge.setVisibility(View.VISIBLE);
            updateCall();
        });
        wrap.addView(hideBtn, topMarginParams(8));
        return wrap;
    }

    private FrameLayout buildCallCircle(int topColor, int bottomColor, float rotationDeg, Runnable onClick) {
        FrameLayout circle = new FrameLayout(this);
        GradientDrawable bg = new GradientDrawable(
                GradientDrawable.Orientation.TL_BR,
                new int[]{topColor, bottomColor});
        bg.setShape(GradientDrawable.OVAL);
        bg.setStroke(dp(1), Color.argb(95, 255, 255, 255));
        circle.setBackground(bg);
        circle.setElevation(dp(10));

        ImageView icon = new ImageView(this);
        icon.setScaleType(ImageView.ScaleType.CENTER);
        icon.setImageDrawable(new HandsetVectorDrawable(dp(34)));
        icon.setRotation(rotationDeg);
        circle.addView(icon, new FrameLayout.LayoutParams(-1, -1, Gravity.CENTER));

        attachSpringPress(circle);
        circle.setOnClickListener(v -> {
            v.performHapticFeedback(HapticFeedbackConstants.VIRTUAL_KEY);
            onClick.run();
        });
        return circle;
    }

    private final class GlassActionButton {
        final LinearLayout root;
        final FrameLayout circle;
        final CallControlIconView iconView;
        final TextView caption;

        GlassActionButton(String label, int iconKind, Runnable onClick) {
            root = new LinearLayout(CallScreenActivity.this);
            root.setOrientation(LinearLayout.VERTICAL);
            root.setGravity(Gravity.CENTER_HORIZONTAL);

            circle = new FrameLayout(CallScreenActivity.this);
            iconView = new CallControlIconView(CallScreenActivity.this, iconKind);
            circle.addView(iconView, new FrameLayout.LayoutParams(dp(30), dp(30), Gravity.CENTER));
            circle.setElevation(dp(4));
            attachSpringPress(circle);
            circle.setOnClickListener(v -> {
                v.performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP);
                onClick.run();
            });
            root.addView(circle, new LinearLayout.LayoutParams(dp(68), dp(68)));

            caption = controlCaption(label);
            root.addView(caption, topMarginParams(8));
            setSelectedState(false);
        }

        void setSelectedState(boolean active) {
            if (active) {
                circle.setBackground(liquidGlassCircle(
                        Color.argb(245, 255, 255, 255),
                        Color.argb(225, 232, 240, 250),
                        Color.WHITE));
                iconView.setVisualState(Color.rgb(15, 23, 42), true);
            } else {
                circle.setBackground(liquidGlassCircle(
                        Color.argb(50, 255, 255, 255),
                        Color.argb(22, 255, 255, 255),
                        Color.argb(95, 255, 255, 255)));
                iconView.setVisualState(Color.WHITE, false);
            }
        }
    }

    private TextView controlCaption(String text) {
        TextView tv = new TextView(this);
        tv.setText(text);
        tv.setTextColor(Color.argb(225, 241, 245, 249));
        tv.setTextSize(12.5f);
        tv.setTypeface(fontBold);
        tv.setGravity(Gravity.CENTER);
        return tv;
    }

    private LinearLayout.LayoutParams topMarginParams(int dpMargin) {
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(-2, -2);
        lp.topMargin = dp(dpMargin);
        return lp;
    }

    private Drawable liquidGlassCircle(int topFill, int bottomFill, int rimColor) {
        GradientDrawable base = new GradientDrawable(
                GradientDrawable.Orientation.TOP_BOTTOM,
                new int[]{topFill, bottomFill});
        base.setShape(GradientDrawable.OVAL);
        base.setStroke(dp(1), rimColor);
        return base;
    }

    private Drawable liquidGlassPill(int fillColor, int rimColor, int radiusDp) {
        GradientDrawable gd = new GradientDrawable();
        gd.setColor(fillColor);
        gd.setCornerRadius(dp(radiusDp));
        gd.setStroke(dp(1), rimColor);
        return gd;
    }

    private void attachSpringPress(View v) {
        v.setClickable(true);
        v.setFocusable(true);
        v.setOnTouchListener((view, event) -> {
            if (event.getAction() == MotionEvent.ACTION_DOWN) {
                view.animate().scaleX(0.91f).scaleY(0.91f).setDuration(90).start();
            } else if (event.getAction() == MotionEvent.ACTION_UP || event.getAction() == MotionEvent.ACTION_CANCEL) {
                view.animate().scaleX(1f).scaleY(1f).setDuration(140).start();
            }
            return false;
        });
    }

    private void dispatchCallAction(String action) {
        if ("answer".equals(action)) {
            CallRepository.markLocalAndroidOwned(callId);
            statusLabel.setText(AppLocalization.isPersian() ? "در حال پاسخ روی اندروید…" : "Answering…");
        } else {
            statusLabel.setText(AppLocalization.t("It is being dealt with..."));
        }
        sendBroadcast(CallNotificationActionReceiver.actionIntent(this, callId, action));
    }

    private void lookupContactNameAsync(String rawNumber) {
        if (rawNumber == null || rawNumber.trim().isEmpty() || rawNumber.equals(lastLookedUpNumber)) return;
        lastLookedUpNumber = rawNumber;
        resolvedContactName = "";
        if (checkSelfPermission(Manifest.permission.READ_CONTACTS) != PackageManager.PERMISSION_GRANTED) return;
        final String target = rawNumber.trim();
        new Thread(() -> {
            String found = "";
            try {
                Uri uri = Uri.withAppendedPath(ContactsContract.PhoneLookup.CONTENT_FILTER_URI, Uri.encode(target));
                try (Cursor c = getContentResolver().query(
                        uri, new String[]{ContactsContract.PhoneLookup.DISPLAY_NAME}, null, null, null)) {
                    if (c != null && c.moveToFirst()) {
                        String name = c.getString(0);
                        if (name != null && !name.trim().isEmpty()) found = name.trim();
                    }
                }
            } catch (Throwable ignored) { }
            if (!found.isEmpty()) {
                final String finalName = found;
                handler.post(() -> {
                    if (!isFinishing() && target.equals(lastLookedUpNumber)) {
                        resolvedContactName = finalName;
                        updateCall();
                    }
                });
            }
        }, "itamas-call-contact-lookup").start();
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
        stopAcceptPulse();
        super.onPause();
    }

    @Override protected void onDestroy() {
        stopAcceptPulse();
        if (activeInstance == this) activeInstance = null;
        super.onDestroy();
    }

    private void startAcceptPulse() {
        if (acceptPulseRing == null || acceptPulseAnim != null) return;
        acceptPulseAnim = ObjectAnimator.ofFloat(acceptPulseRing, "scaleX", 1f, 1.24f);
        acceptPulseAnim.setDuration(1_100L);
        acceptPulseAnim.setRepeatMode(ValueAnimator.REVERSE);
        acceptPulseAnim.setRepeatCount(ValueAnimator.INFINITE);
        acceptPulseAnim.setInterpolator(new AccelerateDecelerateInterpolator());
        acceptPulseAnim.addUpdateListener(anim -> {
            float sc = (float) anim.getAnimatedValue();
            acceptPulseRing.setScaleY(sc);
            acceptPulseRing.setAlpha(Math.max(0.08f, 1.32f - sc));
        });
        acceptPulseAnim.start();
    }

    private void stopAcceptPulse() {
        if (acceptPulseAnim != null) {
            acceptPulseAnim.cancel();
            acceptPulseAnim = null;
        }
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
        lookupContactNameAsync(number);

        boolean hasName = !resolvedContactName.isEmpty();
        if (hasName) {
            titleView.setText(resolvedContactName);
            numberSubtitle.setText(number);
            numberSubtitle.setVisibility(number.isEmpty() ? View.GONE : View.VISIBLE);
            avatarText.setText(resolvedContactName.substring(0, 1).toUpperCase(java.util.Locale.ROOT));
        } else {
            titleView.setText(number.isEmpty()
                    ? (ringing ? AppLocalization.t("iTamas Incoming Call") : AppLocalization.t("iTamas on call"))
                    : number);
            titleView.setTextDirection(number.isEmpty() ? View.TEXT_DIRECTION_LOCALE : View.TEXT_DIRECTION_LTR);
            numberSubtitle.setVisibility(View.GONE);
            avatarText.setText(number.isEmpty() ? "☎" : "#");
        }

        backdropView.setRingingMode(ringing);

        GradientDrawable dotBg = new GradientDrawable();
        dotBg.setShape(GradientDrawable.OVAL);
        if (ringing) {
            dotBg.setColor(Color.rgb(56, 189, 248));
            statusLabel.setText(AppLocalization.isPersian()
                    ? "تماس ورودی · iTamas"
                    : "Incoming Call · iTamas");
        } else if (dialing) {
            dotBg.setColor(Color.rgb(251, 191, 36));
            statusLabel.setText(AppLocalization.isPersian() ? "در حال شماره‌گیری…" : "Calling…");
        } else {
            dotBg.setColor(Color.rgb(52, 211, 153));
            long connectAt = CallRepository.connectTimeMillis(callId);
            if (connectAt > 0L) {
                long sec = Math.max(0L, (System.currentTimeMillis() - connectAt) / 1000L);
                long mins = sec / 60L;
                long rem = sec % 60L;
                statusLabel.setText(String.format(java.util.Locale.US, "%02d:%02d", mins, rem));
            } else {
                statusLabel.setText(AppLocalization.isPersian() ? "در حال مکالمه" : "Active Call");
            }
        }
        statusDot.setBackground(dotBg);

        ringingControls.setVisibility(ringing ? View.VISIBLE : View.GONE);
        activeControls.setVisibility(ringing ? View.GONE : View.VISIBLE);
        if (ringing) startAcceptPulse(); else stopAcceptPulse();

        if (!ringing) {
            boolean muted = iTamasInCallService.isLocalMicMuted();
            boolean spk = iTamasInCallService.isLocalSpeakerOn();
            muteButton.setSelectedState(muted);
            speakerButton.setSelectedState(spk);
            keypadButton.setSelectedState(keypadVisible);
        }
    }

    private int dp(int value) {
        return Math.round(getResources().getDisplayMetrics().density * value);
    }

    /** Multi-layer iOS 27 atmospheric glass mesh backdrop. */
    private static final class LiquidGlassBackdropView extends View {
        private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private boolean ringingMode = false;

        LiquidGlassBackdropView(android.content.Context ctx) { super(ctx); }

        void setRingingMode(boolean ringing) {
            if (this.ringingMode != ringing) {
                this.ringingMode = ringing;
                invalidate();
            }
        }

        @Override protected void onDraw(Canvas canvas) {
            int w = getWidth(), h = getHeight();
            if (w <= 0 || h <= 0) return;

            // Pure AMOLED black base with subtle atmospheric glass glow
            paint.setShader(null);
            paint.setColor(Color.BLACK);
            canvas.drawRect(0, 0, w, h, paint);

            // Ambient top-left glowing orb
            int orb1 = ringingMode ? Color.argb(125, 14, 165, 233) : Color.argb(110, 16, 185, 129);
            paint.setShader(new RadialGradient(
                    w * 0.22f, h * 0.16f, Math.max(w, h) * 0.55f,
                    new int[]{orb1, Color.TRANSPARENT}, null, Shader.TileMode.CLAMP));
            canvas.drawRect(0, 0, w, h, paint);

            // Ambient right-center indigo/violet orb
            int orb2 = ringingMode ? Color.argb(115, 99, 102, 241) : Color.argb(95, 59, 130, 246);
            paint.setShader(new RadialGradient(
                    w * 0.85f, h * 0.42f, Math.max(w, h) * 0.52f,
                    new int[]{orb2, Color.TRANSPARENT}, null, Shader.TileMode.CLAMP));
            canvas.drawRect(0, 0, w, h, paint);

            // Soft bottom horizon glow
            paint.setShader(new RadialGradient(
                    w * 0.5f, h * 0.92f, Math.max(w, h) * 0.45f,
                    new int[]{Color.argb(60, 56, 189, 248), Color.TRANSPARENT}, null, Shader.TileMode.CLAMP));
            canvas.drawRect(0, 0, w, h, paint);
            paint.setShader(null);
        }
    }

    /** Crisp vector icons for Mute, Keypad, and Speaker circular Liquid Glass buttons. */
    private static final class CallControlIconView extends View {
        static final int ICON_MUTE = 1;
        static final int ICON_KEYPAD = 2;
        static final int ICON_SPEAKER = 3;

        private final int kind;
        private final Paint strokePaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint fillPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private int tint = Color.WHITE;
        private boolean activeState = false;

        CallControlIconView(android.content.Context ctx, int kind) {
            super(ctx);
            this.kind = kind;
            strokePaint.setStyle(Paint.Style.STROKE);
            strokePaint.setStrokeCap(Paint.Cap.ROUND);
            strokePaint.setStrokeJoin(Paint.Join.ROUND);
            fillPaint.setStyle(Paint.Style.FILL);
        }

        void setVisualState(int tint, boolean active) {
            this.tint = tint;
            this.activeState = active;
            invalidate();
        }

        @Override protected void onDraw(Canvas c) {
            float w = getWidth(), h = getHeight();
            if (w <= 0 || h <= 0) return;
            float s = Math.min(w, h) / 24f;
            c.save();
            c.translate((w - 24f * s) * 0.5f, (h - 24f * s) * 0.5f);
            strokePaint.setColor(tint);
            strokePaint.setStrokeWidth(2.0f * s);
            fillPaint.setColor(tint);

            if (kind == ICON_MUTE) {
                // Microphone capsule
                c.drawRoundRect(new RectF(9.2f * s, 3.2f * s, 14.8f * s, 13.4f * s), 2.8f * s, 2.8f * s, fillPaint);
                // U-cradle
                c.drawArc(new RectF(6.2f * s, 7.2f * s, 17.8f * s, 17.2f * s), 0f, 180f, false, strokePaint);
                // Stand
                c.drawLine(12f * s, 17.2f * s, 12f * s, 20.6f * s, strokePaint);
                c.drawLine(9f * s, 20.6f * s, 15f * s, 20.6f * s, strokePaint);
                if (activeState) {
                    c.drawLine(4.5f * s, 4.5f * s, 19.5f * s, 19.5f * s, strokePaint);
                }
            } else if (kind == ICON_KEYPAD) {
                float r = 1.85f * s;
                for (int row = 0; row < 3; row++) {
                    for (int col = 0; col < 3; col++) {
                        c.drawCircle((6.2f + col * 5.8f) * s, (5.2f + row * 5.6f) * s, r, fillPaint);
                    }
                }
                c.drawCircle(12f * s, 21.2f * s, r * 0.9f, fillPaint);
            } else if (kind == ICON_SPEAKER) {
                Path cone = new Path();
                cone.moveTo(3.5f * s, 9.5f * s);
                cone.lineTo(7.4f * s, 9.5f * s);
                cone.lineTo(12.2f * s, 5.2f * s);
                cone.lineTo(12.2f * s, 18.8f * s);
                cone.lineTo(7.4f * s, 14.5f * s);
                cone.lineTo(3.5f * s, 14.5f * s);
                cone.close();
                c.drawPath(cone, fillPaint);
                c.drawArc(new RectF(13.2f * s, 8.2f * s, 17.4f * s, 15.8f * s), -42f, 84f, false, strokePaint);
                c.drawArc(new RectF(14.5f * s, 5.2f * s, 21.2f * s, 18.8f * s), -45f, 90f, false, strokePaint);
            }
            c.restore();
        }
    }

    /** Crisp white iOS handset vector drawable. */
    private static final class HandsetVectorDrawable extends Drawable {
        private final int size;
        private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);

        HandsetVectorDrawable(int size) {
            this.size = size;
            paint.setColor(Color.WHITE);
            paint.setStyle(Paint.Style.FILL);
        }

        @Override public int getIntrinsicWidth() { return size; }
        @Override public int getIntrinsicHeight() { return size; }

        @Override public void draw(Canvas canvas) {
            Rect b = getBounds();
            canvas.save();
            canvas.translate(b.left, b.top);
            canvas.scale(b.width() / 24f, b.height() / 24f);
            Path p = new Path();
            p.moveTo(6.62f, 10.79f);
            p.cubicTo(8.06f, 13.62f, 10.38f, 15.94f, 13.21f, 17.38f);
            p.lineTo(15.41f, 15.18f);
            p.cubicTo(15.68f, 14.91f, 16.08f, 14.82f, 16.43f, 14.94f);
            p.cubicTo(17.55f, 15.31f, 18.76f, 15.51f, 20.0f, 15.51f);
            p.cubicTo(20.55f, 15.51f, 21.0f, 15.96f, 21.0f, 16.51f);
            p.lineTo(21.0f, 20.0f);
            p.cubicTo(21.0f, 20.55f, 20.55f, 21.0f, 20.0f, 21.0f);
            p.cubicTo(10.61f, 21.0f, 3.0f, 13.39f, 3.0f, 4.0f);
            p.cubicTo(3.0f, 3.45f, 3.45f, 3.0f, 4.0f, 3.0f);
            p.lineTo(7.5f, 3.0f);
            p.cubicTo(8.05f, 3.0f, 8.5f, 3.45f, 8.5f, 4.0f);
            p.cubicTo(8.5f, 5.25f, 8.7f, 6.45f, 9.07f, 7.57f);
            p.cubicTo(9.18f, 7.92f, 9.1f, 8.31f, 8.82f, 8.59f);
            p.close();
            canvas.drawPath(p, paint);
            canvas.restore();
        }

        @Override public void setAlpha(int alpha) { paint.setAlpha(alpha); }
        @Override public void setColorFilter(android.graphics.ColorFilter cf) { paint.setColorFilter(cf); }
        @Override public int getOpacity() { return android.graphics.PixelFormat.TRANSLUCENT; }
    }
}
