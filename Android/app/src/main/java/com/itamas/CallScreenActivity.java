package com.itamas;

import android.Manifest;
import android.animation.ValueAnimator;
import android.app.Activity;
import android.content.Context;
import android.content.Intent;
import android.content.SharedPreferences;
import android.content.pm.PackageManager;
import android.content.res.Configuration;
import android.database.Cursor;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.ColorFilter;
import android.graphics.Insets;
import android.graphics.LinearGradient;
import android.graphics.Paint;
import android.graphics.Path;
import android.graphics.PixelFormat;
import android.graphics.RadialGradient;
import android.graphics.Rect;
import android.graphics.RectF;
import android.graphics.Shader;
import android.graphics.Typeface;
import android.graphics.drawable.Drawable;
import android.graphics.drawable.GradientDrawable;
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
import android.view.WindowInsets;
import android.view.WindowInsetsController;
import android.view.WindowManager;
import android.view.animation.DecelerateInterpolator;
import android.view.animation.LinearInterpolator;
import android.widget.FrameLayout;
import android.widget.GridLayout;
import android.widget.ImageView;
import android.widget.LinearLayout;
import android.widget.TextView;

/**
 * Modern Aurora Glass full-screen Android call UI harmonized with iTamas Home, Dialer & Settings.
 * Supports live Light & Dark themes, animated Aurora backdrop, sonar avatar halo, live voice wave,
 * shimmer call/end buttons, and frosted glass DTMF keypad.
 */
public final class CallScreenActivity extends Activity {
    static final String EXTRA_CALL_ID = "com.itamas.SCREEN_CALL_ID";
    private static final String THEME_PREFS = "airsim_appearance";
    private static final int MODE_RINGING = 0;
    private static final int MODE_DIALING = 1;
    private static final int MODE_ACTIVE = 2;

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
    private boolean darkMode;

    // Theme tokens
    private int textPrimary;
    private int textSecondary;
    private int glassFill;
    private int glassStroke;

    private CallAuroraBackdropView backdropView;
    private LinearLayout contentRoot;
    private LinearLayout statusPill;
    private HomeVisuals.LiveStatusOrbView statusOrb;
    private TextView statusLabel;
    private TextView simPill;

    private FrameLayout avatarStage;
    private CallerAvatarHaloView avatarHalo;
    private FrameLayout avatarBadge;
    private TextView avatarText;
    private TextView titleView;
    private TextView numberSubtitle;
    private LiveVoiceWaveView voiceWaveView;
    private LinearLayout dtmfBannerWrap;
    private TextView dtmfBanner;

    private LinearLayout ringingControls;
    private LinearLayout activeControls;
    private LinearLayout dtmfContainer;
    private AcceptSonarHaloView acceptSonarHalo;

    private GlassActionButton muteButton;
    private GlassActionButton keypadButton;
    private GlassActionButton speakerButton;

    private boolean keypadVisible = false;
    private String dtmfTyped = "";

    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        AppLocalization.initialize(this);
        darkMode = resolveDarkTheme();
        applyPalette();
        loadFonts();
        boolean fa = AppLocalization.isPersian();
        getWindow().getDecorView().setLayoutDirection(
                fa ? View.LAYOUT_DIRECTION_RTL : View.LAYOUT_DIRECTION_LTR);
        configureImmersiveWindow();
        setShowWhenLocked(true);
        setTurnScreenOn(true);
        getWindow().addFlags(
                android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
                        | android.view.WindowManager.LayoutParams.FLAG_ALLOW_LOCK_WHILE_SCREEN_ON
                        | android.view.WindowManager.LayoutParams.FLAG_SHOW_WHEN_LOCKED
                        | android.view.WindowManager.LayoutParams.FLAG_TURN_SCREEN_ON);
        activeInstance = this;
        callId = getIntent().getStringExtra(EXTRA_CALL_ID);
        if (callId == null || callId.isEmpty()) { finish(); return; }

        FrameLayout outer = new FrameLayout(this);
        outer.setFitsSystemWindows(false);

        backdropView = new CallAuroraBackdropView(this, darkMode);
        outer.addView(backdropView, new FrameLayout.LayoutParams(-1, -1));

        contentRoot = new LinearLayout(this);
        contentRoot.setOrientation(LinearLayout.VERTICAL);
        contentRoot.setGravity(Gravity.CENTER_HORIZONTAL);
        contentRoot.setLayoutDirection(fa ? View.LAYOUT_DIRECTION_RTL : View.LAYOUT_DIRECTION_LTR);
        contentRoot.setPadding(dp(22), dp(52), dp(22), dp(30));

        // 1. Top Pill Row: Live Status / Timer Capsule + Active SIM Pill
        LinearLayout topPills = new LinearLayout(this);
        topPills.setOrientation(LinearLayout.HORIZONTAL);
        topPills.setGravity(Gravity.CENTER);
        topPills.setLayoutDirection(fa ? View.LAYOUT_DIRECTION_RTL : View.LAYOUT_DIRECTION_LTR);

        statusPill = new LinearLayout(this);
        statusPill.setOrientation(LinearLayout.HORIZONTAL);
        statusPill.setGravity(Gravity.CENTER_VERTICAL);
        statusPill.setPadding(dp(14), dp(7), dp(14), dp(7));
        statusPill.setBackground(glassCapsule(glassFill, glassStroke, 999));

        statusOrb = new HomeVisuals.LiveStatusOrbView(this);
        LinearLayout.LayoutParams orbLp = new LinearLayout.LayoutParams(dp(13), dp(13));
        orbLp.setMarginEnd(dp(7));
        statusPill.addView(statusOrb, orbLp);

        statusLabel = new TextView(this);
        statusLabel.setTextColor(textPrimary);
        statusLabel.setTextSize(13f);
        statusLabel.setTypeface(fontBold);
        statusLabel.setFontFeatureSettings("tnum");
        statusPill.addView(statusLabel);
        topPills.addView(statusPill, new LinearLayout.LayoutParams(-2, -2));

        simPill = new TextView(this);
        simPill.setTextColor(darkMode ? Color.rgb(125, 211, 252) : Color.rgb(2, 132, 199));
        simPill.setTextSize(11.5f);
        simPill.setTypeface(fontBold);
        simPill.setPadding(dp(11), dp(7), dp(11), dp(7));
        simPill.setBackground(glassCapsule(
                darkMode ? Color.argb(46, 14, 165, 233) : Color.argb(26, 14, 165, 233),
                darkMode ? Color.argb(105, 56, 189, 248) : Color.argb(85, 14, 165, 233),
                999));
        simPill.setVisibility(View.GONE);
        LinearLayout.LayoutParams simLp = new LinearLayout.LayoutParams(-2, -2);
        simLp.setMarginStart(dp(8));
        topPills.addView(simPill, simLp);
        contentRoot.addView(topPills, new LinearLayout.LayoutParams(-1, -2));

        // 2. Caller Avatar Stage with Animated Sonar / Radar Halo
        avatarStage = new FrameLayout(this);
        avatarHalo = new CallerAvatarHaloView(this, darkMode);
        avatarStage.addView(avatarHalo, new FrameLayout.LayoutParams(-1, -1));

        avatarBadge = new FrameLayout(this);
        avatarBadge.setElevation(0f);
        avatarText = new TextView(this);
        avatarText.setTextColor(Color.WHITE);
        avatarText.setTextSize(36);
        avatarText.setTypeface(fontBold);
        avatarText.setGravity(Gravity.CENTER);
        avatarBadge.addView(avatarText, new FrameLayout.LayoutParams(-1, -1));
        avatarStage.addView(avatarBadge, new FrameLayout.LayoutParams(dp(96), dp(96), Gravity.CENTER));

        LinearLayout.LayoutParams stageLp = new LinearLayout.LayoutParams(dp(156), dp(156));
        stageLp.topMargin = dp(18);
        contentRoot.addView(avatarStage, stageLp);

        // 3. Large Caller Name / Number Title
        titleView = new TextView(this);
        titleView.setTextColor(textPrimary);
        titleView.setTextSize(30);
        titleView.setTypeface(fontBold);
        titleView.setGravity(Gravity.CENTER);
        titleView.setMaxLines(2);
        titleView.setEllipsize(TextUtils.TruncateAt.END);
        LinearLayout.LayoutParams titleLp = new LinearLayout.LayoutParams(-1, -2);
        titleLp.topMargin = dp(10);
        contentRoot.addView(titleView, titleLp);

        // 4. Secondary Phone Number (shown when Contact Name matched)
        numberSubtitle = new TextView(this);
        numberSubtitle.setTextColor(textSecondary);
        numberSubtitle.setTextSize(15.5f);
        numberSubtitle.setTypeface(fontRegular);
        numberSubtitle.setGravity(Gravity.CENTER);
        numberSubtitle.setTextDirection(View.TEXT_DIRECTION_LTR);
        numberSubtitle.setVisibility(View.GONE);
        LinearLayout.LayoutParams numLp = new LinearLayout.LayoutParams(-1, -2);
        numLp.topMargin = dp(5);
        contentRoot.addView(numberSubtitle, numLp);

        // 5. Live Voice Waveform Equalizer (visible during Active Call)
        voiceWaveView = new LiveVoiceWaveView(this, darkMode);
        voiceWaveView.setVisibility(View.GONE);
        LinearLayout.LayoutParams waveLp = new LinearLayout.LayoutParams(dp(92), dp(22));
        waveLp.topMargin = dp(12);
        contentRoot.addView(voiceWaveView, waveLp);

        // 6. Typed DTMF Frosted Capsule with Clear Button
        dtmfBannerWrap = new LinearLayout(this);
        dtmfBannerWrap.setOrientation(LinearLayout.HORIZONTAL);
        dtmfBannerWrap.setLayoutDirection(View.LAYOUT_DIRECTION_LTR);
        dtmfBannerWrap.setGravity(Gravity.CENTER_VERTICAL);
        dtmfBannerWrap.setPadding(dp(16), dp(6), dp(10), dp(6));
        dtmfBannerWrap.setBackground(glassCapsule(glassFill, glassStroke, 999));
        dtmfBannerWrap.setVisibility(View.GONE);

        dtmfBanner = new TextView(this);
        dtmfBanner.setTextColor(textPrimary);
        dtmfBanner.setTextSize(20);
        dtmfBanner.setTypeface(fontBold);
        dtmfBanner.setGravity(Gravity.CENTER);
        dtmfBanner.setTextDirection(View.TEXT_DIRECTION_LTR);
        dtmfBanner.setLetterSpacing(0.08f);
        dtmfBannerWrap.addView(dtmfBanner, new LinearLayout.LayoutParams(-2, -2));

        TextView clearDtmf = new TextView(this);
        clearDtmf.setText("✕");
        clearDtmf.setTextColor(textSecondary);
        clearDtmf.setTextSize(12);
        clearDtmf.setTypeface(fontBold);
        clearDtmf.setGravity(Gravity.CENTER);
        clearDtmf.setBackground(glassCircle(
                darkMode ? Color.argb(46, 255, 255, 255) : Color.argb(26, 15, 23, 42),
                darkMode ? Color.argb(30, 255, 255, 255) : Color.argb(14, 15, 23, 42),
                Color.TRANSPARENT));
        attachSpringPress(clearDtmf);
        clearDtmf.setOnClickListener(v -> {
            dtmfTyped = "";
            dtmfBanner.setText("");
            dtmfBannerWrap.setVisibility(View.GONE);
        });
        LinearLayout.LayoutParams clrLp = new LinearLayout.LayoutParams(dp(24), dp(24));
        clrLp.leftMargin = dp(10);
        dtmfBannerWrap.addView(clearDtmf, clrLp);

        LinearLayout.LayoutParams dtmfBannerLp = new LinearLayout.LayoutParams(-2, -2);
        dtmfBannerLp.topMargin = dp(10);
        contentRoot.addView(dtmfBannerWrap, dtmfBannerLp);

        View spacer = new View(this);
        contentRoot.addView(spacer, new LinearLayout.LayoutParams(-1, 0, 1f));

        // 7. Frosted Glass DTMF Pad (hidden until Keypad tapped)
        dtmfContainer = buildDtmfPad();
        dtmfContainer.setVisibility(View.GONE);
        contentRoot.addView(dtmfContainer, new LinearLayout.LayoutParams(-1, -2));

        // 8. Incoming Call Dual Shimmer Controls
        ringingControls = buildRingingControls();
        contentRoot.addView(ringingControls, new LinearLayout.LayoutParams(-1, -2));

        // 9. Active / Outgoing Call Controls (Aurora Glass Dock + Shimmer End Call)
        activeControls = buildActiveControls();
        contentRoot.addView(activeControls, new LinearLayout.LayoutParams(-1, -2));

        outer.addView(contentRoot, new FrameLayout.LayoutParams(-1, -1));

        // Proper edge-to-edge WindowInsets so top pill & bottom button never overlap system bars
        outer.setOnApplyWindowInsetsListener((view, insets) -> {
            int topInset;
            int bottomInset;
            if (Build.VERSION.SDK_INT >= 30) {
                Insets bars = insets.getInsets(WindowInsets.Type.systemBars());
                topInset = bars.top;
                bottomInset = bars.bottom;
            } else {
                topInset = insets.getSystemWindowInsetTop();
                bottomInset = insets.getSystemWindowInsetBottom();
            }
            contentRoot.setPadding(dp(22), topInset + dp(18), dp(22), bottomInset + dp(24));
            return insets;
        });

        setContentView(outer);
        configureImmersiveWindow();
        runEntranceAnimations();
        updateCall();
    }

    private boolean resolveDarkTheme() {
        try {
            SharedPreferences prefs = getSharedPreferences(THEME_PREFS, MODE_PRIVATE);
            boolean systemDark = (getResources().getConfiguration().uiMode
                    & Configuration.UI_MODE_NIGHT_MASK) == Configuration.UI_MODE_NIGHT_YES;
            return prefs.contains("dark") ? prefs.getBoolean("dark", systemDark) : systemDark;
        } catch (Throwable ignored) {
            return true;
        }
    }

    private void applyPalette() {
        textPrimary = darkMode ? Color.rgb(241, 245, 249) : Color.rgb(15, 23, 42);
        textSecondary = darkMode ? Color.rgb(176, 192, 218) : Color.rgb(71, 85, 105);
        glassFill = darkMode ? Color.argb(145, 20, 27, 42) : Color.argb(218, 255, 255, 255);
        glassStroke = darkMode ? Color.argb(66, 148, 163, 184) : Color.argb(165, 203, 213, 225);
    }

    private void configureImmersiveWindow() {
        try {
            View decor = getWindow().getDecorView();
            getWindow().addFlags(WindowManager.LayoutParams.FLAG_DRAWS_SYSTEM_BAR_BACKGROUNDS);
            getWindow().setStatusBarColor(Color.TRANSPARENT);
            getWindow().setNavigationBarColor(Color.TRANSPARENT);
            if (Build.VERSION.SDK_INT >= 30) {
                getWindow().setDecorFitsSystemWindows(false);
                WindowInsetsController ctrl = decor != null ? decor.getWindowInsetsController() : null;
                if (ctrl == null && decor != null) {
                    ctrl = getWindow().getInsetsController();
                }
                if (ctrl != null) {
                    int mask = WindowInsetsController.APPEARANCE_LIGHT_STATUS_BARS
                            | WindowInsetsController.APPEARANCE_LIGHT_NAVIGATION_BARS;
                    ctrl.setSystemBarsAppearance(darkMode ? 0 : mask, mask);
                }
            } else if (decor != null) {
                int flags = View.SYSTEM_UI_FLAG_LAYOUT_STABLE
                        | View.SYSTEM_UI_FLAG_LAYOUT_FULLSCREEN
                        | View.SYSTEM_UI_FLAG_LAYOUT_HIDE_NAVIGATION;
                if (!darkMode) {
                    flags |= View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR
                            | View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR;
                }
                decor.setSystemUiVisibility(flags);
            }
        } catch (Throwable ignored) {
            // Never allow window-insets OEM quirks to crash an active call screen.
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

    private void runEntranceAnimations() {
        if (!ValueAnimator.areAnimatorsEnabled()) return;
        View[] blocks = {statusPill, avatarStage, titleView, ringingControls, activeControls};
        for (int i = 0; i < blocks.length; i++) {
            View v = blocks[i];
            if (v == null) continue;
            v.setAlpha(0f);
            v.setTranslationY(dp(14));
            v.animate()
                    .alpha(1f)
                    .translationY(0f)
                    .setStartDelay(i * 45L)
                    .setDuration(290L)
                    .setInterpolator(new DecelerateInterpolator(1.6f))
                    .start();
        }
    }

    private LinearLayout buildRingingControls() {
        boolean fa = AppLocalization.isPersian();
        LinearLayout row = new LinearLayout(this);
        row.setOrientation(LinearLayout.HORIZONTAL);
        row.setLayoutDirection(View.LAYOUT_DIRECTION_LTR);
        row.setGravity(Gravity.CENTER);
        row.setPadding(dp(8), dp(6), dp(8), dp(6));

        // Decline (Vivid Rose-Red Shimmer Circle)
        LinearLayout declineCol = new LinearLayout(this);
        declineCol.setOrientation(LinearLayout.VERTICAL);
        declineCol.setGravity(Gravity.CENTER_HORIZONTAL);
        FrameLayout declineWrap = new FrameLayout(this);
        CallActionCircleView declineCircle = buildCallActionCircle(
                Color.rgb(244, 63, 94), Color.rgb(220, 38, 38), 135f, false,
                () -> dispatchCallAction("reject"));
        declineWrap.addView(declineCircle, new FrameLayout.LayoutParams(dp(78), dp(78), Gravity.CENTER));
        declineCol.addView(declineWrap, new LinearLayout.LayoutParams(dp(110), dp(110)));
        declineCol.addView(controlCaption(fa ? "رد تماس" : AppLocalization.t("Decline")), topMarginParams(2));

        // Accept (Vivid Emerald-Teal Shimmer Circle + Dual Expanding Sonar Rings)
        LinearLayout acceptCol = new LinearLayout(this);
        acceptCol.setOrientation(LinearLayout.VERTICAL);
        acceptCol.setGravity(Gravity.CENTER_HORIZONTAL);
        FrameLayout acceptWrap = new FrameLayout(this);
        acceptSonarHalo = new AcceptSonarHaloView(this);
        acceptWrap.addView(acceptSonarHalo, new FrameLayout.LayoutParams(-1, -1));
        CallActionCircleView acceptCircle = buildCallActionCircle(
                Color.rgb(16, 185, 129), Color.rgb(5, 150, 105), 0f, true,
                () -> dispatchCallAction("answer"));
        acceptWrap.addView(acceptCircle, new FrameLayout.LayoutParams(dp(78), dp(78), Gravity.CENTER));
        acceptCol.addView(acceptWrap, new LinearLayout.LayoutParams(dp(110), dp(110)));
        acceptCol.addView(controlCaption(fa ? "پاسخ" : AppLocalization.t("Accept")), topMarginParams(2));

        row.addView(declineCol, new LinearLayout.LayoutParams(0, -2, 1f));
        row.addView(acceptCol, new LinearLayout.LayoutParams(0, -2, 1f));
        return row;
    }

    private LinearLayout buildActiveControls() {
        boolean fa = AppLocalization.isPersian();
        LinearLayout container = new LinearLayout(this);
        container.setOrientation(LinearLayout.VERTICAL);
        container.setGravity(Gravity.CENTER_HORIZONTAL);

        // Frosted Aurora Glass Dock holding 3 vivid circular controls (Mute, Keypad, Speaker)
        LinearLayout toolsDock = new LinearLayout(this);
        toolsDock.setOrientation(LinearLayout.HORIZONTAL);
        toolsDock.setLayoutDirection(View.LAYOUT_DIRECTION_LTR);
        toolsDock.setGravity(Gravity.CENTER);
        toolsDock.setPadding(dp(14), dp(16), dp(14), dp(14));
        GradientDrawable dockBg = new GradientDrawable(
                GradientDrawable.Orientation.TL_BR,
                darkMode ? new int[]{Color.argb(170, 22, 30, 46), Color.argb(185, 14, 19, 31)}
                         : new int[]{Color.argb(232, 255, 255, 255), Color.argb(215, 240, 247, 255)});
        dockBg.setCornerRadius(dp(30));
        dockBg.setStroke(dp(1), glassStroke);
        toolsDock.setBackground(dockBg);
        toolsDock.setElevation(0f);

        muteButton = new GlassActionButton(
                fa ? "بی‌صدا" : "Mute",
                CallControlIconView.ICON_MUTE,
                Color.rgb(244, 63, 94),
                Color.rgb(225, 29, 72),
                () -> {
                    iTamasInCallService.toggleLocalMicMute();
                    handler.postDelayed(this::updateCall, 120);
                });
        keypadButton = new GlassActionButton(
                fa ? "شماره‌گیر" : "Keypad",
                CallControlIconView.ICON_KEYPAD,
                Color.rgb(59, 130, 246),
                Color.rgb(99, 102, 241),
                () -> toggleDtmfKeypad(!keypadVisible));
        speakerButton = new GlassActionButton(
                fa ? "بلندگو" : "Speaker",
                CallControlIconView.ICON_SPEAKER,
                Color.rgb(16, 185, 129),
                Color.rgb(6, 182, 212),
                () -> {
                    iTamasInCallService.toggleLocalSpeaker();
                    handler.postDelayed(this::updateCall, 120);
                });

        toolsDock.addView(muteButton.root, new LinearLayout.LayoutParams(0, -2, 1f));
        toolsDock.addView(keypadButton.root, new LinearLayout.LayoutParams(0, -2, 1f));
        toolsDock.addView(speakerButton.root, new LinearLayout.LayoutParams(0, -2, 1f));
        container.addView(toolsDock, new LinearLayout.LayoutParams(-1, -2));

        // Vibrant Shimmer Red Circular End Call Button (zero muddy drop shadow)
        CallActionCircleView endCircle = buildCallActionCircle(
                Color.rgb(244, 63, 94), Color.rgb(220, 38, 38), 135f, true,
                () -> dispatchCallAction("end"));
        LinearLayout.LayoutParams endLp = new LinearLayout.LayoutParams(dp(78), dp(78));
        endLp.topMargin = dp(22);
        container.addView(endCircle, endLp);

        container.addView(controlCaption(fa ? "پایان تماس" : AppLocalization.t("End")), topMarginParams(8));
        return container;
    }

    private void toggleDtmfKeypad(boolean show) {
        keypadVisible = show;
        if (show) {
            avatarStage.setVisibility(View.GONE);
            voiceWaveView.setVisibility(View.GONE);
            dtmfContainer.setVisibility(View.VISIBLE);
            if (ValueAnimator.areAnimatorsEnabled()) {
                dtmfContainer.setAlpha(0f);
                dtmfContainer.setTranslationY(dp(12));
                dtmfContainer.animate().alpha(1f).translationY(0f).setDuration(200L).start();
            }
        } else {
            dtmfContainer.setVisibility(View.GONE);
            avatarStage.setVisibility(View.VISIBLE);
            if (ValueAnimator.areAnimatorsEnabled()) {
                avatarStage.setAlpha(0f);
                avatarStage.animate().alpha(1f).setDuration(180L).start();
            }
        }
        updateCall();
    }

    private LinearLayout buildDtmfPad() {
        boolean fa = AppLocalization.isPersian();
        LinearLayout wrap = new LinearLayout(this);
        wrap.setOrientation(LinearLayout.VERTICAL);
        wrap.setGravity(Gravity.CENTER_HORIZONTAL);
        wrap.setPadding(0, dp(4), 0, dp(12));

        GridLayout grid = new GridLayout(this);
        grid.setLayoutDirection(View.LAYOUT_DIRECTION_LTR);
        grid.setColumnCount(3);
        grid.setRowCount(4);

        String[] digits = {"1", "2", "3", "4", "5", "6", "7", "8", "9", "*", "0", "#"};
        String[] letters = {"", "ABC", "DEF", "GHI", "JKL", "MNO", "PQRS", "TUV", "WXYZ", "", "+", ""};
        Typeface numericFont = Typeface.create("sans-serif-light", Typeface.NORMAL);
        for (int idx = 0; idx < digits.length; idx++) {
            final String key = digits[idx];
            LinearLayout keyCircle = new LinearLayout(this);
            keyCircle.setOrientation(LinearLayout.VERTICAL);
            keyCircle.setGravity(Gravity.CENTER);
            keyCircle.setBackground(glassCircle(
                    darkMode ? Color.argb(185, 30, 39, 56) : Color.argb(242, 255, 255, 255),
                    darkMode ? Color.argb(185, 18, 24, 36) : Color.argb(225, 236, 243, 254),
                    glassStroke));

            TextView digitTv = new TextView(this);
            digitTv.setText(key);
            digitTv.setTextColor(textPrimary);
            digitTv.setTextSize(26f);
            digitTv.setTypeface(numericFont);
            digitTv.setIncludeFontPadding(false);
            digitTv.setGravity(Gravity.CENTER);
            keyCircle.addView(digitTv, new LinearLayout.LayoutParams(-2, -2));

            if (!letters[idx].isEmpty()) {
                TextView sub = new TextView(this);
                sub.setText(letters[idx]);
                sub.setTextColor(textSecondary);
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
                dtmfBannerWrap.setVisibility(View.VISIBLE);
                new Thread(() -> CallRepository.execute(
                        getApplicationContext(),
                        new AgentCommand(java.util.UUID.randomUUID().toString(), "dtmf", callId, key)
                ), "itamas-local-dtmf").start();
            });

            GridLayout.LayoutParams lp = new GridLayout.LayoutParams();
            lp.width = dp(66);
            lp.height = dp(66);
            lp.setMargins(dp(11), dp(5), dp(11), dp(5));
            grid.addView(keyCircle, lp);
        }
        wrap.addView(grid, new LinearLayout.LayoutParams(-2, -2));

        TextView hideBtn = new TextView(this);
        hideBtn.setText(fa ? "پنهان کردن صفحه‌کلید" : "Hide Keypad");
        hideBtn.setTextColor(darkMode ? Color.rgb(125, 211, 252) : Color.rgb(37, 99, 235));
        hideBtn.setTextSize(12.5f);
        hideBtn.setTypeface(fontBold);
        hideBtn.setPadding(dp(18), dp(7), dp(18), dp(7));
        hideBtn.setBackground(glassCapsule(
                darkMode ? Color.argb(44, 59, 130, 246) : Color.argb(24, 37, 99, 235),
                darkMode ? Color.argb(105, 96, 165, 250) : Color.argb(72, 37, 99, 235),
                999));
        attachSpringPress(hideBtn);
        hideBtn.setOnClickListener(v -> toggleDtmfKeypad(false));
        wrap.addView(hideBtn, topMarginParams(8));
        return wrap;
    }

    private CallActionCircleView buildCallActionCircle(
            int startColor, int endColor, float rotationDeg, boolean shimmer, Runnable onClick) {
        CallActionCircleView circle = new CallActionCircleView(this, startColor, endColor, shimmer);
        circle.setImageDrawable(new HandsetVectorDrawable(dp(34)));
        circle.setRotation(rotationDeg);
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
        final int activeStart;
        final int activeEnd;

        GlassActionButton(String label, int iconKind, int activeStart, int activeEnd, Runnable onClick) {
            this.activeStart = activeStart;
            this.activeEnd = activeEnd;
            root = new LinearLayout(CallScreenActivity.this);
            root.setOrientation(LinearLayout.VERTICAL);
            root.setGravity(Gravity.CENTER_HORIZONTAL);

            circle = new FrameLayout(CallScreenActivity.this);
            iconView = new CallControlIconView(CallScreenActivity.this, iconKind);
            circle.addView(iconView, new FrameLayout.LayoutParams(dp(28), dp(28), Gravity.CENTER));
            circle.setElevation(0f);
            attachSpringPress(circle);
            circle.setOnClickListener(v -> {
                v.performHapticFeedback(HapticFeedbackConstants.KEYBOARD_TAP);
                onClick.run();
            });
            root.addView(circle, new LinearLayout.LayoutParams(dp(64), dp(64)));

            caption = controlCaption(label);
            root.addView(caption, topMarginParams(8));
            setSelectedState(false);
        }

        void setSelectedState(boolean active) {
            if (active) {
                circle.setBackground(glassCircle(activeStart, activeEnd, Color.argb(120, 255, 255, 255)));
                iconView.setVisualState(Color.WHITE, true);
                caption.setTextColor(darkMode ? Color.WHITE : activeStart);
            } else {
                circle.setBackground(glassCircle(
                        darkMode ? Color.argb(110, 36, 46, 68) : Color.argb(225, 241, 246, 254),
                        darkMode ? Color.argb(110, 24, 31, 48) : Color.argb(210, 228, 237, 251),
                        glassStroke));
                iconView.setVisualState(textPrimary, false);
                caption.setTextColor(textSecondary);
            }
        }
    }

    private TextView controlCaption(String text) {
        TextView tv = new TextView(this);
        tv.setText(text);
        tv.setTextColor(textSecondary);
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

    private Drawable glassCircle(int topFill, int bottomFill, int rimColor) {
        GradientDrawable base = new GradientDrawable(
                GradientDrawable.Orientation.TL_BR,
                new int[]{topFill, bottomFill});
        base.setShape(GradientDrawable.OVAL);
        if (rimColor != Color.TRANSPARENT) {
            base.setStroke(dp(1), rimColor);
        }
        return base;
    }

    private Drawable glassCapsule(int fillColor, int rimColor, int radiusDp) {
        GradientDrawable gd = new GradientDrawable();
        gd.setColor(fillColor);
        gd.setCornerRadius(dp(radiusDp));
        gd.setStroke(dp(1), rimColor);
        return gd;
    }

    private int contactAvatarAccent(String key) {
        int[] palette = {
                Color.rgb(16, 185, 129),
                Color.rgb(14, 165, 233),
                Color.rgb(99, 102, 241),
                Color.rgb(245, 158, 11),
                Color.rgb(236, 72, 153),
                Color.rgb(20, 184, 166)
        };
        int hash = (key == null || key.isEmpty()) ? 0 : Math.abs(key.hashCode());
        return palette[hash % palette.length];
    }

    private void attachSpringPress(View v) {
        v.setClickable(true);
        v.setFocusable(true);
        v.setOnTouchListener((view, event) -> {
            int act = event.getActionMasked();
            if (act == MotionEvent.ACTION_DOWN) {
                view.animate().cancel();
                view.animate().scaleX(0.91f).scaleY(0.91f).setDuration(85).start();
            } else if (act == MotionEvent.ACTION_UP || act == MotionEvent.ACTION_CANCEL) {
                view.animate().cancel();
                view.animate().scaleX(1f).scaleY(1f).setDuration(150).start();
            }
            return false;
        });
    }

    private void dispatchCallAction(String action) {
        boolean fa = AppLocalization.isPersian();
        if ("answer".equals(action)) {
            CallRepository.markLocalAndroidOwned(callId);
            statusLabel.setText(fa ? "در حال پاسخ روی اندروید…" : "Answering…");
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
        boolean fa = AppLocalization.isPersian();
        boolean ringing = "incoming".equals(TelecomStateMapper.toWireState(state));
        boolean dialing = state == Call.STATE_DIALING || state == Call.STATE_CONNECTING;
        int callMode = ringing ? MODE_RINGING : (dialing ? MODE_DIALING : MODE_ACTIVE);
        String number = CallRepository.number(callId);
        lookupContactNameAsync(number);

        boolean hasName = !resolvedContactName.isEmpty();
        String colorSeed = hasName ? resolvedContactName : number;
        int avPrimary = contactAvatarAccent(colorSeed);
        int avSecondary = callMode == MODE_RINGING
                ? Color.rgb(59, 130, 246)
                : (callMode == MODE_DIALING ? Color.rgb(139, 92, 246) : Color.rgb(6, 182, 212));
        avatarBadge.setBackground(glassCircle(avPrimary, avSecondary, Color.argb(145, 255, 255, 255)));

        if (hasName) {
            titleView.setText(resolvedContactName);
            titleView.setTextDirection(View.TEXT_DIRECTION_LOCALE);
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

        // Active SIM pill
        int slotIdx = CallRepository.slotIndex(this, callId);
        if (slotIdx >= 0) {
            simPill.setText(fa
                    ? ("سیم‌کارت " + AppLocalization.persianDigits(String.valueOf(slotIdx + 1)))
                    : ("SIM " + (slotIdx + 1)));
            simPill.setVisibility(View.VISIBLE);
        } else {
            simPill.setVisibility(View.GONE);
        }

        backdropView.setCallMode(callMode);
        avatarHalo.setCallMode(callMode, avPrimary);

        int orbColor;
        if (ringing) {
            orbColor = Color.rgb(14, 165, 233);
            statusLabel.setText(fa ? "تماس ورودی · آی‌تماس" : "Incoming Call · iTamas");
        } else if (dialing) {
            orbColor = Color.rgb(245, 158, 11);
            statusLabel.setText(fa ? "در حال برقراری تماس…" : "Calling…");
        } else {
            orbColor = Color.rgb(16, 185, 129);
            long connectAt = CallRepository.connectTimeMillis(callId);
            if (connectAt > 0L) {
                long sec = Math.max(0L, (System.currentTimeMillis() - connectAt) / 1000L);
                long mins = sec / 60L;
                long rem = sec % 60L;
                String rawTimer = String.format(java.util.Locale.US, "%02d:%02d", mins, rem);
                statusLabel.setText(AppLocalization.localizedDigits(rawTimer));
            } else {
                statusLabel.setText(fa ? "در حال مکالمه" : "Active Call");
            }
        }
        statusOrb.setState(true, orbColor);

        ringingControls.setVisibility(ringing ? View.VISIBLE : View.GONE);
        activeControls.setVisibility(ringing ? View.GONE : View.VISIBLE);
        if (acceptSonarHalo != null) acceptSonarHalo.setActive(ringing);

        if (!ringing) {
            boolean muted = iTamasInCallService.isLocalMicMuted();
            boolean spk = iTamasInCallService.isLocalSpeakerOn();
            muteButton.setSelectedState(muted);
            speakerButton.setSelectedState(spk);
            keypadButton.setSelectedState(keypadVisible);
            boolean showWave = !keypadVisible && callMode == MODE_ACTIVE;
            voiceWaveView.setVisibility(showWave ? View.VISIBLE : View.GONE);
            voiceWaveView.setMuted(muted);
        } else {
            voiceWaveView.setVisibility(View.GONE);
        }
    }

    private int dp(int value) {
        return Math.round(getResources().getDisplayMetrics().density * value);
    }

    // =========================================================================
    // Custom Live Aurora Glass Views for CallScreenActivity
    // =========================================================================

    /** Continuously animated Aurora Glass full-screen backdrop adapting to Light/Dark & Call Mode. */
    private static final class CallAuroraBackdropView extends View {
        private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final boolean dark;
        private int callMode = MODE_ACTIVE;
        private float phase;
        private ValueAnimator animator;

        CallAuroraBackdropView(Context ctx, boolean dark) {
            super(ctx);
            this.dark = dark;
            setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_NO);
        }

        void setCallMode(int next) {
            if (this.callMode == next) return;
            this.callMode = next;
            invalidate();
        }

        @Override protected void onAttachedToWindow() {
            super.onAttachedToWindow();
            if (!ValueAnimator.areAnimatorsEnabled()) return;
            if (animator != null) animator.cancel();
            animator = ValueAnimator.ofFloat(0f, 1f);
            animator.setDuration(7600);
            animator.setInterpolator(new LinearInterpolator());
            animator.setRepeatCount(ValueAnimator.INFINITE);
            animator.addUpdateListener(a -> {
                phase = (float) a.getAnimatedValue();
                invalidate();
            });
            animator.start();
        }

        @Override protected void onDetachedFromWindow() {
            if (animator != null) { animator.cancel(); animator = null; }
            super.onDetachedFromWindow();
        }

        @Override protected void onDraw(Canvas canvas) {
            int w = getWidth(), h = getHeight();
            if (w <= 0 || h <= 0) return;
            float d = getResources().getDisplayMetrics().density;

            paint.setStyle(Paint.Style.FILL);
            paint.setAlpha(255);
            if (dark) {
                paint.setShader(new LinearGradient(0, 0, 0, h,
                        Color.rgb(9, 13, 24), Color.rgb(4, 7, 14), Shader.TileMode.CLAMP));
            } else {
                paint.setShader(new LinearGradient(0, 0, 0, h,
                        Color.rgb(245, 250, 255), Color.rgb(232, 241, 253), Shader.TileMode.CLAMP));
            }
            canvas.drawRect(0, 0, w, h, paint);
            paint.setShader(null);

            int c1, c2, c3;
            if (callMode == MODE_RINGING) {
                c1 = Color.rgb(14, 165, 233);
                c2 = Color.rgb(99, 102, 241);
                c3 = Color.rgb(16, 185, 129);
            } else if (callMode == MODE_DIALING) {
                c1 = Color.rgb(245, 158, 11);
                c2 = Color.rgb(56, 189, 248);
                c3 = Color.rgb(139, 92, 246);
            } else {
                c1 = Color.rgb(16, 185, 129);
                c2 = Color.rgb(6, 182, 212);
                c3 = Color.rgb(59, 130, 246);
            }

            double ang = phase * Math.PI * 2.0;
            float maxDim = Math.max(w, h);
            drawOrb(canvas, w * (0.20f + 0.14f * (float) Math.cos(ang)),
                    h * (0.16f + 0.06f * (float) Math.sin(ang)),
                    maxDim * 0.50f, c1, dark ? 95 : 44);
            drawOrb(canvas, w * (0.84f + 0.12f * (float) Math.sin(ang + 1.2)),
                    h * (0.36f + 0.08f * (float) Math.cos(ang + 1.2)),
                    maxDim * 0.46f, c2, dark ? 86 : 38);
            drawOrb(canvas, w * (0.50f + 0.16f * (float) Math.cos(ang * 0.5 + 2.3)),
                    h * (0.86f + 0.05f * (float) Math.sin(ang)),
                    maxDim * 0.48f, c3, dark ? 76 : 34);

            // Subtle dot-matrix texture in top atmospheric band
            paint.setShader(null);
            paint.setColor(dark ? Color.argb(18, 255, 255, 255) : Color.argb(16, 15, 23, 42));
            float step = 20 * d;
            for (float gx = step; gx < w - step * 0.5f; gx += step) {
                for (float gy = step * 2f; gy < h * 0.42f; gy += step) {
                    canvas.drawCircle(gx, gy, 1.0f * d, paint);
                }
            }
        }

        private void drawOrb(Canvas canvas, float cx, float cy, float radius, int color, int alpha) {
            paint.setStyle(Paint.Style.FILL);
            paint.setAlpha(255);
            paint.setShader(new RadialGradient(cx, cy, Math.max(1f, radius),
                    Color.argb(alpha, Color.red(color), Color.green(color), Color.blue(color)),
                    Color.TRANSPARENT, Shader.TileMode.CLAMP));
            canvas.drawCircle(cx, cy, radius, paint);
            paint.setShader(null);
        }
    }

    /** Concentric sonar / radar halo around the caller monogram avatar. */
    private static final class CallerAvatarHaloView extends View {
        private final Paint ringPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint glowPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final RectF arcRect = new RectF();
        private final boolean dark;
        private int callMode = MODE_ACTIVE;
        private int accent = Color.rgb(16, 185, 129);
        private float phase;
        private ValueAnimator animator;

        CallerAvatarHaloView(Context ctx, boolean dark) {
            super(ctx);
            this.dark = dark;
            setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_NO);
        }

        void setCallMode(int nextMode, int nextAccent) {
            if (callMode == nextMode && accent == nextAccent) return;
            callMode = nextMode;
            accent = nextAccent;
            invalidate();
        }

        @Override protected void onAttachedToWindow() {
            super.onAttachedToWindow();
            if (!ValueAnimator.areAnimatorsEnabled()) return;
            if (animator != null) animator.cancel();
            animator = ValueAnimator.ofFloat(0f, 1f);
            animator.setDuration(2200);
            animator.setInterpolator(new LinearInterpolator());
            animator.setRepeatCount(ValueAnimator.INFINITE);
            animator.addUpdateListener(a -> {
                phase = (float) a.getAnimatedValue();
                invalidate();
            });
            animator.start();
        }

        @Override protected void onDetachedFromWindow() {
            if (animator != null) { animator.cancel(); animator = null; }
            super.onDetachedFromWindow();
        }

        @Override protected void onDraw(Canvas canvas) {
            float w = getWidth(), h = getHeight();
            if (w <= 0 || h <= 0) return;
            float d = getResources().getDisplayMetrics().density;
            float cx = w / 2f, cy = h / 2f;
            float innerR = 48 * d;
            float maxR = Math.min(w, h) * 0.49f;
            float pulse = (float) (0.5 + 0.5 * Math.sin(phase * Math.PI * 2.0));

            int haloColor = callMode == MODE_RINGING ? Color.rgb(14, 165, 233)
                    : (callMode == MODE_DIALING ? Color.rgb(245, 158, 11) : accent);

            // Soft ambient aura
            glowPaint.setStyle(Paint.Style.FILL);
            glowPaint.setAlpha(255);
            glowPaint.setShader(new RadialGradient(cx, cy, maxR,
                    Color.argb(dark ? (int) (55 + 25 * pulse) : (int) (36 + 18 * pulse),
                            Color.red(haloColor), Color.green(haloColor), Color.blue(haloColor)),
                    Color.TRANSPARENT, Shader.TileMode.CLAMP));
            canvas.drawCircle(cx, cy, maxR, glowPaint);
            glowPaint.setShader(null);

            ringPaint.setStyle(Paint.Style.STROKE);
            ringPaint.setStrokeCap(Paint.Cap.ROUND);

            if (callMode == MODE_RINGING) {
                // 3 expanding sonar wave rings
                for (int i = 0; i < 3; i++) {
                    float rp = (phase + i / 3f) % 1f;
                    float rad = innerR + (maxR - innerR) * rp;
                    int alpha = (int) ((1f - rp) * (dark ? 185 : 155));
                    ringPaint.setStrokeWidth(2.0f * d);
                    ringPaint.setColor(Color.argb(Math.max(0, alpha),
                            Color.red(haloColor), Color.green(haloColor), Color.blue(haloColor)));
                    canvas.drawCircle(cx, cy, rad, ringPaint);
                }
            } else if (callMode == MODE_DIALING) {
                // Rotating dual radar sweep arcs
                float r1 = innerR + 9 * d;
                ringPaint.setStrokeWidth(2.2f * d);
                ringPaint.setColor(Color.argb(dark ? 195 : 165,
                        Color.red(haloColor), Color.green(haloColor), Color.blue(haloColor)));
                arcRect.set(cx - r1, cy - r1, cx + r1, cy + r1);
                canvas.drawArc(arcRect, phase * 360f, 115f, false, ringPaint);
                canvas.drawArc(arcRect, phase * 360f + 180f, 95f, false, ringPaint);
            } else {
                // Calm breathing dual halo rings during active call
                float r1 = innerR + (6 + 5 * pulse) * d;
                float r2 = innerR + (14 + 7 * (1f - pulse)) * d;
                ringPaint.setStrokeWidth(1.6f * d);
                ringPaint.setColor(Color.argb(dark ? 110 : 88,
                        Color.red(haloColor), Color.green(haloColor), Color.blue(haloColor)));
                canvas.drawCircle(cx, cy, r1, ringPaint);
                ringPaint.setStrokeWidth(1.2f * d);
                ringPaint.setColor(Color.argb(dark ? 58 : 48,
                        Color.red(haloColor), Color.green(haloColor), Color.blue(haloColor)));
                canvas.drawCircle(cx, cy, r2, ringPaint);
            }
        }
    }

    /** Expanding emerald sonar rings behind the incoming call Accept button. */
    private static final class AcceptSonarHaloView extends View {
        private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private boolean active;
        private float phase;
        private ValueAnimator animator;

        AcceptSonarHaloView(Context ctx) {
            super(ctx);
            setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_NO);
        }

        void setActive(boolean next) {
            if (active == next) return;
            active = next;
            if (isAttachedToWindow()) {
                if (active) startAnim();
                else stopAnim();
            }
            invalidate();
        }

        @Override protected void onAttachedToWindow() {
            super.onAttachedToWindow();
            if (active) startAnim();
        }

        @Override protected void onDetachedFromWindow() {
            stopAnim();
            super.onDetachedFromWindow();
        }

        private void startAnim() {
            if (!ValueAnimator.areAnimatorsEnabled() || animator != null) return;
            animator = ValueAnimator.ofFloat(0f, 1f);
            animator.setDuration(1500);
            animator.setInterpolator(new LinearInterpolator());
            animator.setRepeatCount(ValueAnimator.INFINITE);
            animator.addUpdateListener(a -> {
                phase = (float) a.getAnimatedValue();
                invalidate();
            });
            animator.start();
        }

        private void stopAnim() {
            if (animator != null) { animator.cancel(); animator = null; }
            phase = 0f;
        }

        @Override protected void onDraw(Canvas canvas) {
            if (!active) return;
            float w = getWidth(), h = getHeight();
            if (w <= 0 || h <= 0) return;
            float d = getResources().getDisplayMetrics().density;
            float cx = w / 2f, cy = h / 2f;
            float baseR = 39 * d;
            float maxR = Math.min(w, h) * 0.49f;
            paint.setStyle(Paint.Style.STROKE);
            paint.setStrokeWidth(2.2f * d);
            for (int i = 0; i < 2; i++) {
                float rp = (phase + i * 0.5f) % 1f;
                float r = baseR + (maxR - baseR) * rp;
                int a = (int) ((1f - rp) * 180f);
                paint.setColor(Color.argb(Math.max(0, a), 16, 185, 129));
                canvas.drawCircle(cx, cy, r, paint);
            }
        }
    }

    /** Live 7-bar animated voice waveform pill shown during an active call. */
    private static final class LiveVoiceWaveView extends View {
        private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final RectF barRect = new RectF();
        private final boolean dark;
        private boolean muted;
        private float phase;
        private ValueAnimator animator;

        LiveVoiceWaveView(Context ctx, boolean dark) {
            super(ctx);
            this.dark = dark;
            setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_NO);
        }

        void setMuted(boolean isMuted) {
            if (muted == isMuted) return;
            muted = isMuted;
            invalidate();
        }

        @Override protected void onAttachedToWindow() {
            super.onAttachedToWindow();
            if (!ValueAnimator.areAnimatorsEnabled()) return;
            if (animator != null) animator.cancel();
            animator = ValueAnimator.ofFloat(0f, 1f);
            animator.setDuration(1300);
            animator.setInterpolator(new LinearInterpolator());
            animator.setRepeatCount(ValueAnimator.INFINITE);
            animator.addUpdateListener(a -> {
                phase = (float) a.getAnimatedValue();
                invalidate();
            });
            animator.start();
        }

        @Override protected void onDetachedFromWindow() {
            if (animator != null) { animator.cancel(); animator = null; }
            super.onDetachedFromWindow();
        }

        @Override protected void onDraw(Canvas canvas) {
            float w = getWidth(), h = getHeight();
            if (w <= 0 || h <= 0) return;
            int bars = 7;
            float gap = w * 0.065f;
            float barW = (w - gap * (bars - 1)) / bars;
            float cy = h / 2f;
            int cA = muted ? Color.rgb(244, 63, 94) : Color.rgb(16, 185, 129);
            int cB = muted ? Color.rgb(251, 113, 133) : Color.rgb(14, 165, 233);
            paint.setStyle(Paint.Style.FILL);
            paint.setAlpha(255);
            paint.setShader(new LinearGradient(0, 0, w, 0, cA, cB, Shader.TileMode.CLAMP));
            for (int i = 0; i < bars; i++) {
                float env = 1f - Math.abs(i - 3f) / 4.2f;
                float frac = muted ? 0.20f
                        : (0.24f + 0.72f * env * (float) (0.5 + 0.5 * Math.sin(phase * Math.PI * 2.0 + i * 0.95)));
                float bh = Math.max(barW, h * frac);
                float x = i * (barW + gap);
                barRect.set(x, cy - bh / 2f, x + barW, cy + bh / 2f);
                canvas.drawRoundRect(barRect, barW / 2f, barW / 2f, paint);
            }
            paint.setShader(null);
        }
    }

    /** Vivid 100%-opaque circular Shimmer Call/End button with zero drop-shadow artifacts. */
    private static final class CallActionCircleView extends ImageView {
        private final Paint bgPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint sheenPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint shimmerPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint borderPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Path clipPath = new Path();
        private final int startColor;
        private final int endColor;
        private final boolean shimmerEnabled;
        private float phase;
        private ValueAnimator animator;

        CallActionCircleView(Context ctx, int startColor, int endColor, boolean shimmerEnabled) {
            super(ctx);
            this.startColor = startColor;
            this.endColor = endColor;
            this.shimmerEnabled = shimmerEnabled;
            setWillNotDraw(false);
            setScaleType(ScaleType.CENTER);
            setStateListAnimator(null);
            setElevation(0f);
        }

        @Override protected void onAttachedToWindow() {
            super.onAttachedToWindow();
            if (!shimmerEnabled || !ValueAnimator.areAnimatorsEnabled()) return;
            if (animator != null) animator.cancel();
            animator = ValueAnimator.ofFloat(0f, 1f);
            animator.setDuration(2600);
            animator.setInterpolator(new LinearInterpolator());
            animator.setRepeatCount(ValueAnimator.INFINITE);
            animator.addUpdateListener(a -> {
                phase = (float) a.getAnimatedValue();
                invalidate();
            });
            animator.start();
        }

        @Override protected void onDetachedFromWindow() {
            if (animator != null) { animator.cancel(); animator = null; }
            super.onDetachedFromWindow();
        }

        @Override protected void onDraw(Canvas canvas) {
            float d = getResources().getDisplayMetrics().density;
            float w = getWidth(), h = getHeight();
            if (w > 0 && h > 0) {
                float cx = w / 2f, cy = h / 2f;
                float r = Math.min(w, h) / 2f - 1f * d;

                clipPath.reset();
                clipPath.addCircle(cx, cy, r, Path.Direction.CW);
                int save = canvas.save();
                canvas.clipPath(clipPath);

                bgPaint.setStyle(Paint.Style.FILL);
                bgPaint.setAlpha(255);
                bgPaint.setShader(new LinearGradient(cx - r, cy - r, cx + r, cy + r,
                        startColor, endColor, Shader.TileMode.CLAMP));
                canvas.drawCircle(cx, cy, r, bgPaint);
                bgPaint.setShader(null);

                // Glossy top glass sheen
                sheenPaint.setStyle(Paint.Style.FILL);
                sheenPaint.setAlpha(255);
                sheenPaint.setShader(new LinearGradient(cx, cy - r, cx, cy,
                        Color.argb(66, 255, 255, 255), Color.TRANSPARENT, Shader.TileMode.CLAMP));
                canvas.drawCircle(cx, cy - r * 0.08f, r * 0.90f, sheenPaint);
                sheenPaint.setShader(null);

                // Diagonal shimmer sweep
                if (shimmerEnabled && phase < 0.48f) {
                    float t = phase / 0.48f;
                    float bandW = w * 0.45f;
                    float sx = -bandW + (w + bandW * 2f) * t;
                    shimmerPaint.setStyle(Paint.Style.FILL);
                    shimmerPaint.setAlpha(255);
                    shimmerPaint.setShader(new LinearGradient(
                            sx, 0, sx + bandW, h * 0.65f,
                            new int[]{Color.TRANSPARENT, Color.argb(88, 255, 255, 255), Color.TRANSPARENT},
                            new float[]{0f, 0.5f, 1f}, Shader.TileMode.CLAMP));
                    canvas.drawRect(0, 0, w, h, shimmerPaint);
                    shimmerPaint.setShader(null);
                }

                // Crisp rim highlight
                borderPaint.setStyle(Paint.Style.STROKE);
                borderPaint.setStrokeWidth(1.2f * d);
                borderPaint.setColor(Color.argb(85, 255, 255, 255));
                canvas.drawCircle(cx, cy, r - 0.6f * d, borderPaint);

                canvas.restoreToCount(save);
            }
            super.onDraw(canvas);
        }
    }

    /** Crisp vector icons for Mute, Keypad, and Speaker circular buttons. */
    private static final class CallControlIconView extends View {
        static final int ICON_MUTE = 1;
        static final int ICON_KEYPAD = 2;
        static final int ICON_SPEAKER = 3;

        private final int kind;
        private final Paint strokePaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint fillPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private int tint = Color.WHITE;
        private boolean activeState = false;

        CallControlIconView(Context ctx, int kind) {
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
                c.drawRoundRect(new RectF(9.2f * s, 3.2f * s, 14.8f * s, 13.4f * s), 2.8f * s, 2.8f * s, fillPaint);
                c.drawArc(new RectF(6.2f * s, 7.2f * s, 17.8f * s, 17.2f * s), 0f, 180f, false, strokePaint);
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

    /** Crisp white handset vector drawable. */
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
        @Override public void setColorFilter(ColorFilter cf) { paint.setColorFilter(cf); }
        @Override public int getOpacity() { return PixelFormat.TRANSLUCENT; }
    }
}
