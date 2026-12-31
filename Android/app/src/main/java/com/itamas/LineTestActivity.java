package com.itamas;

import android.app.Activity;
import android.content.Context;
import android.content.SharedPreferences;
import android.content.res.Configuration;
import android.graphics.Color;
import android.graphics.Insets;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.graphics.text.LineBreaker;
import android.os.Build;
import android.os.Bundle;
import android.os.Handler;
import android.os.Looper;
import android.os.SystemClock;
import android.telecom.Call;
import android.telephony.PhoneNumberUtils;
import android.text.InputType;
import android.text.TextUtils;
import android.view.Gravity;
import android.view.MotionEvent;
import android.view.View;
import android.view.ViewGroup;
import android.view.WindowInsets;
import android.view.WindowManager;
import android.view.animation.DecelerateInterpolator;
import android.widget.EditText;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;
import java.security.SecureRandom;
import java.util.HashMap;
import java.util.Map;

/**
 * Aurora Glass two-way call audio diagnostic and route-selection screen.
 * Tests all supported Android 13+ audio routes with live iPhone-mic (TX) and
 * contact (RX) audio graphs, animated visual feedback, and real-contact confirmation.
 */
public final class LineTestActivity extends Activity {
    private static final String THEME_PREFS = "itamas_appearance";
    private static volatile LineTrial active;
    private static volatile long expiry;

    private final int[] modes = "samsung".equalsIgnoreCase(Build.MANUFACTURER)
            ? new int[]{5, 6, 4, 8, 9, 10, 11, 7}
            : new int[]{5, 6, 4, 8, 9, 10, 11};
    private final boolean fa = AppLocalization.isPersian();
    private final Handler main = new Handler(Looper.getMainLooper());
    private final Map<Integer, LineTestVisuals.OptionIconView> routeIcons = new HashMap<>();
    private final Map<Integer, TextView> routeBadges = new HashMap<>();
    private final Map<Integer, LinearLayout> routeRows = new HashMap<>();

    private boolean darkMode;
    private int BG, SURFACE, BORDER, PRIMARY, CYAN, BLUE, VIOLET, TEXT, MUTED, WARNING, DANGER;
    private Typeface vazirRegular, vazirBold;

    private LineTrial mine;
    private LineTrial step;
    private int index;
    private int best, bestMs;
    private String results = "";
    private String secret;
    private boolean heard;
    private boolean probing;
    private long checked;
    private long reactionHoldUntil;

    private HomeVisuals.AuroraAccentBanner heroBanner;
    private LineTestVisuals.LineTestSceneView sceneView;
    private LineTestVisuals.DualAudioGraphView audioGraphView;
    private TextView heroTitle, statusText, savedPill, telemetryText, secretCodeView;
    private LinearLayout setupCard, activeCard, challengeCard, secretBox, graphCard, routesCard;
    private EditText numberInput, codeInput;
    private HomeVisuals.ShimmerActionButton startButton, confirmButton;
    private LinearLayout nextRouteButton, stopButton, resetButton;
    private LineTestVisuals.OptionIconView resetIcon;

    private String tr(String persian, String english) { return fa ? persian : english; }
    private int dp(int x) { return Math.round(x * getResources().getDisplayMetrics().density); }
    private static long now() { return SystemClock.elapsedRealtime(); }
    private static String digits(String s) { return PhoneNumberUtils.normalizeNumber(s); }

    public static synchronized LineTrial bind(String key) {
        LineTrial t = active;
        if (t == null || t.closed || !t.call.isEmpty() || now() > expiry || CallRepository.callIDs().size() != 1
                || !CallRepository.isOutgoing(key) || !CallRepository.isRemoteOwned(key)
                || !t.number.equals(digits(CallRepository.number(key)))) return null;
        t.call = key;
        return t;
    }

    private void loadAppearanceAndFonts() {
        SharedPreferences themePrefs = getSharedPreferences(THEME_PREFS, Context.MODE_PRIVATE);
        boolean systemDark = (getResources().getConfiguration().uiMode & Configuration.UI_MODE_NIGHT_MASK)
                == Configuration.UI_MODE_NIGHT_YES;
        darkMode = themePrefs.contains("dark") ? themePrefs.getBoolean("dark", systemDark) : systemDark;
        setTheme(darkMode ? android.R.style.Theme_Material_NoActionBar
                : android.R.style.Theme_Material_Light_NoActionBar);

        BG = darkMode ? Color.rgb(0, 0, 0) : Color.rgb(243, 245, 255);
        SURFACE = darkMode ? Color.rgb(16, 16, 16) : Color.WHITE;
        BORDER = darkMode ? Color.rgb(55, 55, 55) : Color.rgb(214, 221, 241);
        PRIMARY = darkMode ? Color.rgb(57, 211, 156) : Color.rgb(20, 157, 111);
        CYAN = darkMode ? Color.rgb(78, 211, 231) : Color.rgb(0, 141, 166);
        BLUE = darkMode ? Color.rgb(126, 174, 255) : Color.rgb(47, 128, 237);
        VIOLET = darkMode ? Color.rgb(167, 139, 250) : Color.rgb(124, 58, 237);
        TEXT = darkMode ? Color.rgb(239, 244, 255) : Color.rgb(30, 39, 66);
        MUTED = darkMode ? Color.rgb(178, 193, 218) : Color.rgb(91, 105, 132);
        WARNING = darkMode ? Color.rgb(255, 194, 105) : Color.rgb(176, 108, 12);
        DANGER = darkMode ? Color.rgb(255, 116, 139) : Color.rgb(218, 55, 83);

        try { vazirRegular = Typeface.createFromAsset(getAssets(), "fonts/Vazirmatn-Regular.ttf"); }
        catch (Exception ignored) { vazirRegular = Typeface.DEFAULT; }
        try { vazirBold = Typeface.createFromAsset(getAssets(), "fonts/Vazirmatn-Bold.ttf"); }
        catch (Exception ignored) { vazirBold = Typeface.DEFAULT_BOLD; }
    }

    private Typeface uiFont(boolean bold) {
        return bold ? (vazirBold != null ? vazirBold : Typeface.DEFAULT_BOLD)
                    : (vazirRegular != null ? vazirRegular : Typeface.DEFAULT);
    }

    private GradientDrawable glassCardBg(int radiusDp) {
        GradientDrawable g = new GradientDrawable(
                GradientDrawable.Orientation.TL_BR,
                darkMode ? new int[]{Color.argb(232, 24, 31, 46), Color.argb(232, 16, 22, 34)}
                         : new int[]{Color.argb(242, 255, 255, 255), Color.argb(242, 244, 249, 255)});
        g.setCornerRadius(dp(radiusDp));
        g.setStroke(dp(1), darkMode ? Color.argb(58, 148, 163, 184) : Color.argb(145, 203, 213, 225));
        return g;
    }

    private GradientDrawable pillBg(int fill, int stroke, int radiusDp) {
        GradientDrawable g = new GradientDrawable();
        g.setColor(fill);
        g.setCornerRadius(dp(radiusDp));
        if (stroke != Color.TRANSPARENT) g.setStroke(dp(1), stroke);
        return g;
    }

    private LinearLayout glassCard() {
        LinearLayout card = new LinearLayout(this);
        card.setOrientation(LinearLayout.VERTICAL);
        card.setLayoutDirection(fa ? View.LAYOUT_DIRECTION_RTL : View.LAYOUT_DIRECTION_LTR);
        card.setPadding(dp(16), dp(16), dp(16), dp(16));
        card.setBackground(glassCardBg(22));
        card.setElevation(dp(3));
        return card;
    }

    private LinearLayout rowLayout() {
        LinearLayout r = new LinearLayout(this);
        r.setOrientation(LinearLayout.HORIZONTAL);
        r.setLayoutDirection(fa ? View.LAYOUT_DIRECTION_RTL : View.LAYOUT_DIRECTION_LTR);
        r.setGravity(Gravity.CENTER_VERTICAL);
        return r;
    }

    private TextView styledText(String text, float sp, int color, boolean bold, boolean justify) {
        TextView tv = new TextView(this);
        tv.setText(text);
        tv.setTextSize(sp);
        tv.setTextColor(color);
        tv.setTypeface(uiFont(bold));
        tv.setLayoutDirection(fa ? View.LAYOUT_DIRECTION_RTL : View.LAYOUT_DIRECTION_LTR);
        if (justify) {
            tv.setGravity(Gravity.START);
            tv.setTextAlignment(View.TEXT_ALIGNMENT_VIEW_START);
            tv.setLineSpacing(dp(3), 1.05f);
            if (Build.VERSION.SDK_INT >= 29) {
                tv.setJustificationMode(LineBreaker.JUSTIFICATION_MODE_INTER_WORD);
            }
        } else {
            tv.setGravity(Gravity.START);
        }
        return tv;
    }

    private void animatePress(View v) {
        v.setOnTouchListener((view, event) -> {
            int action = event.getActionMasked();
            if (action == MotionEvent.ACTION_DOWN) {
                view.animate().cancel();
                view.animate().scaleX(0.965f).scaleY(0.965f).setDuration(90).start();
            } else if (action == MotionEvent.ACTION_UP || action == MotionEvent.ACTION_CANCEL) {
                view.animate().cancel();
                view.animate().scaleX(1f).scaleY(1f).setDuration(150).start();
            }
            return false;
        });
    }

    private void shakeView(View v) {
        if (v == null) return;
        v.animate().cancel();
        v.setTranslationX(0f);
        v.animate().translationX(dp(8)).setDuration(55)
                .withEndAction(() -> v.animate().translationX(-dp(8)).setDuration(55)
                        .withEndAction(() -> v.animate().translationX(dp(5)).setDuration(50)
                                .withEndAction(() -> v.animate().translationX(0f).setDuration(50).start()).start()).start()).start();
    }

    private void revealCard(View card, int order) {
        card.setAlpha(0f);
        card.setTranslationY(dp(12));
        card.animate().alpha(1f).translationY(0f)
                .setStartDelay(order * 55L).setDuration(260)
                .setInterpolator(new DecelerateInterpolator(1.6f)).start();
    }

    private LinearLayout.LayoutParams matchWrapTop(int topDp) {
        LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        lp.topMargin = dp(topDp);
        return lp;
    }

    private HomeVisuals.ShimmerActionButton buildShimmerButton(String title, boolean connectedStyle) {
        HomeVisuals.ShimmerActionButton btn = new HomeVisuals.ShimmerActionButton(this);
        btn.setConnectedStyle(connectedStyle);
        btn.setText(title);
        btn.setTextSize(14);
        btn.setTextColor(Color.WHITE);
        btn.setTypeface(uiFont(true));
        btn.setGravity(Gravity.CENTER);
        btn.setMaxLines(1);
        btn.setEllipsize(TextUtils.TruncateAt.END);
        btn.setShowActionBadge(true);
        btn.setMinHeight(dp(48));
        btn.setPaddingRelative(dp(20), dp(10), dp(40), dp(10));
        animatePress(btn);
        return btn;
    }

    private LinearLayout buildActionRowButton(int iconKind, int accent, String title, String subtitle, Runnable action) {
        LinearLayout btn = rowLayout();
        btn.setPadding(dp(12), dp(11), dp(12), dp(11));
        btn.setBackground(pillBg(
                Color.argb(darkMode ? 36 : 20, Color.red(accent), Color.green(accent), Color.blue(accent)),
                Color.argb(darkMode ? 90 : 75, Color.red(accent), Color.green(accent), Color.blue(accent)),
                18));
        btn.setClickable(true);
        btn.setFocusable(true);
        animatePress(btn);

        LineTestVisuals.OptionIconView icon = new LineTestVisuals.OptionIconView(this, darkMode, iconKind, accent);
        btn.addView(icon, new LinearLayout.LayoutParams(dp(38), dp(38)));
        if (iconKind == LineTestVisuals.ICON_RESET) resetIcon = icon;

        LinearLayout copy = new LinearLayout(this);
        copy.setOrientation(LinearLayout.VERTICAL);
        copy.setLayoutDirection(fa ? View.LAYOUT_DIRECTION_RTL : View.LAYOUT_DIRECTION_LTR);
        TextView t = styledText(title, 14, TEXT, true, false);
        copy.addView(t);
        if (subtitle != null && !subtitle.isEmpty()) {
            TextView sub = styledText(subtitle, 11.5f, MUTED, false, true);
            copy.addView(sub, matchWrapTop(2));
        }
        LinearLayout.LayoutParams copyLp = new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f);
        copyLp.setMarginStart(dp(10));
        btn.addView(copy, copyLp);

        btn.setOnClickListener(v -> action.run());
        return btn;
    }

    @Override protected void onCreate(Bundle savedInstanceState) {
        loadAppearanceAndFonts();
        super.onCreate(savedInstanceState);

        getWindow().setStatusBarColor(BG);
        getWindow().setNavigationBarColor(BG);
        getWindow().getDecorView().setSystemUiVisibility(darkMode ? 0
                : View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR | View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR);

        FrameLayout shell = new FrameLayout(this);
        shell.setLayoutDirection(fa ? View.LAYOUT_DIRECTION_RTL : View.LAYOUT_DIRECTION_LTR);
        shell.setBackgroundColor(BG);

        // Ambient Aurora Glass animated backdrop (identical to MainActivity)
        shell.addView(new HomeVisuals.AmbientAuroraBackdrop(this, darkMode),
                new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));

        ScrollView scroll = new ScrollView(this);
        scroll.setFillViewport(true);
        scroll.setVerticalScrollBarEnabled(false);

        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setLayoutDirection(fa ? View.LAYOUT_DIRECTION_RTL : View.LAYOUT_DIRECTION_LTR);
        root.setPadding(dp(16), dp(14), dp(16), dp(28));
        scroll.addView(root, new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        shell.addView(scroll, new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));

        shell.setOnApplyWindowInsetsListener((view, insets) -> {
            if (Build.VERSION.SDK_INT >= 30) {
                Insets bars = insets.getInsets(WindowInsets.Type.systemBars());
                Insets ime = insets.getInsets(WindowInsets.Type.ime());
                root.setPadding(dp(16), bars.top + dp(12), dp(16), Math.max(bars.bottom, ime.bottom) + dp(24));
            }
            return insets;
        });
        setContentView(shell);

        // 1. Aurora Header (matches MainActivity.settingsSubpageHeader)
        LinearLayout header = rowLayout();
        TextView heading = styledText(tr("آزمون صدای دوطرفه", "Two-way audio test"), 22, TEXT, true, false);
        heading.setMaxLines(1);
        heading.setEllipsize(TextUtils.TruncateAt.END);
        header.addView(heading, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f));

        TextView backPill = styledText(tr("بازگشت ›", "‹ Back"), 12, BLUE, true, false);
        backPill.setGravity(Gravity.CENTER);
        backPill.setPadding(dp(13), dp(7), dp(13), dp(7));
        backPill.setBackground(pillBg(
                Color.argb(darkMode ? 44 : 22, Color.red(BLUE), Color.green(BLUE), Color.blue(BLUE)),
                Color.argb(darkMode ? 95 : 65, Color.red(BLUE), Color.green(BLUE), Color.blue(BLUE)),
                999));
        animatePress(backPill);
        backPill.setOnClickListener(v -> finish());
        LinearLayout.LayoutParams backLp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        backLp.setMarginStart(dp(10));
        header.addView(backPill, backLp);
        root.addView(header, matchWrapTop(0));

        // 2. Hero Aurora Stage Card with Animated Scene + Status
        heroBanner = new HomeVisuals.AuroraAccentBanner(this, darkMode, PRIMARY, CYAN);
        heroBanner.setCornerDp(24f);
        heroBanner.setElevation(dp(4));

        LinearLayout heroInner = new LinearLayout(this);
        heroInner.setOrientation(LinearLayout.VERTICAL);
        heroInner.setLayoutDirection(fa ? View.LAYOUT_DIRECTION_RTL : View.LAYOUT_DIRECTION_LTR);
        heroInner.setPadding(dp(16), dp(14), dp(16), dp(16));

        LinearLayout heroTop = rowLayout();
        heroTitle = styledText(tr("بررسی هوشمند مسیرهای صوتی", "Smart audio route diagnostics"), 15, TEXT, true, false);
        heroTop.addView(heroTitle, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f));

        savedPill = styledText("", 11, PRIMARY, true, false);
        savedPill.setGravity(Gravity.CENTER);
        savedPill.setPadding(dp(10), dp(4), dp(10), dp(4));
        savedPill.setBackground(pillBg(
                Color.argb(darkMode ? 50 : 28, Color.red(PRIMARY), Color.green(PRIMARY), Color.blue(PRIMARY)),
                Color.argb(darkMode ? 105 : 85, Color.red(PRIMARY), Color.green(PRIMARY), Color.blue(PRIMARY)),
                999));
        heroTop.addView(savedPill);
        heroInner.addView(heroTop);

        sceneView = new LineTestVisuals.LineTestSceneView(this, darkMode, uiFont(true));
        LinearLayout.LayoutParams sceneLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(148));
        sceneLp.topMargin = dp(8);
        heroInner.addView(sceneView, sceneLp);

        statusText = styledText("", 13, MUTED, false, true);
        heroInner.addView(statusText, matchWrapTop(6));

        heroBanner.addView(heroInner, new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        root.addView(heroBanner, matchWrapTop(12));
        revealCard(heroBanner, 0);

        // 3. Live Dual-Channel Audio Graph Card (iPhone Mic TX + Contact RX)
        graphCard = glassCard();
        LinearLayout graphHeader = rowLayout();
        TextView graphTitle = styledText(
                tr("مانیتور زندهٔ میکروفون آیفون و صدای مخاطب", "Live iPhone mic & contact audio graphs"),
                14.5f, TEXT, true, false);
        graphHeader.addView(graphTitle, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f));
        graphCard.addView(graphHeader);

        audioGraphView = new LineTestVisuals.DualAudioGraphView(this, darkMode, fa, uiFont(false), uiFont(true));
        LinearLayout.LayoutParams graphLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(176));
        graphLp.topMargin = dp(10);
        graphCard.addView(audioGraphView, graphLp);

        telemetryText = styledText(
                tr("با برقراری تماس، نوارهای زندهٔ میکروفون آیفون و صدای دریافتی مخاطب در لحظه نمایش داده می‌شوند.",
                   "Once the call connects, live waveforms for both iPhone microphone and contact voice animate in real time."),
                12, MUTED, false, true);
        graphCard.addView(telemetryText, matchWrapTop(8));
        root.addView(graphCard, matchWrapTop(12));
        revealCard(graphCard, 1);

        // 4. Setup Card (Friend Contact Number + Start Test + Reset) — NO IVR!
        setupCard = glassCard();
        TextView setupTitle = styledText(tr("شروع آزمون دوطرفه با مخاطب واقعی", "Start two-way test with a contact"), 15, TEXT, true, false);
        setupCard.addView(setupTitle);

        TextView guideText = styledText(
                tr("شمارهٔ یک دوست یا مخاطب مطمئن را وارد کنید، سپس از داخل آی‌تماس آیفون روی اتصال بلوتوث با همین شماره تماس بگیرید. برنامه به‌صورت مرحله‌ای "
                        + modes.length + " روش مختلف مسیر صدا را روی همین تماس بررسی و سریع‌ترین مسیر بدون نشتی را ذخیره می‌کند. هزینهٔ تماس طبق تعرفهٔ سیم‌کارت شما محاسبه می‌شود.",
                   "Enter a trusted friend's number, then dial the same number from iTamas on iPhone over Bluetooth. The app sweeps "
                        + modes.length + " distinct call audio routes on this call and saves the fastest leak-free route. Standard carrier call charges apply."),
                13, MUTED, false, true);
        setupCard.addView(guideText, matchWrapTop(8));

        numberInput = new EditText(this);
        numberInput.setInputType(InputType.TYPE_CLASS_PHONE);
        numberInput.setTextSize(16);
        numberInput.setTextColor(TEXT);
        numberInput.setHintTextColor(MUTED);
        numberInput.setTypeface(uiFont(true));
        numberInput.setGravity(Gravity.CENTER);
        numberInput.setHint(tr("شمارهٔ مخاطب (مثلاً 0912...)", "Contact number (e.g. +1...)"));
        numberInput.setPadding(dp(14), dp(13), dp(14), dp(13));
        numberInput.setBackground(pillBg(
                darkMode ? Color.argb(180, 14, 20, 32) : Color.rgb(239, 244, 255),
                darkMode ? Color.argb(95, 78, 211, 231) : Color.argb(145, 148, 163, 184),
                16));
        setupCard.addView(numberInput, matchWrapTop(14));

        startButton = buildShimmerButton(tr("شروع آزمون دوطرفه با مخاطب", "Start two-way contact test"), true);
        startButton.setOnClickListener(v -> arm());
        setupCard.addView(startButton, matchWrapTop(12));

        resetButton = buildActionRowButton(
                LineTestVisuals.ICON_RESET,
                WARNING,
                tr("بازنشانی مسیر ذخیره‌شده", "Reset saved route"),
                tr("حذف مسیر انتخابی آزمون و بازگشت به حالت انتخاب خودکار پیش‌فرض پل صوتی.",
                   "Clear the saved test route and return to the bridge's default automatic selection."),
                () -> {
                    AutomaticCallRoute.forgetTest();
                    index = 0;
                    if (resetIcon != null) {
                        resetIcon.animate().rotationBy(-360f).setDuration(420).start();
                    }
                    summary(tr("مسیر ذخیره‌شده با موفقیت بازنشانی شد و حالت خودکار فعال است.",
                            "Saved route cleared; automatic routing is now active."),
                            LineTestVisuals.STAGE_IDLE);
                });
        setupCard.addView(resetButton, matchWrapTop(10));
        root.addView(setupCard, matchWrapTop(12));
        revealCard(setupCard, 2);

        // 5. Active Call / Verification Challenge Card
        activeCard = glassCard();
        activeCard.setVisibility(View.GONE);

        challengeCard = new LinearLayout(this);
        challengeCard.setOrientation(LinearLayout.VERTICAL);
        challengeCard.setLayoutDirection(fa ? View.LAYOUT_DIRECTION_RTL : View.LAYOUT_DIRECTION_LTR);
        challengeCard.setVisibility(View.GONE);

        secretBox = new LinearLayout(this);
        secretBox.setOrientation(LinearLayout.VERTICAL);
        secretBox.setGravity(Gravity.CENTER_HORIZONTAL);
        secretBox.setPadding(dp(14), dp(12), dp(14), dp(12));
        secretBox.setBackground(pillBg(
                Color.argb(darkMode ? 48 : 26, Color.red(VIOLET), Color.green(VIOLET), Color.blue(VIOLET)),
                Color.argb(darkMode ? 120 : 95, Color.red(VIOLET), Color.green(VIOLET), Color.blue(VIOLET)),
                18));
        TextView secretHint = styledText(
                tr("این عدد ۳ رقمی را در آیفون بخوانید تا مخاطب برایتان تکرار کند:",
                   "Read this 3-digit number on iPhone and ask your contact to repeat it:"),
                12.5f, MUTED, false, true);
        secretBox.addView(secretHint);
        secretCodeView = styledText("---", 26, TEXT, true, false);
        secretCodeView.setGravity(Gravity.CENTER);
        secretCodeView.setLetterSpacing(0.18f);
        secretBox.addView(secretCodeView, matchWrapTop(4));
        challengeCard.addView(secretBox, matchWrapTop(2));

        codeInput = new EditText(this);
        codeInput.setInputType(InputType.TYPE_CLASS_NUMBER);
        codeInput.setTextSize(17);
        codeInput.setTextColor(TEXT);
        codeInput.setHintTextColor(MUTED);
        codeInput.setTypeface(uiFont(true));
        codeInput.setGravity(Gravity.CENTER);
        codeInput.setHint(tr("عدد شنیده‌شده از مخاطب را وارد کنید", "Enter the number repeated by your contact"));
        codeInput.setPadding(dp(14), dp(12), dp(14), dp(12));
        codeInput.setBackground(pillBg(
                darkMode ? Color.argb(190, 14, 20, 32) : Color.rgb(239, 244, 255),
                Color.argb(135, Color.red(PRIMARY), Color.green(PRIMARY), Color.blue(PRIMARY)),
                16));
        codeInput.setVisibility(View.GONE);
        challengeCard.addView(codeInput, matchWrapTop(10));

        confirmButton = buildShimmerButton(tr("بله، صدا در آیفون شنیده شد و نشتی نبود", "Yes, heard on iPhone without leak"), true);
        confirmButton.setOnClickListener(v -> accept());
        challengeCard.addView(confirmButton, matchWrapTop(12));

        nextRouteButton = buildActionRowButton(
                LineTestVisuals.ICON_SKIP_LEAK,
                DANGER,
                tr("خیر یا نشتی صدا • بررسی مسیر بعدی", "No audio or leak • try next route"),
                tr("اگر صدا یک‌طرفه بود یا از اسپیکر اندروید نشتی شنیدید، فوراً مسیر بعدی را امتحان کنید.",
                   "If audio was missing, one-way, or leaked on Android, skip to the next route immediately."),
                () -> {
                    if (step != null) {
                        triggerReaction(LineTestVisuals.STAGE_REACTION_FAIL, routeShort(step.mode), DANGER, WARNING);
                        advance(false, true);
                    }
                });
        challengeCard.addView(nextRouteButton, matchWrapTop(10));
        activeCard.addView(challengeCard);

        stopButton = buildActionRowButton(
                LineTestVisuals.ICON_STOP_SAVE,
                BLUE,
                tr("توقف آزمون و ذخیره بهترین نتیجه", "Stop test and save best result"),
                tr("آزمون را همین‌جا متوقف کرده و سریع‌ترین مسیر تأییدشده را ذخیره می‌کند.",
                   "Stops the sweep now and saves the fastest verified audio route."),
                this::finishSweep);
        activeCard.addView(stopButton, matchWrapTop(12));
        root.addView(activeCard, matchWrapTop(12));

        // 6. All Available Audio Methods Card (with animated icon for EVERY method!)
        routesCard = glassCard();
        TextView routesTitle = styledText(
                tr("روش‌های مسیر صدا در این آزمون (" + modes.length + " روش)",
                   "Audio route methods in this test (" + modes.length + " methods)"),
                15, TEXT, true, false);
        routesCard.addView(routesTitle);

        TextView routesDesc = styledText(
                tr("هر روش ساختار متفاوتی از پل صوتی اندروید را برای دریافت و ارسال هم‌زمان بررسی می‌کند. وضعیت هر مسیر با آیکون انیمیشنی به‌صورت زنده به‌روزرسانی می‌شود.",
                   "Each method tests a distinct Android call-audio path for simultaneous RX and TX. Every route updates live with its own animated indicator."),
                12.5f, MUTED, false, true);
        routesCard.addView(routesDesc, matchWrapTop(4));

        for (int i = 0; i < modes.length; i++) {
            int m = modes[i];
            LinearLayout item = buildRouteRow(m, i + 1);
            routesCard.addView(item, matchWrapTop(8));
        }
        root.addView(routesCard, matchWrapTop(12));
        revealCard(routesCard, 3);

        summary("", LineTestVisuals.STAGE_IDLE);
    }

    private LinearLayout buildRouteRow(int mode, int number) {
        int accent = routeAccent(mode);
        LinearLayout row = rowLayout();
        row.setPadding(dp(11), dp(10), dp(11), dp(10));
        row.setBackground(pillBg(
                darkMode ? Color.argb(125, 16, 23, 36) : Color.argb(215, 245, 249, 255),
                darkMode ? Color.argb(46, 148, 163, 184) : Color.argb(115, 203, 213, 225),
                16));

        LineTestVisuals.OptionIconView icon = new LineTestVisuals.OptionIconView(this, darkMode, mode, accent);
        row.addView(icon, new LinearLayout.LayoutParams(dp(38), dp(38)));
        routeIcons.put(mode, icon);

        LinearLayout copy = new LinearLayout(this);
        copy.setOrientation(LinearLayout.VERTICAL);
        copy.setLayoutDirection(fa ? View.LAYOUT_DIRECTION_RTL : View.LAYOUT_DIRECTION_LTR);
        TextView title = styledText(number + ". " + routeTitle(mode), 13.5f, TEXT, true, false);
        TextView desc = styledText(routeDescription(mode), 11.5f, MUTED, false, true);
        copy.addView(title);
        copy.addView(desc, matchWrapTop(2));

        LinearLayout.LayoutParams copyLp = new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f);
        copyLp.setMarginStart(dp(10));
        copyLp.setMarginEnd(dp(8));
        row.addView(copy, copyLp);

        TextView badge = styledText(tr("آماده", "Ready"), 11, MUTED, true, false);
        badge.setGravity(Gravity.CENTER);
        badge.setPadding(dp(9), dp(4), dp(9), dp(4));
        badge.setBackground(pillBg(
                Color.argb(darkMode ? 36 : 22, Color.red(MUTED), Color.green(MUTED), Color.blue(MUTED)),
                Color.TRANSPARENT, 999));
        row.addView(badge);
        routeBadges.put(mode, badge);
        routeRows.put(mode, row);
        return row;
    }

    private void updateRouteRowVisual(int mode, int state, String badgeLabel) {
        int accent = switch (state) {
            case LineTestVisuals.BADGE_PASS -> PRIMARY;
            case LineTestVisuals.BADGE_FAIL -> DANGER;
            case LineTestVisuals.BADGE_ACTIVE -> CYAN;
            default -> routeAccent(mode);
        };
        LineTestVisuals.OptionIconView icon = routeIcons.get(mode);
        if (icon != null) icon.setBadgeState(state, accent);

        TextView badge = routeBadges.get(mode);
        if (badge != null) {
            badge.setText(badgeLabel);
            int textColor = state == LineTestVisuals.BADGE_IDLE ? MUTED : accent;
            badge.setTextColor(textColor);
            badge.setBackground(pillBg(
                    Color.argb(darkMode ? 48 : 26, Color.red(textColor), Color.green(textColor), Color.blue(textColor)),
                    state == LineTestVisuals.BADGE_ACTIVE
                            ? Color.argb(darkMode ? 120 : 95, Color.red(accent), Color.green(accent), Color.blue(accent))
                            : Color.TRANSPARENT,
                    999));
        }

        LinearLayout row = routeRows.get(mode);
        if (row != null) {
            if (state == LineTestVisuals.BADGE_ACTIVE) {
                row.setBackground(pillBg(
                        Color.argb(darkMode ? 46 : 28, Color.red(CYAN), Color.green(CYAN), Color.blue(CYAN)),
                        Color.argb(darkMode ? 150 : 120, Color.red(CYAN), Color.green(CYAN), Color.blue(CYAN)),
                        16));
            } else if (state == LineTestVisuals.BADGE_PASS) {
                row.setBackground(pillBg(
                        Color.argb(darkMode ? 36 : 22, Color.red(PRIMARY), Color.green(PRIMARY), Color.blue(PRIMARY)),
                        Color.argb(darkMode ? 115 : 95, Color.red(PRIMARY), Color.green(PRIMARY), Color.blue(PRIMARY)),
                        16));
            } else {
                row.setBackground(pillBg(
                        darkMode ? Color.argb(125, 16, 23, 36) : Color.argb(215, 245, 249, 255),
                        darkMode ? Color.argb(46, 148, 163, 184) : Color.argb(115, 203, 213, 225),
                        16));
            }
        }
    }

    private void resetAllRouteRows() {
        int saved = AutomaticCallRoute.selected();
        for (int m : modes) {
            if (saved == m) {
                updateRouteRowVisual(m, LineTestVisuals.BADGE_PASS, tr("ذخیره‌شده ✓", "Saved ✓"));
            } else {
                updateRouteRowVisual(m, LineTestVisuals.BADGE_IDLE, tr("آماده", "Ready"));
            }
        }
    }

    private int routeAccent(int mode) {
        return switch (mode) {
            case 5 -> PRIMARY;
            case 6 -> CYAN;
            case 4 -> BLUE;
            case 8 -> VIOLET;
            case 9 -> Color.rgb(236, 72, 153);
            case 10 -> Color.rgb(20, 184, 166);
            case 11 -> WARNING;
            case 7 -> Color.rgb(99, 102, 241);
            default -> PRIMARY;
        };
    }

    private String routeShort(int mode) {
        return switch (mode) {
            case 5 -> "PSTN Redirect";
            case 6 -> "AudioManager TX";
            case 4 -> "Call Screening";
            case 8 -> "AudioManager Full";
            case 9 -> "Screening + AM";
            case 10 -> "Telephony RX";
            case 11 -> "Direct Telephony";
            case 7 -> "Samsung VOICE_TX";
            default -> tr("خودکار", "Automatic");
        };
    }

    private String routeTitle(int mode) {
        return switch (mode) {
            case 5 -> tr("هدایت مستقیم تماس (PSTN Redirect)", "PSTN Redirect (Builder)");
            case 6 -> tr("تزریق سیستمی صدا (AudioManager TX)", "AudioManager Uplink Injection");
            case 4 -> tr("حالت غربالگری تماس (Call Screening)", "Call Screening (Builder)");
            case 8 -> tr("دریافت و ارسال کامل سیستمی (AudioManager Full)", "AudioManager Full (RX + TX)");
            case 9 -> tr("ترکیب غربالگری و تزریق (Screening + AM)", "Screening + AudioManager TX");
            case 10 -> tr("درگاه مستقیم دریافت (Telephony RX + Redirect)", "Telephony RX + Redirect TX");
            case 11 -> tr("مسیر مستقیم تلفنی (Direct Telephony)", "Direct Telephony (No Redirect)");
            case 7 -> tr("مسیر اختصاصی سامسونگ (Samsung VOICE_TX)", "Samsung VOICE_TX Direct");
            default -> tr("خودکار (پیش‌فرض پل صوتی)", "Automatic (Default)");
        };
    }

    private String routeDescription(int mode) {
        return switch (mode) {
            case 5 -> tr("مسیر استاندارد اندروید ۱۳+ با جداسازی سخت‌افزاری اسپیکر و میکروفون در حالت Redirect.",
                    "Standard Android 13+ CALL_REDIRECT path with explicit Builder endpoints.");
            case 6 -> tr("استفاده از رابط تزریق AudioManager برای ارسال صدای آیفون با حفظ دریافت استاندارد.",
                    "Uses AudioManager uplink injection track while keeping standard redirected downlink.");
            case 4 -> tr("جایگزین رسمی در حالت Call Screening برای گوشی‌هایی که Redirect محدودیت دارد.",
                    "Official Call Screening mode alternative for devices where Redirect is restricted.");
            case 8 -> tr("بهره‌گیری هم‌زمان از هر دو رابط بومی AudioManager برای دریافت و ارسال تماس.",
                    "Uses both native AudioManager extraction (RX) and injection (TX) endpoints.");
            case 9 -> tr("ترکیب حالت Call Screening با تزریق صدای AudioManager برای رفع سکوت ارسال.",
                    "Combines Call Screening mode with AudioManager uplink injection.");
            case 10 -> tr("اتصال مستقیم ضبط به درگاه TYPE_TELEPHONY همراه با ارسال در حالت Redirect.",
                    "Binds downlink directly to the TYPE_TELEPHONY port paired with redirected TX.");
            case 11 -> tr("مسیر کلاسیک مستقیم بدون تغییر حالت Redirect؛ مناسب رام‌های خاص و ناسازگار.",
                    "Direct VOICE_DOWNLINK + TYPE_TELEPHONY uplink without forcing MODE_CALL_REDIRECT.");
            case 7 -> tr("تگ اختصاصی VOICE_TX برای گوشی‌های سامسونگ.",
                    "Dedicated Samsung VOICE_TX audio attribute path.");
            default -> "";
        };
    }

    private void triggerReaction(int reactionStage, String badge, int primaryAccent, int secondaryAccent) {
        reactionHoldUntil = now() + 950L;
        heroBanner.setAccentColors(primaryAccent, secondaryAccent);
        sceneView.setStage(reactionStage, badge);
    }

    private void clear() {
        main.removeCallbacksAndMessages(null);
        if (mine != null) {
            mine.closed = true;
            if (step != null) step.closed = true;
            var change = mine.change;
            if (change != null) change.accept(null);
            step = null;
            if (active == mine) {
                active = null;
                AutomaticCallRoute.testing(false);
            }
            mine = null;
        }
        audioGraphView.setIdle();
        getWindow().clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
    }

    @Override protected void onDestroy() {
        clear();
        super.onDestroy();
    }

    private void summary(String message, int stage) {
        clear();
        index = 0;
        setupCard.setVisibility(View.VISIBLE);
        activeCard.setVisibility(View.GONE);
        challengeCard.setVisibility(View.GONE);
        resetAllRouteRows();

        int saved = AutomaticCallRoute.selected();
        savedPill.setText(tr("مسیر فعلی: ", "Saved: ") + routeShort(saved));
        heroTitle.setText(stage == LineTestVisuals.STAGE_DONE_SAVED
                ? tr("بهترین مسیر صوتی ذخیره شد", "Best audio route saved")
                : tr("آزمون هوشمند " + modes.length + " مسیر صوتی", "Adaptive " + modes.length + "-route audio test"));

        int a1 = stage == LineTestVisuals.STAGE_ERROR ? WARNING : PRIMARY;
        int a2 = stage == LineTestVisuals.STAGE_ERROR ? DANGER : CYAN;
        heroBanner.setAccentColors(a1, a2);
        sceneView.setLiveLevels(0, 0);
        sceneView.setStage(stage, routeShort(saved));

        String baseInfo = tr("وضعیت ذخیره: ", "Saved route: ") + routeTitle(saved);
        statusText.setText(message == null || message.isEmpty() ? baseInfo : (message + "\n\n" + baseInfo));
        telemetryText.setText(tr(
                "با برقراری تماس آزمون، گراف زندهٔ میکروفون آیفون (ارسال) و صدای مخاطب (دریافت) در این بخش نمایش داده می‌شود.",
                "During the test call, live graphs for both iPhone microphone (TX) and contact voice (RX) animate here."));
    }

    private void arm() {
        String n = digits(numberInput.getText().toString());
        if (!n.matches("[+]?\\d{8,15}")) {
            shakeView(numberInput);
            summary(tr("لطفاً یک شمارهٔ معتبر مخاطب (۸ تا ۱۵ رقم) وارد کنید.",
                    "Please enter a valid contact phone number (8 to 15 digits)."),
                    LineTestVisuals.STAGE_ERROR);
            return;
        }
        if (!com.itamas.voble.VoBLEGatewayService.isAuthenticated() || !CallRepository.callIDs().isEmpty() || active != null) {
            shakeView(heroBanner);
            summary(tr("ابتدا آیفون را از طریق بلوتوث وصل کنید و مطمئن شوید تماس فعالی باز نیست.",
                    "Connect iPhone over Bluetooth first and make sure no call is currently active."),
                    LineTestVisuals.STAGE_ERROR);
            return;
        }

        index = 0; best = 0; bestMs = Integer.MAX_VALUE; results = ""; step = null; probing = false;
        for (int i = 1; i < modes.length; i++) {
            for (int j = i; j > 0 && AutomaticCallRoute.priority(modes[j]) > AutomaticCallRoute.priority(modes[j - 1]); j--) {
                int v = modes[j]; modes[j] = modes[j - 1]; modes[j - 1] = v;
            }
        }
        for (int m : modes) {
            updateRouteRowVisual(m, LineTestVisuals.BADGE_IDLE, tr("در صف", "Queued"));
        }

        mine = new LineTrial(n, modes[index], false);
        expiry = now() + 120_000L;
        active = mine;
        AutomaticCallRoute.testing(true);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);

        setupCard.setVisibility(View.GONE);
        activeCard.setVisibility(View.VISIBLE);
        challengeCard.setVisibility(View.GONE);
        revealCard(activeCard, 0);

        heroTitle.setText(tr("در انتظار تماس از آیفون…", "Waiting for iPhone call…"));
        heroBanner.setAccentColors(BLUE, CYAN);
        sceneView.setStage(LineTestVisuals.STAGE_WAITING_DIAL, n);
        tick();
    }

    private void finishSweep() {
        boolean saved = best != 0 && AutomaticCallRoute.saveTest(best, 2);
        String msg = (results.isEmpty() ? "" : results + "\n")
                + (saved
                ? tr("بهترین مسیر با موفقیت ذخیره شد: ", "Best route saved: ") + routeTitle(best) + " (" + bestMs + " ms)"
                : tr("آزمون پایان یافت و مسیر ذخیره‌شده قبلی بدون تغییر باقی ماند.",
                     "Test finished; the previously saved route was left unchanged."));
        summary(msg, saved ? LineTestVisuals.STAGE_DONE_SAVED : LineTestVisuals.STAGE_IDLE);
    }

    private void beginStep() {
        var change = mine.change;
        if (change == null) return;
        if (index == 0) expiry = now() + 35_000L * modes.length;
        int currentMode = modes[index];
        step = new LineTrial(mine.number, currentMode, false);
        step.call = mine.call;
        heard = false;
        checked = 0;
        probing = false;
        codeInput.setText("");
        codeInput.setVisibility(View.GONE);
        secret = String.valueOf(100 + new SecureRandom().nextInt(900));
        secretCodeView.setText(secret);
        secretBox.setVisibility(View.VISIBLE);
        challengeCard.setVisibility(View.VISIBLE);
        confirmButton.setEnabled(false);
        confirmButton.setAlpha(0.55f);
        confirmButton.setText(tr("بله، صدا در آیفون شنیده شد و نشتی نبود", "Yes, heard on iPhone without leak"));

        updateRouteRowVisual(currentMode, LineTestVisuals.BADGE_ACTIVE, tr("در حال آزمون…", "Testing…"));
        if (now() >= reactionHoldUntil) {
            heroBanner.setAccentColors(VIOLET, CYAN);
            sceneView.setStage(LineTestVisuals.STAGE_SWITCHING, routeShort(currentMode));
        }
        change.accept(step);
    }

    private void advance(boolean passed, boolean learn) {
        if (step == null) return;
        main.removeCallbacksAndMessages(null);
        int testedMode = step.mode;
        int ms = step.median();
        passed = passed && step.eligible() && !step.failed && ms < Integer.MAX_VALUE;
        if (learn) AutomaticCallRoute.observe(testedMode, passed, ms);
        if (passed && ms < bestMs) {
            bestMs = ms;
            best = testedMode;
        }
        results += routeShort(testedMode) + (passed ? " ✓ " + ms + " ms" : " ×") + "\n";
        updateRouteRowVisual(testedMode,
                passed ? LineTestVisuals.BADGE_PASS : LineTestVisuals.BADGE_FAIL,
                passed ? (ms + " ms ✓") : tr("ناموفق ×", "Failed ×"));
        if (passed) {
            triggerReaction(LineTestVisuals.STAGE_REACTION_PASS, ms + " ms ✓", PRIMARY, CYAN);
        } else {
            triggerReaction(LineTestVisuals.STAGE_REACTION_FAIL, routeShort(testedMode), DANGER, WARNING);
        }
        step.closed = true;
        step = null;
        probing = false;
        audioGraphView.setIdle();
        challengeCard.setVisibility(View.GONE);
        if (++index >= modes.length) {
            main.postDelayed(this::finishSweep, 650L);
            return;
        }
        tick();
    }

    private boolean live() {
        return mine != null && CallRepository.callIDs().size() == 1
                && CallRepository.state(mine.call) == Call.STATE_ACTIVE
                && com.itamas.voble.VoBLEGatewayService.carriesTrial(mine);
    }

    private void tick() {
        if (mine == null) return;
        if (now() > expiry) { finishSweep(); return; }
        if (mine.call.isEmpty()) {
            statusText.setText(tr(
                    "لطفاً اکنون از داخل برنامهٔ آی‌تماس در آیفون، روی اتصال بلوتوث با شمارهٔ " + mine.number + " تماس بگیرید.",
                    "Please dial " + mine.number + " now from iTamas on your iPhone over Bluetooth."));
            sceneView.setStage(LineTestVisuals.STAGE_WAITING_DIAL, mine.number);
        } else if (!CallRepository.callIDs().contains(mine.call) || CallRepository.callIDs().size() != 1) {
            finishSweep();
            return;
        } else if (!live()) {
            if (step != null) { finishSweep(); return; }
            heroTitle.setText(tr("در انتظار پاسخ مخاطب…", "Waiting for answer…"));
            statusText.setText(tr(
                    "تماس در حال برقراری است. به محض پاسخ مخاطب و باز شدن پل صوتی، آزمون خودکار مسیرها شروع می‌شود.",
                    "Call is ringing. As soon as your contact answers and audio starts, route testing begins automatically."));
            sceneView.setStage(LineTestVisuals.STAGE_WAITING_AUDIO, tr("در حال اتصال", "Connecting"));
        } else {
            if (step == null) beginStep();
            LineTrial t = step;
            if (t != null) {
                long elapsed = (System.nanoTime() - t.started) / 1_000_000L;
                if (t.failed || t.echo || elapsed > 30_000L || (t.opened == 0 && elapsed > 5_500L)) {
                    advance(false, t.failed || t.echo);
                    return;
                }
                if (elapsed > 12_000L && (t.rx == 0 || !t.played)) {
                    advance(false, false);
                    return;
                }

                // Update real-time dual audio graph & animated hero pulses
                audioGraphView.updateFromTrial(t);
                sceneView.setLiveLevels(t.txLevel, t.rxLevel);

                boolean ready = t.eligible() && t.median() != Integer.MAX_VALUE;
                heroTitle.setText(tr("مرحلهٔ ", "Step ") + (index + 1) + " / " + modes.length + " · " + routeShort(t.mode));

                if (now() >= reactionHoldUntil) {
                    if (t.opened == 0) {
                        heroBanner.setAccentColors(VIOLET, CYAN);
                        sceneView.setStage(LineTestVisuals.STAGE_SWITCHING, routeShort(t.mode));
                    } else if (heard) {
                        heroBanner.setAccentColors(VIOLET, PRIMARY);
                        sceneView.setStage(LineTestVisuals.STAGE_VERIFY, tr("تأیید عدد", "Verify code"));
                    } else {
                        heroBanner.setAccentColors(PRIMARY, CYAN);
                        sceneView.setStage(LineTestVisuals.STAGE_TESTING, routeShort(t.mode));
                    }
                }

                String prompt = t.opened == 0
                        ? tr("در حال تعویض به مسیر " + routeTitle(t.mode) + "…", "Switching to " + routeTitle(t.mode) + "…")
                        : heard
                        ? tr("عددی را که مخاطبتان تکرار کرد در کادر پایین وارد کرده و روی «تأیید پاسخ» بزنید.",
                             "Enter the number repeated by your contact below and tap Verify answer.")
                        : tr("در میکروفون آیفون عدد ۳ رقمی زیر را بخوانید تا مخاطبتان آن را تکرار کند؛ پس از شنیدن صدای مخاطب بدون نشتی در گوشی اندروید، دکمهٔ تأیید را بزنید.",
                             "Read the 3-digit code below into your iPhone microphone and ask your contact to repeat it. Confirm once heard clearly on iPhone with no Android speaker leak.");
                statusText.setText(prompt);

                String msLabel = t.median() == Integer.MAX_VALUE ? "…" : (t.median() + " ms");
                telemetryText.setText(
                        (t.played ? tr("پخش آیفون ✓", "iPhone playback ✓") : tr("پخش آیفون …", "iPhone playback …"))
                        + "   •   " + tr("میکروفون آیفون (TX): ", "iPhone Mic (TX): ") + (t.tx >= 9 ? "✓" : t.tx + "/9")
                        + "   •   " + tr("صدای مخاطب (RX): ", "Contact (RX): ") + (t.rx >= 18 ? "✓" : t.rx + "/18")
                        + "   •   " + tr("تأخیر: ", "Latency: ") + msLabel);

                boolean canConfirm = ready && !probing;
                confirmButton.setEnabled(canConfirm);
                confirmButton.setAlpha(canConfirm ? 1f : 0.55f);
                confirmButton.setText(heard
                        ? tr("تأیید پاسخ و ثبت مسیر", "Verify answer & accept route")
                        : tr("بله، صدا در آیفون شنیده شد و نشتی نبود", "Yes, heard on iPhone without leak"));

                if (!probing && t.opened != 0 && elapsed > 3_000L && now() - checked > 1_800L) {
                    inspect(t, false);
                }
            }
        }
        main.postDelayed(this::tick, 90);
    }

    private void accept() {
        if (step == null || !live() || !step.eligible() || probing) return;
        if (!heard) {
            heard = true;
            codeInput.setVisibility(View.VISIBLE);
            codeInput.requestFocus();
            heroBanner.setAccentColors(VIOLET, PRIMARY);
            sceneView.setStage(LineTestVisuals.STAGE_VERIFY, tr("تأیید عدد", "Verify code"));
            return;
        }
        if (!secret.equals(digits(codeInput.getText().toString()))) {
            shakeView(codeInput);
            advance(false, true);
            return;
        }
        inspect(step, true);
    }

    private void inspect(LineTrial t, boolean confirmed) {
        probing = true;
        checked = now();
        new Thread(() -> {
            boolean fault = false, valid = false;
            try {
                AudioWatchdogSnapshot s = ItamasBridgeManager.get(getApplicationContext()).boundedAudioProbe();
                String e = s.mediaEvidence();
                fault = s.speaker() || e.matches(".*pcm_handset_patch=(mic|output|both).*")
                        || e.contains("pcm_tx_progress=stalled");
                boolean modeMatch = (t.mode == 7 || t.mode == 11)
                        || (t.mode == 4 || t.mode == 9 ? s.mode() == 4 : s.mode() == 5);
                valid = !fault && s.pcm() && s.targetSatisfied() && modeMatch;
            } catch (Exception ignored) { }
            boolean ok = valid, bad = fault;
            main.post(() -> {
                if (step != t) return;
                probing = false;
                if (!live()) { finishSweep(); return; }
                if (bad) advance(false, true);
                else if (confirmed) advance(ok, ok);
            });
        }, "LineProof").start();
    }
}
