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
import android.widget.HorizontalScrollView;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;
import java.security.SecureRandom;
import java.util.HashMap;
import java.util.Map;

/**
 * Compact one-screen Aurora Glass two-way call audio diagnostic and route selector.
 * Features live side-by-side iPhone-mic (TX) and contact (RX) waveform graphs,
 * animated reaction scenes, Smart Automatic vs. Manual switching among verified routes,
 * and a compact 2-column grid of all audio route methods.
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
    private final Map<Integer, LinearLayout> routeTiles = new HashMap<>();

    private boolean darkMode;
    private int BG, SURFACE, BORDER, PRIMARY, CYAN, BLUE, VIOLET, TEXT, MUTED, WARNING, DANGER;
    private Typeface vazirRegular, vazirBold;

    private LineTrial mine;
    private LineTrial step;
    private int index;
    private int best, bestMs;
    private boolean bestHasLatency;
    private String results = "";
    private String secret;
    private boolean heard;
    private boolean probing;
    private long checked;
    private long reactionHoldUntil;
    private boolean manualTabSelected;

    private HomeVisuals.AuroraAccentBanner heroBanner;
    private LineTestVisuals.LineTestSceneView sceneView;
    private LineTestVisuals.DualAudioGraphView audioGraphView;
    private TextView heroTitle, statusText, savedPill, telemetryText, secretCodeView;
    private TextView verifiedHintText, smartAutoLabel, manualPickLabel;
    private LinearLayout setupCard, activeCard, challengeCard, secretBox, verifiedCard, verifiedChipsRow, routesCard;
    private LinearLayout smartAutoBtn, manualPickBtn;
    private LineTestVisuals.OptionIconView resetIcon, smartAutoIcon, manualPickIcon;
    private EditText numberInput, codeInput;
    private HomeVisuals.ShimmerActionButton startButton, confirmButton;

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
        card.setPadding(dp(12), dp(10), dp(12), dp(10));
        card.setBackground(glassCardBg(18));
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
            tv.setLineSpacing(dp(2), 1.03f);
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
                view.animate().scaleX(0.965f).scaleY(0.965f).setDuration(85).start();
            } else if (action == MotionEvent.ACTION_UP || action == MotionEvent.ACTION_CANCEL) {
                view.animate().cancel();
                view.animate().scaleX(1f).scaleY(1f).setDuration(140).start();
            }
            return false;
        });
    }

    private void shakeView(View v) {
        if (v == null) return;
        v.animate().cancel();
        v.setTranslationX(0f);
        v.animate().translationX(dp(7)).setDuration(50)
                .withEndAction(() -> v.animate().translationX(-dp(7)).setDuration(50)
                        .withEndAction(() -> v.animate().translationX(dp(4)).setDuration(45)
                                .withEndAction(() -> v.animate().translationX(0f).setDuration(45).start()).start()).start()).start();
    }

    private void revealCard(View card, int order) {
        card.setAlpha(0f);
        card.setTranslationY(dp(8));
        card.animate().alpha(1f).translationY(0f)
                .setStartDelay(order * 40L).setDuration(220)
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
        btn.setTextSize(13.5f);
        btn.setTextColor(Color.WHITE);
        btn.setTypeface(uiFont(true));
        btn.setGravity(Gravity.CENTER);
        btn.setMaxLines(1);
        btn.setEllipsize(TextUtils.TruncateAt.END);
        btn.setShowActionBadge(true);
        btn.setMinHeight(dp(42));
        btn.setPaddingRelative(dp(16), dp(8), dp(36), dp(8));
        animatePress(btn);
        return btn;
    }

    private LinearLayout buildCompactPillAction(int iconKind, int accent, String title, Runnable action) {
        LinearLayout btn = rowLayout();
        btn.setGravity(Gravity.CENTER);
        btn.setPadding(dp(8), dp(7), dp(8), dp(7));
        btn.setBackground(pillBg(
                Color.argb(darkMode ? 40 : 22, Color.red(accent), Color.green(accent), Color.blue(accent)),
                Color.argb(darkMode ? 105 : 85, Color.red(accent), Color.green(accent), Color.blue(accent)),
                14));
        btn.setClickable(true);
        btn.setFocusable(true);
        animatePress(btn);

        LineTestVisuals.OptionIconView icon = new LineTestVisuals.OptionIconView(this, darkMode, iconKind, accent);
        btn.addView(icon, new LinearLayout.LayoutParams(dp(24), dp(24)));

        TextView label = styledText(title, 12, TEXT, true, false);
        label.setMaxLines(1);
        label.setEllipsize(TextUtils.TruncateAt.END);
        LinearLayout.LayoutParams lLp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        lLp.setMarginStart(dp(6));
        btn.addView(label, lLp);
        btn.setOnClickListener(v -> action.run());
        return btn;
    }

    @Override protected void onCreate(Bundle savedInstanceState) {
        loadAppearanceAndFonts();
        super.onCreate(savedInstanceState);
        manualTabSelected = AutomaticCallRoute.isManualSelection();

        getWindow().setStatusBarColor(BG);
        getWindow().setNavigationBarColor(BG);
        getWindow().getDecorView().setSystemUiVisibility(darkMode ? 0
                : View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR | View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR);

        FrameLayout shell = new FrameLayout(this);
        shell.setLayoutDirection(fa ? View.LAYOUT_DIRECTION_RTL : View.LAYOUT_DIRECTION_LTR);
        shell.setBackgroundColor(BG);

        shell.addView(new HomeVisuals.AmbientAuroraBackdrop(this, darkMode),
                new FrameLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));

        ScrollView scroll = new ScrollView(this);
        scroll.setFillViewport(true);
        scroll.setVerticalScrollBarEnabled(false);

        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setLayoutDirection(fa ? View.LAYOUT_DIRECTION_RTL : View.LAYOUT_DIRECTION_LTR);
        root.setPadding(dp(12), dp(8), dp(12), dp(14));
        scroll.addView(root, new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        shell.addView(scroll, new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));

        shell.setOnApplyWindowInsetsListener((view, insets) -> {
            if (Build.VERSION.SDK_INT >= 30) {
                Insets bars = insets.getInsets(WindowInsets.Type.systemBars());
                Insets ime = insets.getInsets(WindowInsets.Type.ime());
                root.setPadding(dp(12), bars.top + dp(6), dp(12), Math.max(bars.bottom, ime.bottom) + dp(12));
            }
            return insets;
        });
        setContentView(shell);

        // 1. Compact Header Row (Title + Saved Pill + Back Pill)
        LinearLayout header = rowLayout();
        TextView heading = styledText(tr("آزمون صدای دوطرفه", "Two-way audio test"), 19, TEXT, true, false);
        heading.setMaxLines(1);
        heading.setEllipsize(TextUtils.TruncateAt.END);
        header.addView(heading, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f));

        savedPill = styledText("", 10.5f, PRIMARY, true, false);
        savedPill.setGravity(Gravity.CENTER);
        savedPill.setPadding(dp(8), dp(4), dp(8), dp(4));
        savedPill.setBackground(pillBg(
                Color.argb(darkMode ? 48 : 26, Color.red(PRIMARY), Color.green(PRIMARY), Color.blue(PRIMARY)),
                Color.argb(darkMode ? 105 : 85, Color.red(PRIMARY), Color.green(PRIMARY), Color.blue(PRIMARY)),
                999));
        header.addView(savedPill);

        TextView backPill = styledText(tr("بازگشت ›", "‹ Back"), 11.5f, BLUE, true, false);
        backPill.setGravity(Gravity.CENTER);
        backPill.setPadding(dp(10), dp(5), dp(10), dp(5));
        backPill.setBackground(pillBg(
                Color.argb(darkMode ? 44 : 22, Color.red(BLUE), Color.green(BLUE), Color.blue(BLUE)),
                Color.argb(darkMode ? 95 : 65, Color.red(BLUE), Color.green(BLUE), Color.blue(BLUE)),
                999));
        animatePress(backPill);
        backPill.setOnClickListener(v -> finish());
        LinearLayout.LayoutParams backLp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        backLp.setMarginStart(dp(6));
        header.addView(backPill, backLp);
        root.addView(header, matchWrapTop(0));

        // 2. Unified Hero Aurora Stage + Side-by-Side Dual Audio Graph Card
        heroBanner = new HomeVisuals.AuroraAccentBanner(this, darkMode, PRIMARY, CYAN);
        heroBanner.setCornerDp(20f);
        heroBanner.setElevation(dp(4));

        LinearLayout heroInner = new LinearLayout(this);
        heroInner.setOrientation(LinearLayout.VERTICAL);
        heroInner.setLayoutDirection(fa ? View.LAYOUT_DIRECTION_RTL : View.LAYOUT_DIRECTION_LTR);
        heroInner.setPadding(dp(12), dp(10), dp(12), dp(10));

        heroTitle = styledText(tr("بررسی هوشمند مسیرهای صوتی", "Smart audio route diagnostics"), 13.5f, TEXT, true, false);
        heroInner.addView(heroTitle);

        sceneView = new LineTestVisuals.LineTestSceneView(this, darkMode, uiFont(true));
        LinearLayout.LayoutParams sceneLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(84));
        sceneLp.topMargin = dp(4);
        heroInner.addView(sceneView, sceneLp);

        statusText = styledText("", 11.8f, MUTED, false, true);
        heroInner.addView(statusText, matchWrapTop(4));

        audioGraphView = new LineTestVisuals.DualAudioGraphView(this, darkMode, fa, uiFont(false), uiFont(true));
        LinearLayout.LayoutParams graphLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(68));
        graphLp.topMargin = dp(7);
        heroInner.addView(audioGraphView, graphLp);

        telemetryText = styledText("", 10.8f, MUTED, false, true);
        heroInner.addView(telemetryText, matchWrapTop(5));

        heroBanner.addView(heroInner, new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        root.addView(heroBanner, matchWrapTop(8));
        revealCard(heroBanner, 0);

        // 3. Compact Setup Card (Friend Contact Input + Reset + Shimmer Start) — NO IVR!
        setupCard = glassCard();
        TextView guideText = styledText(
                tr("شمارهٔ مخاطب را وارد کنید و از آی‌تماس آیفون روی بلوتوث تماس بگیرید تا تمام "
                        + modes.length + " مسیر صوتی روی یک تماس بررسی و مسیرهای موفق ذخیره شوند (تعرفهٔ عادی سیم‌کارت).",
                   "Enter a contact number and dial it from iTamas on iPhone over Bluetooth to test all "
                        + modes.length + " routes on one call and save passing routes (standard carrier rates apply)."),
                11.8f, MUTED, false, true);
        setupCard.addView(guideText);

        LinearLayout inputRow = rowLayout();
        numberInput = new EditText(this);
        numberInput.setInputType(InputType.TYPE_CLASS_PHONE);
        numberInput.setTextSize(14.5f);
        numberInput.setTextColor(TEXT);
        numberInput.setHintTextColor(MUTED);
        numberInput.setTypeface(uiFont(true));
        numberInput.setGravity(Gravity.CENTER);
        numberInput.setHint(tr("شمارهٔ مخاطب (مثلاً 0912...)", "Contact number"));
        numberInput.setPadding(dp(10), dp(9), dp(10), dp(9));
        numberInput.setMinHeight(dp(42));
        numberInput.setBackground(pillBg(
                darkMode ? Color.argb(180, 14, 20, 32) : Color.rgb(239, 244, 255),
                darkMode ? Color.argb(95, 78, 211, 231) : Color.argb(145, 148, 163, 184),
                14));
        inputRow.addView(numberInput, new LinearLayout.LayoutParams(0, dp(42), 1f));

        // Compact Reset pill button beside phone input (keeps Reset 1 tap away without vertical bloat)
        LinearLayout resetCompact = rowLayout();
        resetCompact.setGravity(Gravity.CENTER);
        resetCompact.setPadding(dp(8), dp(6), dp(8), dp(6));
        resetCompact.setBackground(pillBg(
                Color.argb(darkMode ? 38 : 20, Color.red(WARNING), Color.green(WARNING), Color.blue(WARNING)),
                Color.argb(darkMode ? 95 : 80, Color.red(WARNING), Color.green(WARNING), Color.blue(WARNING)),
                14));
        resetCompact.setClickable(true);
        resetCompact.setFocusable(true);
        animatePress(resetCompact);
        resetIcon = new LineTestVisuals.OptionIconView(this, darkMode, LineTestVisuals.ICON_RESET, WARNING);
        resetCompact.addView(resetIcon, new LinearLayout.LayoutParams(dp(24), dp(24)));
        TextView resetLbl = styledText(tr("بازنشانی", "Reset"), 11.5f, WARNING, true, false);
        LinearLayout.LayoutParams rlLp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        rlLp.setMarginStart(dp(4));
        resetCompact.addView(resetLbl, rlLp);
        resetCompact.setOnClickListener(v -> {
            AutomaticCallRoute.forgetTest();
            manualTabSelected = false;
            index = 0;
            if (resetIcon != null) resetIcon.animate().rotationBy(-360f).setDuration(380).start();
            summary(tr("مسیرهای ذخیره‌شده بازنشانی شدند و حالت خودکار پیش‌فرض فعال است.",
                    "Saved routes cleared; default automatic routing is active."),
                    LineTestVisuals.STAGE_IDLE);
        });
        LinearLayout.LayoutParams rcLp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, dp(42));
        rcLp.setMarginStart(dp(8));
        inputRow.addView(resetCompact, rcLp);
        setupCard.addView(inputRow, matchWrapTop(8));

        startButton = buildShimmerButton(tr("شروع آزمون دوطرفه با مخاطب", "Start two-way contact test"), true);
        startButton.setOnClickListener(v -> arm());
        setupCard.addView(startButton, matchWrapTop(8));
        root.addView(setupCard, matchWrapTop(8));
        revealCard(setupCard, 1);

        // 4. Compact Active Call / Verification Card
        activeCard = glassCard();
        activeCard.setVisibility(View.GONE);

        challengeCard = new LinearLayout(this);
        challengeCard.setOrientation(LinearLayout.VERTICAL);
        challengeCard.setLayoutDirection(fa ? View.LAYOUT_DIRECTION_RTL : View.LAYOUT_DIRECTION_LTR);
        challengeCard.setVisibility(View.GONE);

        LinearLayout codeRow = rowLayout();
        secretBox = new LinearLayout(this);
        secretBox.setOrientation(LinearLayout.VERTICAL);
        secretBox.setGravity(Gravity.CENTER);
        secretBox.setPadding(dp(10), dp(6), dp(10), dp(6));
        secretBox.setBackground(pillBg(
                Color.argb(darkMode ? 48 : 26, Color.red(VIOLET), Color.green(VIOLET), Color.blue(VIOLET)),
                Color.argb(darkMode ? 120 : 95, Color.red(VIOLET), Color.green(VIOLET), Color.blue(VIOLET)),
                14));
        TextView secretHint = styledText(tr("عدد خواندنی در آیفون", "Read on iPhone"), 10.5f, MUTED, false, false);
        secretHint.setGravity(Gravity.CENTER);
        secretBox.addView(secretHint);
        secretCodeView = styledText("---", 20, TEXT, true, false);
        secretCodeView.setGravity(Gravity.CENTER);
        secretCodeView.setLetterSpacing(0.16f);
        secretBox.addView(secretCodeView);
        codeRow.addView(secretBox, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f));

        codeInput = new EditText(this);
        codeInput.setInputType(InputType.TYPE_CLASS_NUMBER);
        codeInput.setTextSize(15);
        codeInput.setTextColor(TEXT);
        codeInput.setHintTextColor(MUTED);
        codeInput.setTypeface(uiFont(true));
        codeInput.setGravity(Gravity.CENTER);
        codeInput.setHint(tr("پاسخ مخاطب", "Contact code"));
        codeInput.setPadding(dp(10), dp(8), dp(10), dp(8));
        codeInput.setBackground(pillBg(
                darkMode ? Color.argb(190, 14, 20, 32) : Color.rgb(239, 244, 255),
                Color.argb(135, Color.red(PRIMARY), Color.green(PRIMARY), Color.blue(PRIMARY)),
                14));
        codeInput.setVisibility(View.GONE);
        LinearLayout.LayoutParams ciLp = new LinearLayout.LayoutParams(0, dp(48), 1f);
        ciLp.setMarginStart(dp(8));
        codeRow.addView(codeInput, ciLp);
        challengeCard.addView(codeRow);

        confirmButton = buildShimmerButton(tr("بله، صدا شنیده شد و نشتی نبود", "Yes, heard without leak"), true);
        confirmButton.setOnClickListener(v -> accept());
        challengeCard.addView(confirmButton, matchWrapTop(8));

        LinearLayout secondaryActions = rowLayout();
        LinearLayout nextRouteBtn = buildCompactPillAction(
                LineTestVisuals.ICON_SKIP_LEAK, DANGER,
                tr("خیر / نشتی • بعدی", "Fail / leak • next"),
                () -> {
                    if (step != null) {
                        triggerReaction(LineTestVisuals.STAGE_REACTION_FAIL, routeShort(step.mode), DANGER, WARNING);
                        advance(false, true);
                    }
                });
        secondaryActions.addView(nextRouteBtn, new LinearLayout.LayoutParams(0, dp(40), 1f));

        LinearLayout stopSaveBtn = buildCompactPillAction(
                LineTestVisuals.ICON_STOP_SAVE, BLUE,
                tr("توقف و ذخیره", "Stop & save"),
                this::finishSweep);
        LinearLayout.LayoutParams ssLp = new LinearLayout.LayoutParams(0, dp(40), 1f);
        ssLp.setMarginStart(dp(8));
        secondaryActions.addView(stopSaveBtn, ssLp);
        challengeCard.addView(secondaryActions, matchWrapTop(7));
        activeCard.addView(challengeCard);

        // Standalone stop row shown before challengeCard appears (while dialing/ringing)
        LinearLayout waitingStopBtn = buildCompactPillAction(
                LineTestVisuals.ICON_STOP_SAVE, BLUE,
                tr("لغو / توقف آزمون", "Cancel / stop test"),
                this::finishSweep);
        waitingStopBtn.setTag("waiting_stop");
        activeCard.addView(waitingStopBtn, matchWrapTop(4));
        root.addView(activeCard, matchWrapTop(8));

        // 5. Verified Routes Card: Smart Automatic vs Manual Selection among Passing Routes!
        verifiedCard = glassCard();
        LinearLayout vTop = rowLayout();
        TextView vTitle = styledText(tr("حالت انتخاب مسیر صدا", "Audio route selection"), 13.5f, TEXT, true, false);
        vTop.addView(vTitle, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f));

        // Segmented Aurora switcher: Smart Auto vs Manual
        LinearLayout modeSeg = rowLayout();
        modeSeg.setPadding(dp(3), dp(3), dp(3), dp(3));
        modeSeg.setBackground(pillBg(
                darkMode ? Color.argb(150, 12, 18, 30) : Color.rgb(233, 240, 252),
                darkMode ? Color.argb(55, 148, 163, 184) : Color.argb(120, 203, 213, 225),
                999));

        smartAutoBtn = rowLayout();
        smartAutoBtn.setGravity(Gravity.CENTER);
        smartAutoBtn.setPadding(dp(8), dp(4), dp(8), dp(4));
        smartAutoBtn.setClickable(true);
        animatePress(smartAutoBtn);
        smartAutoIcon = new LineTestVisuals.OptionIconView(this, darkMode, LineTestVisuals.ICON_SMART_AUTO, PRIMARY);
        smartAutoBtn.addView(smartAutoIcon, new LinearLayout.LayoutParams(dp(20), dp(20)));
        smartAutoLabel = styledText(tr("خودکار هوشمند", "Smart Auto"), 11, TEXT, true, false);
        LinearLayout.LayoutParams salLp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        salLp.setMarginStart(dp(4));
        smartAutoBtn.addView(smartAutoLabel, salLp);
        smartAutoBtn.setOnClickListener(v -> {
            manualTabSelected = false;
            AutomaticCallRoute.selectSmartAuto();
            refreshVerifiedSection(true);
            refreshHeaderAndGrid();
        });
        modeSeg.addView(smartAutoBtn);

        manualPickBtn = rowLayout();
        manualPickBtn.setGravity(Gravity.CENTER);
        manualPickBtn.setPadding(dp(8), dp(4), dp(8), dp(4));
        manualPickBtn.setClickable(true);
        animatePress(manualPickBtn);
        manualPickIcon = new LineTestVisuals.OptionIconView(this, darkMode, LineTestVisuals.ICON_MANUAL_PICK, VIOLET);
        manualPickBtn.addView(manualPickIcon, new LinearLayout.LayoutParams(dp(20), dp(20)));
        manualPickLabel = styledText(tr("دستی", "Manual"), 11, MUTED, true, false);
        LinearLayout.LayoutParams mplLp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        mplLp.setMarginStart(dp(4));
        manualPickBtn.addView(manualPickLabel, mplLp);
        manualPickBtn.setOnClickListener(v -> {
            if (mine != null) return;
            manualTabSelected = true;
            int[] verified = AutomaticCallRoute.verifiedModes();
            int current = AutomaticCallRoute.selected();
            int target = current != 0 ? current : (verified.length > 0 ? verified[0] : modes[0]);
            AutomaticCallRoute.selectManual(target);
            refreshVerifiedSection(true);
            refreshHeaderAndGrid();
            statusText.setText(tr(
                    "حالت انتخاب دستی فعال شد (مسیر فعلی: «" + routeTitle(target) + "»). هر کدام از " + modes.length + " مسیر پایین را لمس کنید تا فوراً انتخاب شود.",
                    "Manual mode active (current: \"" + routeTitle(target) + "\"). Tap any of the " + modes.length + " routes below to switch manually."));
        });
        LinearLayout.LayoutParams mpLp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        mpLp.setMarginStart(dp(3));
        modeSeg.addView(manualPickBtn, mpLp);
        vTop.addView(modeSeg);
        verifiedCard.addView(vTop);

        verifiedHintText = styledText("", 11.2f, MUTED, false, true);
        verifiedCard.addView(verifiedHintText, matchWrapTop(5));

        HorizontalScrollView chipsScroll = new HorizontalScrollView(this);
        chipsScroll.setHorizontalScrollBarEnabled(false);
        chipsScroll.setLayoutDirection(fa ? View.LAYOUT_DIRECTION_RTL : View.LAYOUT_DIRECTION_LTR);
        verifiedChipsRow = rowLayout();
        chipsScroll.addView(verifiedChipsRow, new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        verifiedCard.addView(chipsScroll, matchWrapTop(6));
        root.addView(verifiedCard, matchWrapTop(8));
        revealCard(verifiedCard, 2);

        // 6. Compact 2-Column Grid for ALL Audio Route Methods (Zero removed options!)
        routesCard = glassCard();
        LinearLayout rHead = rowLayout();
        TextView routesTitle = styledText(
                tr("همهٔ مسیرهای صوتی آزمون (" + modes.length + " روش)",
                   "All audio route methods (" + modes.length + " methods)"),
                13.5f, TEXT, true, false);
        rHead.addView(routesTitle, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f));
        TextView routesTip = styledText(tr("لمس هر مسیر = انتخاب دستی", "Tap any route to select"), 10.5f, MUTED, false, false);
        rHead.addView(routesTip);
        routesCard.addView(rHead);

        for (int i = 0; i < modes.length; i += 2) {
            LinearLayout pairRow = rowLayout();
            LinearLayout leftTile = buildCompactRouteTile(modes[i], i + 1);
            pairRow.addView(leftTile, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f));
            if (i + 1 < modes.length) {
                LinearLayout rightTile = buildCompactRouteTile(modes[i + 1], i + 2);
                LinearLayout.LayoutParams rtLp = new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f);
                rtLp.setMarginStart(dp(7));
                pairRow.addView(rightTile, rtLp);
            } else {
                View spacer = new View(this);
                LinearLayout.LayoutParams spLp = new LinearLayout.LayoutParams(0, dp(1), 1f);
                spLp.setMarginStart(dp(7));
                pairRow.addView(spacer, spLp);
            }
            routesCard.addView(pairRow, matchWrapTop(6));
        }
        root.addView(routesCard, matchWrapTop(8));
        revealCard(routesCard, 3);

        summary("", LineTestVisuals.STAGE_IDLE);
    }

    private LinearLayout buildCompactRouteTile(int mode, int number) {
        int accent = routeAccent(mode);
        LinearLayout tile = rowLayout();
        tile.setPadding(dp(8), dp(7), dp(8), dp(7));
        tile.setBackground(pillBg(
                darkMode ? Color.argb(125, 16, 23, 36) : Color.argb(215, 245, 249, 255),
                darkMode ? Color.argb(46, 148, 163, 184) : Color.argb(115, 203, 213, 225),
                14));
        tile.setClickable(true);
        tile.setFocusable(true);
        animatePress(tile);

        LineTestVisuals.OptionIconView icon = new LineTestVisuals.OptionIconView(this, darkMode, mode, accent);
        tile.addView(icon, new LinearLayout.LayoutParams(dp(28), dp(28)));
        routeIcons.put(mode, icon);

        LinearLayout copy = new LinearLayout(this);
        copy.setOrientation(LinearLayout.VERTICAL);
        copy.setLayoutDirection(fa ? View.LAYOUT_DIRECTION_RTL : View.LAYOUT_DIRECTION_LTR);

        TextView title = styledText(number + ". " + routeShortFa(mode), 11.5f, TEXT, true, false);
        title.setMaxLines(1);
        title.setEllipsize(TextUtils.TruncateAt.END);
        copy.addView(title);

        TextView badge = styledText(tr("آماده", "Ready"), 10f, MUTED, false, false);
        badge.setMaxLines(1);
        badge.setEllipsize(TextUtils.TruncateAt.END);
        copy.addView(badge, matchWrapTop(1));

        LinearLayout.LayoutParams copyLp = new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1f);
        copyLp.setMarginStart(dp(7));
        tile.addView(copy, copyLp);

        tile.setOnClickListener(v -> onRouteTileTapped(mode));
        routeBadges.put(mode, badge);
        routeTiles.put(mode, tile);
        return tile;
    }

    private void onRouteTileTapped(int mode) {
        if (mine != null) return;
        manualTabSelected = true;
        if (AutomaticCallRoute.selectManual(mode)) {
            refreshVerifiedSection(true);
            refreshHeaderAndGrid();
            boolean verified = AutomaticCallRoute.isVerified(mode);
            statusText.setText(
                    tr("مسیر «" + routeTitle(mode) + "» به‌صورت دستی انتخاب و ذخیره شد"
                            + (verified ? " (تأییدشده در آزمون ✓). " : ". "),
                       "Selected \"" + routeTitle(mode) + "\" manually"
                            + (verified ? " (verified ✓). " : ". "))
                    + routeDescription(mode));
        }
    }

    private void refreshVerifiedSection(boolean withReaction) {
        int[] verified = AutomaticCallRoute.verifiedModes();
        boolean isManual = AutomaticCallRoute.isManualSelection();
        manualTabSelected = isManual;

        // Style Smart Auto vs Manual segmented buttons
        int autoAccent = PRIMARY;
        int manAccent = VIOLET;
        smartAutoBtn.setBackground(!isManual
                ? pillBg(Color.argb(darkMode ? 65 : 34, Color.red(autoAccent), Color.green(autoAccent), Color.blue(autoAccent)),
                         Color.argb(darkMode ? 140 : 110, Color.red(autoAccent), Color.green(autoAccent), Color.blue(autoAccent)), 999)
                : null);
        smartAutoLabel.setTextColor(!isManual ? autoAccent : MUTED);
        smartAutoIcon.setBadgeState(!isManual ? LineTestVisuals.BADGE_ACTIVE : LineTestVisuals.BADGE_IDLE, !isManual ? autoAccent : MUTED);

        manualPickBtn.setBackground(isManual
                ? pillBg(Color.argb(darkMode ? 65 : 34, Color.red(manAccent), Color.green(manAccent), Color.blue(manAccent)),
                         Color.argb(darkMode ? 140 : 110, Color.red(manAccent), Color.green(manAccent), Color.blue(manAccent)), 999)
                : null);
        manualPickLabel.setTextColor(isManual ? manAccent : MUTED);
        manualPickIcon.setBadgeState(isManual ? LineTestVisuals.BADGE_ACTIVE : LineTestVisuals.BADGE_IDLE, isManual ? manAccent : MUTED);

        verifiedChipsRow.removeAllViews();
        int activeSelected = AutomaticCallRoute.selected();
        if (verified.length == 0) {
            if (isManual && activeSelected != 0) {
                verifiedHintText.setText(tr(
                        "حالت انتخاب دستی فعال است: مسیر «" + routeShortFa(activeSelected)
                                + "» روی تماس‌ها اعمال می‌شود. هر یک از " + modes.length + " مسیر پایین را لمس کنید یا برای جابه‌جایی هوشمند، «خودکار هوشمند» را بزنید.",
                        "Manual mode active: \"" + routeShort(activeSelected)
                                + "\" is locked for calls. Tap any of the " + modes.length + " routes below or switch back to Smart Auto."));
            } else {
                verifiedHintText.setText(tr(
                        "می‌توانید همین حالا هر یک از " + modes.length + " مسیر پایین را به‌صورت دستی لمس و انتخاب کنید، یا با انجام آزمون دوطرفه مسیرهای موفق را برای جابه‌جایی هوشمند ثبت نمایید.",
                        "Tap any of the " + modes.length + " routes below to pick manually right now, or run the two-way test to build a verified pool for Smart Auto switching."));
            }
            verifiedChipsRow.setVisibility(View.GONE);
            if (withReaction && mine == null) {
                int c1 = isManual ? VIOLET : PRIMARY;
                heroBanner.setAccentColors(c1, CYAN);
                sceneView.setStage(LineTestVisuals.STAGE_REACTION_PASS,
                        (isManual ? tr("دستی: ", "Manual: ") : tr("هوشمند: ", "Auto: ")) + routeShort(activeSelected));
            }
            return;
        }

        verifiedChipsRow.setVisibility(View.VISIBLE);
        if (isManual) {
            verifiedHintText.setText(tr(
                    "حالت انتخاب دستی فعال است (" + verified.length + " مسیر تأییدشده). می‌توانید از بین مسیرهای موفق زیر یا کل " + modes.length + " مسیر پایین هر کدام را دستی انتخاب کنید.",
                    "Manual mode active (" + verified.length + " verified routes). Pick from the verified chips below or any of the " + modes.length + " routes in the grid."));
        } else {
            verifiedHintText.setText(tr(
                    "حالت خودکار هوشمند فعال است (" + verified.length + " مسیر تأییدشده). برنامه بهترین مسیر را انتخاب کرده و در صورت بروز اختلال، هوشمندانه به مسیر تأییدشدهٔ بعدی جابه‌جا می‌شود.",
                    "Smart Automatic active (" + verified.length + " verified routes). Picks the fastest verified route and switches automatically if any fault occurs."));
        }

        for (int i = 0; i < verified.length; i++) {
            final int m = verified[i];
            boolean chosen = (m == activeSelected);
            int accent = chosen ? (isManual ? VIOLET : PRIMARY) : CYAN;
            int ms = AutomaticCallRoute.verifiedLatency(m);

            LinearLayout chip = rowLayout();
            chip.setPadding(dp(9), dp(6), dp(10), dp(6));
            chip.setBackground(pillBg(
                    Color.argb(chosen ? (darkMode ? 62 : 34) : (darkMode ? 30 : 18),
                            Color.red(accent), Color.green(accent), Color.blue(accent)),
                    Color.argb(chosen ? (darkMode ? 175 : 150) : (darkMode ? 65 : 70),
                            Color.red(accent), Color.green(accent), Color.blue(accent)),
                    999));
            chip.setClickable(true);
            chip.setFocusable(true);
            animatePress(chip);

            LineTestVisuals.OptionIconView cIcon = new LineTestVisuals.OptionIconView(this, darkMode, m, accent);
            cIcon.setBadgeState(chosen ? LineTestVisuals.BADGE_PASS : LineTestVisuals.BADGE_IDLE, accent);
            chip.addView(cIcon, new LinearLayout.LayoutParams(dp(22), dp(22)));

            String txt = routeShortFa(m) + (ms > 0 ? (" · " + ms + "ms") : "");
            TextView cLabel = styledText(txt, 11.2f, chosen ? TEXT : MUTED, chosen, false);
            LinearLayout.LayoutParams clLp = new LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
            clLp.setMarginStart(dp(6));
            chip.addView(cLabel, clLp);

            chip.setOnClickListener(v -> {
                if (mine != null) return;
                manualTabSelected = true;
                AutomaticCallRoute.selectManual(m);
                refreshVerifiedSection(true);
                refreshHeaderAndGrid();
            });

            LinearLayout.LayoutParams chipLp = new LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
            if (i > 0) chipLp.setMarginStart(dp(6));
            verifiedChipsRow.addView(chip, chipLp);
        }

        if (withReaction && mine == null) {
            int chosen = AutomaticCallRoute.selected();
            int c1 = isManual ? VIOLET : PRIMARY;
            heroBanner.setAccentColors(c1, CYAN);
            sceneView.setStage(LineTestVisuals.STAGE_REACTION_PASS,
                    (isManual ? tr("دستی: ", "Manual: ") : tr("هوشمند: ", "Auto: ")) + routeShort(chosen));
        }
    }

    private void refreshHeaderAndGrid() {
        int saved = AutomaticCallRoute.selected();
        boolean isManual = AutomaticCallRoute.isManualSelection() && saved != 0;
        String modeTag = saved == 0 ? tr("خودکار", "Auto")
                : (isManual ? tr("دستی · ", "Manual · ") + routeShort(saved)
                            : tr("هوشمند · ", "Smart · ") + routeShort(saved));
        savedPill.setText(modeTag);
        if (mine == null) resetAllRouteTiles();
    }

    private void updateRouteTileVisual(int mode, int state, String badgeLabel) {
        boolean isManualChosen = state == LineTestVisuals.BADGE_PASS
                && AutomaticCallRoute.isManualSelection()
                && AutomaticCallRoute.selected() == mode;
        int accent = switch (state) {
            case LineTestVisuals.BADGE_PASS -> isManualChosen ? VIOLET : PRIMARY;
            case LineTestVisuals.BADGE_FAIL -> DANGER;
            case LineTestVisuals.BADGE_ACTIVE -> CYAN;
            default -> routeAccent(mode);
        };
        LineTestVisuals.OptionIconView icon = routeIcons.get(mode);
        if (icon != null) icon.setBadgeState(state, accent);

        TextView badge = routeBadges.get(mode);
        if (badge != null) {
            badge.setText(badgeLabel);
            badge.setTextColor(state == LineTestVisuals.BADGE_IDLE ? MUTED : accent);
        }

        LinearLayout tile = routeTiles.get(mode);
        if (tile != null) {
            if (state == LineTestVisuals.BADGE_ACTIVE) {
                tile.setBackground(pillBg(
                        Color.argb(darkMode ? 48 : 28, Color.red(CYAN), Color.green(CYAN), Color.blue(CYAN)),
                        Color.argb(darkMode ? 155 : 125, Color.red(CYAN), Color.green(CYAN), Color.blue(CYAN)),
                        14));
            } else if (state == LineTestVisuals.BADGE_PASS) {
                boolean isSelected = AutomaticCallRoute.selected() == mode;
                int borderClr = isSelected && AutomaticCallRoute.isManualSelection() ? VIOLET : PRIMARY;
                tile.setBackground(pillBg(
                        Color.argb(darkMode ? 36 : 22, Color.red(borderClr), Color.green(borderClr), Color.blue(borderClr)),
                        Color.argb(isSelected ? (darkMode ? 155 : 130) : (darkMode ? 80 : 75),
                                Color.red(borderClr), Color.green(borderClr), Color.blue(borderClr)),
                        14));
            } else {
                tile.setBackground(pillBg(
                        darkMode ? Color.argb(125, 16, 23, 36) : Color.argb(215, 245, 249, 255),
                        darkMode ? Color.argb(46, 148, 163, 184) : Color.argb(115, 203, 213, 225),
                        14));
            }
        }
    }

    private void resetAllRouteTiles() {
        int saved = AutomaticCallRoute.selected();
        boolean isManual = AutomaticCallRoute.isManualSelection();
        for (int m : modes) {
            boolean verified = AutomaticCallRoute.isVerified(m);
            if (m == saved && isManual) {
                int ms = verified ? AutomaticCallRoute.verifiedLatency(m) : 0;
                String tag = verified
                        ? (tr("دستی ✓", "Manual ✓") + (ms > 0 ? " · " + ms + "ms" : ""))
                        : tr("انتخاب دستی ✓", "Manual ✓");
                updateRouteTileVisual(m, LineTestVisuals.BADGE_PASS, tag);
            } else if (verified) {
                int ms = AutomaticCallRoute.verifiedLatency(m);
                String tag = (m == saved)
                        ? (tr("هوشمند ✓", "Smart ✓") + (ms > 0 ? " · " + ms + "ms" : ""))
                        : (tr("تأییدشده ✓", "Passed ✓") + (ms > 0 ? " · " + ms + "ms" : ""));
                updateRouteTileVisual(m, LineTestVisuals.BADGE_PASS, tag);
            } else {
                updateRouteTileVisual(m, LineTestVisuals.BADGE_IDLE, tr("انتخاب دستی", "Tap to pick"));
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
            default -> tr("خودکار", "Auto");
        };
    }

    private String routeShortFa(int mode) {
        return switch (mode) {
            case 5 -> tr("هدایت مستقیم", "PSTN Redirect");
            case 6 -> tr("تزریق سیستمی", "AudioMgr TX");
            case 4 -> tr("غربالگری تماس", "Screening");
            case 8 -> tr("کامل سیستمی", "AudioMgr Full");
            case 9 -> tr("غربالگری+تزریق", "Screen + AM");
            case 10 -> tr("درگاه تلفنی", "Telephony RX");
            case 11 -> tr("تلفنی مستقیم", "Direct Tel");
            case 7 -> tr("سامسونگ TX", "Samsung TX");
            default -> tr("خودکار", "Auto");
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
        reactionHoldUntil = now() + 900L;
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
        View waitStop = activeCard.findViewWithTag("waiting_stop");
        if (waitStop != null) waitStop.setVisibility(View.VISIBLE);

        refreshVerifiedSection(false);
        refreshHeaderAndGrid();

        int saved = AutomaticCallRoute.selected();
        heroTitle.setText(stage == LineTestVisuals.STAGE_DONE_SAVED
                ? tr("مسیرهای موفق تأیید و ذخیره شدند", "Passing audio routes saved")
                : tr("آزمون هوشمند " + modes.length + " مسیر صوتی", "Adaptive " + modes.length + "-route audio test"));

        int a1 = stage == LineTestVisuals.STAGE_ERROR ? WARNING : PRIMARY;
        int a2 = stage == LineTestVisuals.STAGE_ERROR ? DANGER : CYAN;
        heroBanner.setAccentColors(a1, a2);
        sceneView.setLiveLevels(0, 0);
        sceneView.setStage(stage, routeShort(saved));

        String fallbackInfo = tr("وضعیت فعلی: ", "Current: ") + routeTitle(saved)
                + (AutomaticCallRoute.isManualSelection() ? tr(" (انتخاب دستی)", " (Manual)") : tr(" (خودکار هوشمند)", " (Smart Auto)"));
        statusText.setText(message == null || message.isEmpty() ? fallbackInfo : message);
        telemetryText.setText(tr(
                "میکروفون آیفون (ارسال) و صدای مخاطب (دریافت) حین تماس آزمون به‌صورت زنده در گراف بالا نمایش داده می‌شوند.",
                "Live iPhone mic (TX) and contact voice (RX) waveforms animate side by side above during the test call."));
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

        index = 0; best = 0; bestMs = Integer.MAX_VALUE; bestHasLatency = false; results = ""; step = null; probing = false;
        for (int i = 1; i < modes.length; i++) {
            for (int j = i; j > 0 && AutomaticCallRoute.priority(modes[j]) > AutomaticCallRoute.priority(modes[j - 1]); j--) {
                int v = modes[j]; modes[j] = modes[j - 1]; modes[j - 1] = v;
            }
        }
        for (int m : modes) {
            updateRouteTileVisual(m, LineTestVisuals.BADGE_IDLE, tr("در صف", "Queued"));
        }

        mine = new LineTrial(n, modes[index], false);
        expiry = now() + 120_000L;
        active = mine;
        AutomaticCallRoute.testing(true);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);

        setupCard.setVisibility(View.GONE);
        activeCard.setVisibility(View.VISIBLE);
        challengeCard.setVisibility(View.GONE);
        View waitStop = activeCard.findViewWithTag("waiting_stop");
        if (waitStop != null) waitStop.setVisibility(View.VISIBLE);
        revealCard(activeCard, 0);

        heroTitle.setText(tr("در انتظار تماس از آیفون…", "Waiting for iPhone call…"));
        heroBanner.setAccentColors(BLUE, CYAN);
        sceneView.setStage(LineTestVisuals.STAGE_WAITING_DIAL, n);
        tick();
    }

    private void finishSweep() {
        boolean saved = best != 0 && AutomaticCallRoute.saveTest(best, 2);
        int verifiedCount = AutomaticCallRoute.verifiedModes().length;
        String latencyPartFa = bestHasLatency ? (" با تأخیر " + bestMs + " میلی‌ثانیه") : "";
        String latencyPartEn = bestHasLatency ? (" at " + bestMs + " ms") : "";
        String msg = saved
                ? tr("بهترین مسیر («" + routeShortFa(best) + "»)" + latencyPartFa + " ذخیره شد (" + verifiedCount
                        + " مسیر تأییدشده آمادهٔ انتخاب دستی یا خودکار هوشمند است).",
                     "Best route (\"" + routeShort(best) + "\") saved" + latencyPartEn + " (" + verifiedCount
                        + " verified routes ready for Manual or Smart Auto).")
                : tr("آزمون پایان یافت و مسیر ذخیره‌شده قبلی بدون تغییر باقی ماند.",
                     "Test finished; the previously saved route was left unchanged.");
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
        View waitStop = activeCard.findViewWithTag("waiting_stop");
        if (waitStop != null) waitStop.setVisibility(View.GONE);
        confirmButton.setEnabled(true);
        confirmButton.setAlpha(1f);
        confirmButton.setText(tr("بله، صدا شنیده شد و نشتی نبود", "Yes, heard without leak"));

        updateRouteTileVisual(currentMode, LineTestVisuals.BADGE_ACTIVE, tr("در حال آزمون…", "Testing…"));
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
        int rawMs = step.median();
        boolean hasLatency = rawMs > 0 && rawMs < Integer.MAX_VALUE;
        int effectiveMs = hasLatency ? rawMs : 250;
        passed = passed && !step.failed;
        if (learn) AutomaticCallRoute.observe(testedMode, passed, effectiveMs);
        if (passed) {
            AutomaticCallRoute.recordVerified(testedMode, hasLatency ? rawMs : 0);
            if (best == 0 || (hasLatency && (!bestHasLatency || rawMs < bestMs))
                    || (!hasLatency && !bestHasLatency && effectiveMs < bestMs)) {
                bestMs = effectiveMs;
                bestHasLatency = hasLatency;
                best = testedMode;
            }
            refreshVerifiedSection(false);
        }
        String passBadge = hasLatency ? (rawMs + " ms ✓") : tr("تأییدشد ✓", "Passed ✓");
        results += routeShort(testedMode) + (passed ? (" ✓" + (hasLatency ? " " + rawMs + " ms" : "")) : " ×") + "\n";
        updateRouteTileVisual(testedMode,
                passed ? LineTestVisuals.BADGE_PASS : LineTestVisuals.BADGE_FAIL,
                passed ? passBadge : tr("ناموفق ×", "Failed ×"));
        if (passed) {
            triggerReaction(LineTestVisuals.STAGE_REACTION_PASS, passBadge, PRIMARY, CYAN);
        } else {
            triggerReaction(LineTestVisuals.STAGE_REACTION_FAIL, routeShort(testedMode), DANGER, WARNING);
        }
        step.closed = true;
        step = null;
        probing = false;
        audioGraphView.setIdle();
        challengeCard.setVisibility(View.GONE);
        if (++index >= modes.length) {
            main.postDelayed(this::finishSweep, 600L);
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
                    "اکنون از داخل آی‌تماس آیفون روی اتصال بلوتوث با شمارهٔ " + mine.number + " تماس بگیرید.",
                    "Dial " + mine.number + " now from iTamas on your iPhone over Bluetooth."));
            sceneView.setStage(LineTestVisuals.STAGE_WAITING_DIAL, mine.number);
        } else if (!CallRepository.callIDs().contains(mine.call) || CallRepository.callIDs().size() != 1) {
            finishSweep();
            return;
        } else if (!live()) {
            if (step != null) { finishSweep(); return; }
            heroTitle.setText(tr("در انتظار پاسخ مخاطب…", "Waiting for answer…"));
            statusText.setText(tr(
                    "تماس در حال برقراری است؛ به محض پاسخ مخاطب و شروع پل صوتی، آزمون مسیرها خودکار آغاز می‌شود.",
                    "Call is ringing; route testing begins automatically once your contact answers."));
            sceneView.setStage(LineTestVisuals.STAGE_WAITING_AUDIO, tr("در حال اتصال", "Connecting"));
        } else {
            if (step == null) beginStep();
            LineTrial t = step;
            if (t != null) {
                long elapsed = (System.nanoTime() - t.started) / 1_000_000L;
                if (t.failed || t.echo || (!heard && elapsed > 45_000L) || (t.opened == 0 && elapsed > 6_000L)) {
                    advance(false, t.failed || t.echo);
                    return;
                }

                audioGraphView.updateFromTrial(t);
                sceneView.setLiveLevels(t.txLevel, t.rxLevel);
                heroTitle.setText(tr("مرحلهٔ ", "Step ") + (index + 1) + "/" + modes.length + " · " + routeShortFa(t.mode));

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
                        ? tr("در حال تعویض به مسیر " + routeShortFa(t.mode) + "…", "Switching to " + routeShort(t.mode) + "…")
                        : heard
                        ? tr("عددی را که مخاطب تکرار کرد وارد کنید و دکمهٔ تأیید را بزنید.",
                             "Enter the number repeated by your contact and tap Verify.")
                        : tr("عدد ۳ رقمی زیر را در آیفون بخوانید؛ اگر مخاطب تکرار کرد و نشتی در اندروید نبود تأیید کنید.",
                             "Read the 3-digit code on iPhone; confirm if your contact repeats it with no leak on Android.");
                statusText.setText(prompt);

                String msLabel = t.median() == Integer.MAX_VALUE ? "…" : (t.median() + " ms");
                telemetryText.setText(
                        (t.played ? tr("پخش آیفون ✓", "iPhone ✓") : tr("پخش آیفون …", "iPhone …"))
                        + "  •  " + tr("ارسال: ", "TX: ") + (t.tx >= 9 ? "✓" : t.tx + "/9")
                        + "  •  " + tr("دریافت: ", "RX: ") + (t.rx >= 18 ? "✓" : t.rx + "/18")
                        + "  •  " + msLabel);

                confirmButton.setEnabled(true);
                confirmButton.setAlpha(1f);
                confirmButton.setText(heard
                        ? tr("تأیید پاسخ و ثبت مسیر", "Verify & accept route")
                        : tr("بله، صدا شنیده شد و نشتی نبود", "Yes, heard without leak"));
            }
        }
        main.postDelayed(this::tick, 90);
    }

    private void accept() {
        if (step == null || !live()) return;
        if (!heard) {
            heard = true;
            codeInput.setVisibility(View.VISIBLE);
            codeInput.requestFocus();
            confirmButton.setText(tr("تأیید پاسخ و ثبت مسیر", "Verify & accept route"));
            heroBanner.setAccentColors(VIOLET, PRIMARY);
            sceneView.setStage(LineTestVisuals.STAGE_VERIFY, tr("تأیید عدد", "Verify code"));
            return;
        }
        String entered = digits(codeInput.getText().toString());
        if (entered.isEmpty()) {
            shakeView(codeInput);
            statusText.setText(tr(
                    "ابتدا عدد ۳ رقمی تکرارشده توسط مخاطب را وارد کنید و سپس روی «تأیید پاسخ» بزنید.",
                    "Please enter the 3-digit number repeated by your contact first, then tap Verify."));
            codeInput.requestFocus();
            return;
        }
        if (!secret.equals(entered)) {
            shakeView(codeInput);
            advance(false, true);
            return;
        }
        if (probing) return;
        inspect(step, true);
    }

    private void inspect(LineTrial t, boolean confirmed) {
        probing = true;
        checked = now();
        new Thread(() -> {
            boolean fault = false;
            try {
                AudioWatchdogSnapshot s = ItamasBridgeManager.get(getApplicationContext()).boundedAudioProbe();
                String e = s.mediaEvidence() == null ? "" : s.mediaEvidence();
                fault = s.speaker() || e.matches(".*pcm_handset_patch=(mic|output|both).*");
            } catch (Exception ignored) {
                // Probe timeout must not reject a route confirmed via the live 3-digit code.
                fault = false;
            }
            boolean bad = fault;
            main.post(() -> {
                if (step != t) return;
                probing = false;
                if (!live()) { finishSweep(); return; }
                if (bad) advance(false, true);
                else if (confirmed) advance(true, true);
            });
        }, "LineProof").start();
    }
}
