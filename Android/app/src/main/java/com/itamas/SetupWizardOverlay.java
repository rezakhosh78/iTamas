package com.itamas;

import android.animation.ValueAnimator;
import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.LinearGradient;
import android.graphics.Paint;
import android.graphics.Path;
import android.graphics.RectF;
import android.graphics.Shader;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.view.animation.AccelerateDecelerateInterpolator;
import android.view.animation.PathInterpolator;
import android.widget.FrameLayout;
import android.widget.LinearLayout;
import android.widget.ScrollView;
import android.widget.TextView;

/**
 * Animated first-launch onboarding and interactive step-by-step setup wizard
 * with Back navigation, auto-launch per step, and distinct animated illustrations.
 */
final class SetupWizardOverlay extends FrameLayout {

    interface Host {
        boolean isDarkMode();
        Typeface regularFont();
        Typeface boldFont();
        String batteryGuide(boolean fa);
        boolean hasVendorSettings();
        void openVendorSettings();
        boolean isStepDone(int stepIndex);
        void performStepAction(int stepIndex);
        void onLanguageToggled();
        void onLanguageSelected(String lang);
        void onWizardFinished();
    }

    private static final int INTRO_COUNT = 4;
    static final int BATTERY_STEP = 5;
    private static final int STEP_COUNT = BATTERY_STEP + 1;

    private final Host host;
    private final boolean dark;
    private final int bgTop;
    private final int bgBottom;
    private final int surface;
    private final int accent = Color.rgb(13, 148, 136);      // Emerald Teal
    private final int accentAlt = Color.rgb(79, 70, 229);    // Indigo
    private final int success = Color.rgb(16, 185, 129);     // Mint Green
    private final int textPrimary;
    private final int textMuted;

    // mode: 0 = intro slides, 1 = interactive setup steps, 2 = all set celebration
    private int mode;
    private int index;
    private final boolean[] autoTriggered = new boolean[STEP_COUNT];
    private FrameLayout stage;
    private LinearLayout dotsRow;
    private TextView primaryBtn;
    private TextView secondaryBtn;
    private TextView backBtn;
    private TextView langBtn;
    private StepProgressRingView progressRing;

    SetupWizardOverlay(Context context, Host host, boolean startInSteps) {
        super(context);
        this.host = host;
        this.dark = host.isDarkMode();
        // Pure AMOLED Black (#000000) in dark mode, clean bright Light theme in day mode.
        this.bgTop = dark ? Color.BLACK : Color.rgb(250, 251, 255);
        this.bgBottom = dark ? Color.BLACK : Color.rgb(241, 245, 249);
        this.surface = dark ? Color.rgb(16, 16, 18) : Color.WHITE;
        this.textPrimary = dark ? Color.WHITE : Color.rgb(15, 23, 42);
        this.textMuted = dark ? Color.rgb(161, 161, 170) : Color.rgb(71, 85, 105);
        this.mode = startInSteps ? 1 : 0;
        this.index = 0;

        setClickable(true);
        setFocusable(true);
        if (dark) {
            setBackgroundColor(Color.BLACK);
        } else {
            GradientDrawable bg = new GradientDrawable(
                    GradientDrawable.Orientation.TOP_BOTTOM, new int[]{bgTop, bgBottom});
            setBackground(bg);
        }
        buildLayout();
        renderCurrent(false, 1);
    }

    boolean isBatteryStep() { return mode == 1 && index == BATTERY_STEP; }

    void restoreBatteryStep() {
        mode = 1;
        index = BATTERY_STEP;
        refreshLiveState();
    }

    void refreshLiveState() {
        if (mode == 1) {
            renderCurrent(false, 0);
        }
    }

    private void buildLayout() {
        boolean fa = AppLocalization.isPersian();
        setLayoutDirection(fa ? View.LAYOUT_DIRECTION_RTL : View.LAYOUT_DIRECTION_LTR);

        LinearLayout root = new LinearLayout(getContext());
        root.setOrientation(LinearLayout.VERTICAL);
        root.setPadding(dp(20), dp(42), dp(20), dp(24));

        LinearLayout topBar = new LinearLayout(getContext());
        topBar.setOrientation(LinearLayout.HORIZONTAL);
        topBar.setGravity(Gravity.CENTER_VERTICAL);

        backBtn = new TextView(getContext());
        backBtn.setText(fa ? "بازگشت" : "Back");
        backBtn.setTextSize(13);
        backBtn.setTextColor(textPrimary);
        backBtn.setTypeface(host.boldFont());
        backBtn.setPadding(dp(14), dp(7), dp(14), dp(7));
        GradientDrawable backBg = new GradientDrawable();
        backBg.setColor(dark ? Color.rgb(22, 22, 24) : Color.WHITE);
        backBg.setStroke(dp(1), dark ? Color.argb(38, 255, 255, 255) : Color.argb(26, 15, 23, 42));
        backBg.setCornerRadius(dp(18));
        backBtn.setBackground(backBg);
        backBtn.setOnClickListener(v -> goBack());
        topBar.addView(backBtn);

        View spacer1 = new View(getContext());
        topBar.addView(spacer1, new LinearLayout.LayoutParams(0, 1, 1));

        progressRing = new StepProgressRingView(getContext(), accent, success, textPrimary, dark, host.boldFont());
        topBar.addView(progressRing, new LinearLayout.LayoutParams(dp(44), dp(44)));

        View spacer2 = new View(getContext());
        topBar.addView(spacer2, new LinearLayout.LayoutParams(0, 1, 1));

        langBtn = new TextView(getContext());
        langBtn.setText(fa ? "English" : "فارسی");
        langBtn.setTextSize(13);
        langBtn.setTextColor(accent);
        langBtn.setTypeface(host.boldFont());
        langBtn.setPadding(dp(14), dp(7), dp(14), dp(7));
        GradientDrawable pillBg = new GradientDrawable();
        pillBg.setColor(dark ? Color.argb(45, 13, 148, 136) : Color.argb(28, 13, 148, 136));
        pillBg.setCornerRadius(dp(18));
        langBtn.setBackground(pillBg);
        langBtn.setOnClickListener(v -> host.onLanguageToggled());
        langBtn.setVisibility(View.INVISIBLE);
        langBtn.setClickable(false);
        topBar.addView(langBtn);

        root.addView(topBar, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));

        stage = new FrameLayout(getContext());
        root.addView(stage, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, 0, 1));

        dotsRow = new LinearLayout(getContext());
        dotsRow.setOrientation(LinearLayout.HORIZONTAL);
        dotsRow.setGravity(Gravity.CENTER);
        dotsRow.setLayoutDirection(View.LAYOUT_DIRECTION_LTR);
        LinearLayout.LayoutParams dotsLp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, dp(20));
        dotsLp.bottomMargin = dp(12);
        root.addView(dotsRow, dotsLp);

        primaryBtn = new TextView(getContext());
        primaryBtn.setGravity(Gravity.CENTER);
        primaryBtn.setTextSize(16);
        primaryBtn.setTextColor(Color.WHITE);
        primaryBtn.setTypeface(host.boldFont());
        primaryBtn.setPadding(dp(18), dp(15), dp(18), dp(15));
        GradientDrawable pBg = new GradientDrawable(
                GradientDrawable.Orientation.LEFT_RIGHT, new int[]{accent, accentAlt});
        pBg.setCornerRadius(dp(20));
        primaryBtn.setBackground(pBg);
        primaryBtn.setElevation(dp(4));
        root.addView(primaryBtn, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));

        secondaryBtn = new TextView(getContext());
        secondaryBtn.setGravity(Gravity.CENTER);
        secondaryBtn.setTextSize(14);
        secondaryBtn.setTextColor(textMuted);
        secondaryBtn.setTypeface(host.boldFont());
        secondaryBtn.setPadding(dp(14), dp(12), dp(14), dp(8));
        LinearLayout.LayoutParams sLp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        sLp.topMargin = dp(6);
        root.addView(secondaryBtn, sLp);

        addView(root, new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
    }

    private void goBack() {
        if (mode == 2) {
            mode = 1;
            index = STEP_COUNT - 1;
            renderCurrent(true, -1);
        } else if (mode == 1) {
            if (index > 0) {
                index--;
                renderCurrent(true, -1);
            } else {
                mode = 0;
                index = INTRO_COUNT - 1;
                renderCurrent(true, -1);
            }
        } else if (mode == 0 && index > 0) {
            index--;
            renderCurrent(true, -1);
        }
    }

    private void renderCurrent(boolean animate, int direction) {
        boolean fa = AppLocalization.isPersian();
        View nextView = buildPageView(fa);
        if (animate && stage.getChildCount() > 0) {
            View oldView = stage.getChildAt(0);
            float shift = dp(48) * (direction >= 0 ? 1 : -1) * (fa ? -1 : 1);
            nextView.setAlpha(0f);
            nextView.setTranslationX(shift);
            stage.addView(nextView, new FrameLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
            PathInterpolator interp = new PathInterpolator(0.22f, 1f, 0.36f, 1f);
            oldView.animate().alpha(0f).translationX(-shift * 0.6f).setDuration(240)
                    .setInterpolator(interp)
                    .withEndAction(() -> stage.removeView(oldView)).start();
            nextView.animate().alpha(1f).translationX(0f).setDuration(300)
                    .setInterpolator(interp).start();
        } else {
            stage.removeAllViews();
            stage.addView(nextView, new FrameLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        }

        boolean canGoBack = !(mode == 0 && index == 0);
        backBtn.setVisibility(canGoBack ? View.VISIBLE : View.INVISIBLE);
        langBtn.setVisibility(View.INVISIBLE);

        renderDots();
        updateButtons(fa);


    }

    private View buildPageView(boolean fa) {
        ScrollView sv = new ScrollView(getContext());
        sv.setFillViewport(true);
        sv.setOverScrollMode(View.OVER_SCROLL_NEVER);

        LinearLayout box = new LinearLayout(getContext());
        box.setOrientation(LinearLayout.VERTICAL);
        box.setGravity(Gravity.CENTER_HORIZONTAL);
        box.setPadding(dp(4), dp(10), dp(4), dp(12));

        int artKind = mode == 0 ? (index == 0 ? 9 : index - 1) : (mode == 1 ? (index == 0 ? 10 : (index == 1 ? 4 : (index == 2 ? 6 : (index == 3 ? 5 : 7)))) : 8);
        if (isBatteryStep()) artKind = 11;
        WizardHeroArtView art = new WizardHeroArtView(getContext(), artKind, accent, accentAlt, success, dark);
        LinearLayout.LayoutParams artLp = new LinearLayout.LayoutParams(dp(220), dp(176));
        artLp.topMargin = dp(4);
        artLp.bottomMargin = dp(16);
        box.addView(art, artLp);

        String title;
        String body;
        boolean stepDone = false;

        if (mode == 0) {
            String[] titlesFa = {
                    "زبان برنامه را انتخاب کنید",
                    "سیم‌کارت اندروید روی آیفون",
                    "ارتباط مستقیم و کاملاً امن",
                    "یک‌بار راه‌اندازی، همیشه آماده"
            };
            String[] titlesEn = {
                    "Choose Your Language",
                    "Your Android SIM on iPhone",
                    "Direct & Private Connection",
                    "Set Up Once, Ready Anytime"
            };
            String[] bodiesFa = {
                    "زبان دلخواه خود را برای ادامهٔ راه‌اندازی و استفاده از آی‌تماس انتخاب کنید.",
                    "تماس‌ها و پیامک‌های سیم‌کارت این گوشی بدون نیاز به اینترنت و از طریق بلوتوث روی آیفون شما می‌آیند.",
                    "هیچ تماس، پیامک یا مخاطبی به سرور ارسال نمی‌شود. همه‌چیز رمزنگاری‌شده و مستقیم بین دو گوشی شماست.",
                    "در ۶ مرحله، گزینه‌های توسعه‌دهنده، مجوزها، پل صوتی، تلفن پیش‌فرض، پیامک و تنظیمات باتری را بررسی می‌کنیم."
            };
            String[] bodiesEn = {
                    "Select your preferred language to continue setting up and using iTamas.",
                    "Calls and texts from this Android SIM ring right on your iPhone over local Bluetooth, with no internet required.",
                    "No calls, texts, or contacts ever leave your devices. Everything flows directly over an encrypted local link.",
                    "In 6 steps, review Developer Options, permissions, call audio, default phone app, SMS and battery settings."
            };
            title = fa ? titlesFa[index] : titlesEn[index];
            body = fa ? bodiesFa[index] : bodiesEn[index];
        } else if (mode == 1) {
            stepDone = host.isStepDone(index);
            String[] titlesFa = {
                    "۱. فعال‌سازی گزینه‌های توسعه‌دهنده",
                    "۲. مجوزهای تلفن، اعلان‌ها و بلوتوث",
                    "۳. راه‌اندازی پل صوتی تماس",
                    "۴. برنامه پیش‌فرض تماس",
                    "۵. مجوز پیامک (SMS)",
                    "۶. رفع محدودیت باتری"
            };
            String[] titlesEn = {
                    "1. Enable Developer Options",
                    "2. Phone, Notifications & Bluetooth",
                    "3. Call Audio Bridge",
                    "4. Default Phone App",
                    "5. SMS Permissions",
                    "6. Allow Background Activity"
            };
            String[] bodiesFa = {
                    "برای فعال‌سازی پل صوتی لازم است Developer Options روشن باشد. با زدن دکمه زیر وارد «درباره تلفن» شوید، سپس روی «شماره ساخت» (Build Number) ۷ بار پشت‌سرهم ضربه بزنید تا پیام توسعه‌دهنده شدن نمایش داده شود و به برنامه برگردید.",
                    "ابتدا مجوزهای تلفن، وضعیت سیم‌کارت، مخاطبین، اعلان‌ها و بلوتوث را تأیید کنید.",
                    "با زدن دکمه زیر، سرویس Wireless Debugging شروع شده و تنظیمات توسعه‌دهنده باز می‌شود. پس از وارد کردن کد ۶ رقمی در اعلان و اتصال، به‌صورت خودکار به همین مرحله برمی‌گردید.",
                    "آی‌تماس را به‌عنوان برنامه پیش‌فرض تلفن انتخاب کنید تا پاسخ‌گویی و مدیریت تماس‌ها بدون اختلال انجام شود.",
                    "مجوز ارسال و دریافت پیامک (SMS) را تأیید کنید تا پیامک‌های این سیم‌کارت روی آیفون شما همگام‌سازی شوند.",
                    ""
            };
            String[] bodiesEn = {
                    "Developer Options is required for the Call Audio Bridge. Tap below to open About Phone, then tap Build Number 7 times in a row until Developer Options is enabled, and return here.",
                    "Allow Phone, SIM status, Contacts, Notifications, and Nearby Bluetooth permissions.",
                    "Tapping below starts Wireless Debugging pairing and opens Developer Options. Once connected, you return right here automatically.",
                    "Set iTamas as the default phone app for seamless incoming and outgoing call control.",
                    "Allow SMS permissions so texts on this SIM sync seamlessly with your iPhone.",
                    ""
            };
            title = fa ? titlesFa[index] : titlesEn[index];
            body = isBatteryStep() ? host.batteryGuide(fa) : (fa ? bodiesFa[index] : bodiesEn[index]);
        } else {
            title = fa ? "همه‌چیز آماده است!" : "You're All Set!";
            body = fa
                    ? "راه‌اندازی آی‌تماس کامل شد. از این پس تماس‌ها و پیامک‌های سیم‌کارت این گوشی روی آیفون شما در دسترس هستند."
                    : "iTamas is configured and ready. Calls and texts from this Android SIM now bridge directly to your iPhone.";
        }

        TextView titleView = new TextView(getContext());
        titleView.setText(title);
        titleView.setTextSize(22);
        titleView.setTextColor(textPrimary);
        titleView.setTypeface(host.boldFont());
        titleView.setGravity(Gravity.CENTER);
        box.addView(titleView);

        if ((mode == 0 && index == 1) || (mode == 1 && index == 2)) {
            TextView wifiNotice = new TextView(getContext());
            wifiNotice.setText(mode == 0
                    ? (fa
                        ? "توجه: برای بار اول و جهت ایجاد پل صوتی و Wireless Debugging نیاز است به یک شبکه Wi-Fi متصل باشید؛ پس از آن دیگر نیازی به Wi-Fi نخواهد بود."
                        : "Note: For the first-time setup of Call Audio Bridge and Wireless Debugging, you need to connect to a Wi-Fi network; after that, Wi-Fi is no longer required.")
                    : (fa
                        ? "برای انجام این مرحله برای فقط یک بار نیاز به اتصال به یک WiFi هست تا این مرحله انجام شود"
                        : "For this step, connecting to a Wi-Fi network is required just once to complete setup."));
            wifiNotice.setTextSize(13.5f);
            wifiNotice.setTextColor(dark ? Color.rgb(250, 204, 21) : Color.rgb(180, 110, 0));
            wifiNotice.setTypeface(host.boldFont());
            wifiNotice.setGravity(Gravity.CENTER);
            wifiNotice.setLineSpacing(dp(3), 1.0f);
            wifiNotice.setPadding(dp(14), dp(10), dp(14), dp(10));
            GradientDrawable noticeBg = new GradientDrawable();
            noticeBg.setColor(dark ? Color.argb(38, 250, 204, 21) : Color.argb(26, 217, 119, 6));
            noticeBg.setCornerRadius(dp(14));
            noticeBg.setStroke(dp(1), dark ? Color.argb(95, 250, 204, 21) : Color.argb(85, 217, 119, 6));
            wifiNotice.setBackground(noticeBg);
            LinearLayout.LayoutParams noticeLp = new LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
            noticeLp.topMargin = dp(12);
            box.addView(wifiNotice, noticeLp);
        }

        TextView bodyView = new TextView(getContext());
        bodyView.setText(body);
        bodyView.setTextSize(false ? 14 : 15);
        bodyView.setTextColor(textMuted);
        bodyView.setTypeface(host.regularFont());
        bodyView.setGravity(false ? Gravity.START : Gravity.CENTER);
        bodyView.setLineSpacing(dp(4), 1.0f);
        LinearLayout.LayoutParams bodyLp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        bodyLp.topMargin = dp(12);
        if (false) {
            bodyView.setPadding(dp(16), dp(14), dp(16), dp(14));
            GradientDrawable cardBg = new GradientDrawable();
            cardBg.setColor(surface);
            cardBg.setCornerRadius(dp(18));
            cardBg.setStroke(dp(1), dark ? Color.argb(40, 255, 255, 255) : Color.argb(24, 15, 23, 42));
            bodyView.setBackground(cardBg);
        }
        box.addView(bodyView, bodyLp);
        if (isBatteryStep() && host.hasVendorSettings()) {
            LinearLayout.LayoutParams link = new LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
            link.topMargin = dp(12);
            box.addView(languageOptionCard(fa ? "تنظیمات اختصاصی گوشی" : "Device-specific settings",
                    null, false, host::openVendorSettings), link);
        }

        if (mode == 0 && index == 0) {
            LinearLayout langRow = new LinearLayout(getContext());
            langRow.setOrientation(LinearLayout.HORIZONTAL);
            langRow.setGravity(Gravity.CENTER);
            langRow.setLayoutDirection(View.LAYOUT_DIRECTION_LTR);
            LinearLayout.LayoutParams lrLp = new LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
            lrLp.topMargin = dp(20);
            langRow.addView(languageOptionCard("فارسی", null, fa, () -> host.onLanguageSelected("fa")),
                    new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1));
            View gap = new View(getContext());
            langRow.addView(gap, new LinearLayout.LayoutParams(dp(12), 1));
            langRow.addView(languageOptionCard("English", null, !fa, () -> host.onLanguageSelected("en")),
                    new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1));
            box.addView(langRow, lrLp);
        }

        if (mode == 1) {
            TextView badge = new TextView(getContext());
            badge.setText(stepDone
                    ? (fa ? "✓  این مرحله انجام شده است" : "✓  Completed")
                    : (fa ? "○  نیاز به انجام" : "○  Action Needed"));
            if (isBatteryStep()) {
                badge.setText(stepDone ? (fa ? "✓  بررسی اندروید موفق بود" : "✓  Android checks passed")
                        : (fa ? "تنظیمات باتری را بررسی کنید" : "Review battery settings"));
            }
            badge.setTextSize(13);
            badge.setTypeface(host.boldFont());
            badge.setTextColor(stepDone ? success : accent);
            badge.setPadding(dp(16), dp(8), dp(16), dp(8));
            GradientDrawable bBg = new GradientDrawable();
            bBg.setColor(stepDone
                    ? Color.argb(dark ? 45 : 28, 16, 185, 129)
                    : Color.argb(dark ? 45 : 24, 13, 148, 136));
            bBg.setCornerRadius(dp(16));
            badge.setBackground(bBg);
            LinearLayout.LayoutParams bLp = new LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
            bLp.topMargin = dp(16);
            box.addView(badge, bLp);
        }

        sv.addView(box);
        return sv;
    }

    private void renderDots() {
        dotsRow.removeAllViews();
        int total = mode == 0 ? INTRO_COUNT : (mode == 1 ? STEP_COUNT : 1);
        int active = mode == 2 ? 0 : index;
        for (int i = 0; i < total; i++) {
            View dot = new View(getContext());
            boolean isCurrent = i == active;
            GradientDrawable d = new GradientDrawable();
            d.setCornerRadius(dp(4));
            d.setColor(isCurrent ? accent : (dark ? Color.argb(70, 255, 255, 255) : Color.argb(55, 15, 23, 42)));
            dot.setBackground(d);
            LinearLayout.LayoutParams lp = new LinearLayout.LayoutParams(
                    isCurrent ? dp(24) : dp(8), dp(8));
            lp.leftMargin = dp(4);
            lp.rightMargin = dp(4);
            dotsRow.addView(dot, lp);
        }
    }

    private LinearLayout languageOptionCard(String title, String subtitle, boolean selected, Runnable onClick) {
        LinearLayout card = new LinearLayout(getContext());
        card.setOrientation(LinearLayout.VERTICAL);
        card.setGravity(Gravity.CENTER);
        card.setPadding(dp(14), dp(16), dp(14), dp(16));
        GradientDrawable bg = new GradientDrawable();
        bg.setColor(selected ? Color.argb(dark ? 46 : 24, 13, 148, 136) : surface);
        bg.setCornerRadius(dp(18));
        bg.setStroke(dp(selected ? 2 : 1), selected ? accent : (dark ? Color.argb(42, 255, 255, 255) : Color.argb(28, 15, 23, 42)));
        card.setBackground(bg);
        TextView t = new TextView(getContext());
        t.setText(title);
        t.setTextSize(17);
        t.setTextColor(selected ? accent : textPrimary);
        t.setTypeface(host.boldFont());
        card.addView(t);
        if (subtitle != null && !subtitle.isEmpty()) {
            TextView s = new TextView(getContext());
            s.setText(subtitle);
            s.setTextSize(12);
            s.setTextColor(textMuted);
            s.setTypeface(host.regularFont());
            LinearLayout.LayoutParams slp = new LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
            slp.topMargin = dp(4);
            card.addView(s, slp);
        }
        card.setOnClickListener(v -> onClick.run());
        return card;
    }

    private static String toDigits(int n, boolean fa) {
        String s = String.valueOf(n);
        if (!fa) return s;
        StringBuilder sb = new StringBuilder(s.length());
        for (int i = 0; i < s.length(); i++) {
            char c = s.charAt(i);
            sb.append(c >= '0' && c <= '9' ? (char) ('۰' + (c - '0')) : c);
        }
        return sb.toString();
    }

    private void updateButtons(boolean fa) {
        if (mode == 0) {
            progressRing.setProgress(index + 1, INTRO_COUNT, toDigits(index + 1, fa) + "/" + toDigits(INTRO_COUNT, fa), false);
            primaryBtn.setText(index < INTRO_COUNT - 1
                    ? (fa ? "ادامه" : "Continue")
                    : (fa ? "شروع راه‌اندازی" : "Start Setup"));
            primaryBtn.setOnClickListener(v -> {
                if (index < INTRO_COUNT - 1) {
                    index++;
                    renderCurrent(true, 1);
                } else {
                    mode = 1;
                    index = 0;
                    renderCurrent(true, 1);
                }
            });
            secondaryBtn.setVisibility(View.VISIBLE);
            secondaryBtn.setText(fa ? "رد کردن و ورود به برنامه" : "Skip for now");
            secondaryBtn.setOnClickListener(v -> finishWithFade());
        } else if (mode == 1) {
            boolean done = host.isStepDone(index);
            progressRing.setProgress(index + 1, STEP_COUNT, toDigits(index + 1, fa) + "/" + toDigits(STEP_COUNT, fa), done);
            if (isBatteryStep()) {
                // A Doze exemption alone cannot confirm the manufacturer's settings.
                primaryBtn.setText(fa ? "باز کردن اطلاعات برنامه" : "Open App Info");
                primaryBtn.setOnClickListener(v -> host.performStepAction(BATTERY_STEP));
                secondaryBtn.setVisibility(View.VISIBLE);
                secondaryBtn.setText(fa ? "پایان راه‌اندازی" : "Finish Setup");
                secondaryBtn.setOnClickListener(v -> advanceStep());
                return;
            }
            if (done) {
                primaryBtn.setText(index < STEP_COUNT - 1
                        ? (fa ? "مرحله بعدی" : "Next Step")
                        : (fa ? "پایان راه‌اندازی" : "Finish Setup"));
                primaryBtn.setOnClickListener(v -> advanceStep());
            } else {
                String actionLabel;
                if (index == 0) actionLabel = fa ? "رفتن به درباره تلفن (فعال‌سازی)" : "Open About Phone";
                else if (index == 1) actionLabel = fa ? "اعطای مجوزها و اعلان‌ها" : "Grant Permissions & Notifications";
                else if (index == 2) actionLabel = fa ? "راه‌اندازی پل صوتی" : "Set Up Call Audio Bridge";
                else if (index == 3) actionLabel = fa ? "انتخاب به‌عنوان برنامه پیش‌فرض تماس" : "Set as Default Phone App";
                else actionLabel = fa ? "اعطای مجوز پیامک (SMS)" : "Grant SMS Permissions";
                primaryBtn.setText(actionLabel);
                primaryBtn.setOnClickListener(v -> host.performStepAction(index));
            }
            secondaryBtn.setVisibility(View.VISIBLE);
            secondaryBtn.setText(done
                    ? (fa ? "بستن راهنما" : "Close Guide")
                    : (fa ? "فعلاً رد کن" : "Skip This Step"));
            secondaryBtn.setOnClickListener(v -> {
                if (done) finishWithFade();
                else advanceStep();
            });
        } else {
            progressRing.setProgress(STEP_COUNT, STEP_COUNT, "✓", true);
            primaryBtn.setText(fa ? "ورود به آی‌تماس" : "Open iTamas");
            primaryBtn.setOnClickListener(v -> finishWithFade());
            secondaryBtn.setVisibility(View.GONE);
        }
    }

    private void advanceStep() {
        if (index < STEP_COUNT - 1) {
            index++;
            renderCurrent(true, 1);
        } else {
            mode = 2;
            index = 0;
            renderCurrent(true, 1);
        }
    }

    private void finishWithFade() {
        animate().alpha(0f).scaleX(0.96f).scaleY(0.96f).setDuration(220)
                .withEndAction(host::onWizardFinished).start();
    }

    private int dp(int v) {
        return Math.round(v * getResources().getDisplayMetrics().density);
    }

    /** Distinct animated vector illustration for every single intro slide and setup step. */
    private static final class WizardHeroArtView extends View {
        private final int kind;
        private final int accent;
        private final int accentAlt;
        private final int success;
        private final boolean dark;
        private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private float phase = 0f;
        private ValueAnimator animator;

        WizardHeroArtView(Context context, int kind, int accent, int accentAlt, int success, boolean dark) {
            super(context);
            this.kind = kind;
            this.accent = accent;
            this.accentAlt = accentAlt;
            this.success = success;
            this.dark = dark;
        }

        @Override protected void onAttachedToWindow() {
            super.onAttachedToWindow();
            animator = ValueAnimator.ofFloat(0f, 1f);
            animator.setDuration(2200);
            animator.setRepeatCount(ValueAnimator.INFINITE);
            animator.setRepeatMode(ValueAnimator.REVERSE);
            animator.setInterpolator(new AccelerateDecelerateInterpolator());
            animator.addUpdateListener(a -> {
                phase = (float) a.getAnimatedValue();
                invalidate();
            });
            animator.start();
        }

        @Override protected void onDetachedFromWindow() {
            if (animator != null) animator.cancel();
            super.onDetachedFromWindow();
        }

        @Override protected void onDraw(Canvas canvas) {
            float w = getWidth();
            float h = getHeight();
            float cx = w / 2f;
            float cy = h / 2f;
            float r = Math.min(w, h) * 0.45f;

            int primaryColor = kind == 8 ? success : accent;
            int secondaryColor = kind == 8 ? accent : accentAlt;

            paint.setStyle(Paint.Style.FILL);
            paint.setShader(new LinearGradient(cx - r * 1.1f, cy - r, cx + r * 1.1f, cy + r,
                    Color.argb(dark ? 50 : 30, Color.red(primaryColor), Color.green(primaryColor), Color.blue(primaryColor)),
                    Color.argb(dark ? 34 : 18, Color.red(secondaryColor), Color.green(secondaryColor), Color.blue(secondaryColor)),
                    Shader.TileMode.CLAMP));
            RectF backdrop = new RectF(cx - r * 1.18f, cy - r * 0.92f, cx + r * 1.18f, cy + r * 0.92f);
            canvas.drawRoundRect(backdrop, r * 0.42f, r * 0.42f, paint);
            paint.setShader(null);

            paint.setStyle(Paint.Style.STROKE);
            paint.setStrokeWidth(r * 0.03f);
            paint.setColor(Color.argb((int) (40 + 45 * phase),
                    Color.red(primaryColor), Color.green(primaryColor), Color.blue(primaryColor)));
            canvas.drawCircle(cx, cy, r * (0.70f + 0.08f * phase), paint);

            float unit = r * 0.55f;
            if (kind == 0) {
                // Intro 0 & Step 5 (Pair with iPhone): Two phones + animated Bluetooth link dots
                drawPhone(canvas, cx - unit * 1.05f, cy, unit * 0.62f, unit * 1.12f, primaryColor, false);
                drawPhone(canvas, cx + unit * 1.05f, cy, unit * 0.62f, unit * 1.12f, secondaryColor, true);
                paint.setStyle(Paint.Style.FILL);
                for (int i = -1; i <= 1; i++) {
                    float dist = Math.abs(phase * 2f - (i + 1));
                    int alpha = (int) Math.max(70, 255 - dist * 130);
                    paint.setColor(Color.argb(alpha, Color.red(primaryColor), Color.green(primaryColor), Color.blue(primaryColor)));
                    canvas.drawCircle(cx + i * unit * 0.28f, cy, unit * 0.09f, paint);
                }
            } else if (kind == 1) {
                // Intro 1: Encrypted Shield + Lock
                Path shield = new Path();
                shield.moveTo(cx, cy - unit * 0.98f);
                shield.lineTo(cx + unit * 0.82f, cy - unit * 0.62f);
                shield.lineTo(cx + unit * 0.82f, cy + unit * 0.05f);
                shield.quadTo(cx + unit * 0.78f, cy + unit * 0.72f, cx, cy + unit * 1.02f);
                shield.quadTo(cx - unit * 0.78f, cy + unit * 0.72f, cx - unit * 0.82f, cy + unit * 0.05f);
                shield.lineTo(cx - unit * 0.82f, cy - unit * 0.62f);
                shield.close();
                paint.setStyle(Paint.Style.FILL);
                paint.setShader(new LinearGradient(cx - unit, cy - unit, cx + unit, cy + unit,
                        primaryColor, secondaryColor, Shader.TileMode.CLAMP));
                canvas.drawPath(shield, paint);
                paint.setShader(null);
                paint.setColor(Color.WHITE);
                paint.setStyle(Paint.Style.STROKE);
                paint.setStrokeWidth(unit * 0.11f);
                canvas.drawArc(new RectF(cx - unit * 0.24f, cy - unit * 0.42f, cx + unit * 0.24f, cy + unit * 0.06f),
                        180, 180, false, paint);
                paint.setStyle(Paint.Style.FILL);
                canvas.drawRoundRect(new RectF(cx - unit * 0.34f, cy - unit * 0.12f, cx + unit * 0.34f, cy + unit * 0.44f),
                        unit * 0.10f, unit * 0.10f, paint);
            } else if (kind == 2) {
                // Intro 2: Animated Checklist Card
                paint.setStyle(Paint.Style.FILL);
                paint.setColor(dark ? Color.rgb(18, 18, 20) : Color.WHITE);
                canvas.drawRoundRect(new RectF(cx - unit * 0.95f, cy - unit * 0.85f, cx + unit * 0.95f, cy + unit * 0.85f),
                        unit * 0.24f, unit * 0.24f, paint);
                for (int row = 0; row < 3; row++) {
                    float ry = cy - unit * 0.42f + row * unit * 0.42f;
                    paint.setColor(row <= (int) (phase * 2.4f) ? success : primaryColor);
                    canvas.drawCircle(cx - unit * 0.52f, ry, unit * 0.12f, paint);
                    paint.setColor(dark ? Color.argb(120, 226, 232, 240) : Color.argb(85, 30, 41, 59));
                    canvas.drawRoundRect(new RectF(cx - unit * 0.26f, ry - unit * 0.07f, cx + unit * 0.62f, ry + unit * 0.07f),
                            unit * 0.06f, unit * 0.06f, paint);
                }
            } else if (kind == 3) {
                // Step 1 (Allow Restricted Settings): App Info card + pulsing 3-dot (⋮) menu
                paint.setStyle(Paint.Style.FILL);
                paint.setColor(dark ? Color.rgb(18, 18, 20) : Color.WHITE);
                canvas.drawRoundRect(new RectF(cx - unit * 1.05f, cy - unit * 0.82f, cx + unit * 1.05f, cy + unit * 0.82f),
                        unit * 0.24f, unit * 0.24f, paint);
                float dotX = cx + unit * 0.68f;
                float dotY = cy - unit * 0.42f;
                paint.setColor(Color.argb((int) (140 + 115 * phase), Color.red(primaryColor), Color.green(primaryColor), Color.blue(primaryColor)));
                canvas.drawCircle(dotX, dotY, unit * 0.26f, paint);
                paint.setColor(Color.WHITE);
                for (int d = -1; d <= 1; d++) {
                    canvas.drawCircle(dotX, dotY + d * unit * 0.11f, unit * 0.04f, paint);
                }
                paint.setColor(primaryColor);
                canvas.drawRoundRect(new RectF(cx - unit * 0.72f, cy + unit * 0.05f, cx + unit * 0.72f, cy + unit * 0.50f),
                        unit * 0.14f, unit * 0.14f, paint);
                paint.setColor(Color.WHITE);
                canvas.drawRoundRect(new RectF(cx - unit * 0.48f, cy + unit * 0.22f, cx + unit * 0.48f, cy + unit * 0.33f),
                        unit * 0.05f, unit * 0.05f, paint);
            } else if (kind == 4) {
                // Step 2 (Permissions & Notifications): Animated Notification Bell with ringing tilt
                canvas.save();
                canvas.rotate((float) Math.sin(phase * Math.PI * 2.0) * 10f, cx, cy - unit * 0.6f);
                paint.setStyle(Paint.Style.FILL);
                paint.setShader(new LinearGradient(cx - unit, cy - unit, cx + unit, cy + unit,
                        primaryColor, secondaryColor, Shader.TileMode.CLAMP));
                canvas.drawArc(new RectF(cx - unit * 0.55f, cy - unit * 0.65f, cx + unit * 0.55f, cy + unit * 0.45f),
                        180, 180, true, paint);
                canvas.drawRoundRect(new RectF(cx - unit * 0.68f, cy + unit * 0.22f, cx + unit * 0.68f, cy + unit * 0.46f),
                        unit * 0.12f, unit * 0.12f, paint);
                canvas.drawCircle(cx, cy + unit * 0.58f, unit * 0.16f, paint);
                paint.setShader(null);
                canvas.restore();
            } else if (kind == 5) {
                // Step 3 (Default Phone App): Smartphone actively placing a call with animated waves
                float shake = (float) Math.sin(phase * Math.PI * 4.0) * 3.5f;
                // Animated outward calling rings
                paint.setStyle(Paint.Style.STROKE);
                paint.setStrokeWidth(unit * 0.06f);
                for (int wIdx = 0; wIdx < 2; wIdx++) {
                    float waveP = (phase + wIdx * 0.5f) % 1.0f;
                    int waveAlpha = (int) ((1f - waveP) * 180);
                    paint.setColor(Color.argb(waveAlpha, Color.red(success), Color.green(success), Color.blue(success)));
                    canvas.drawCircle(cx, cy, unit * (0.65f + waveP * 0.65f), paint);
                }
                canvas.save();
                canvas.rotate(shake, cx, cy);
                float pw = unit * 0.88f;
                float ph = unit * 1.48f;
                drawPhone(canvas, cx, cy, pw, ph, primaryColor, true);
                // Active green call avatar & call button inside phone screen
                paint.setStyle(Paint.Style.FILL);
                paint.setColor(Color.argb(46, Color.red(success), Color.green(success), Color.blue(success)));
                canvas.drawCircle(cx, cy - ph * 0.12f, pw * (0.26f + 0.05f * phase), paint);
                paint.setColor(success);
                canvas.drawCircle(cx, cy - ph * 0.12f, pw * 0.18f, paint);
                // White phone handset glyph inside avatar
                paint.setColor(Color.WHITE);
                paint.setStyle(Paint.Style.STROKE);
                paint.setStrokeCap(Paint.Cap.ROUND);
                paint.setStrokeWidth(pw * 0.065f);
                canvas.drawArc(new RectF(cx - pw * 0.10f, cy - ph * 0.12f - pw * 0.10f,
                        cx + pw * 0.10f, cy - ph * 0.12f + pw * 0.10f), 135, 95, false, paint);
                // Simulated calling status bar + green answer pill at bottom of screen
                paint.setStyle(Paint.Style.FILL);
                paint.setColor(dark ? Color.argb(130, 226, 232, 240) : Color.argb(95, 30, 41, 59));
                canvas.drawRoundRect(new RectF(cx - pw * 0.24f, cy + ph * 0.08f, cx + pw * 0.24f, cy + ph * 0.13f),
                        pw * 0.03f, pw * 0.03f, paint);
                paint.setColor(success);
                canvas.drawRoundRect(new RectF(cx - pw * 0.20f, cy + ph * 0.22f, cx + pw * 0.20f, cy + ph * 0.34f),
                        pw * 0.08f, pw * 0.08f, paint);
                canvas.restore();
            } else if (kind == 6) {
                // Step 4 (Call Audio Bridge): Animated Equalizer Waveform
                paint.setStyle(Paint.Style.FILL);
                float[] heights = {0.42f, 0.82f, 1.0f, 0.72f, 0.48f};
                for (int i = 0; i < 5; i++) {
                    float bx = cx + (i - 2) * unit * 0.34f;
                    float wave = (float) Math.sin((phase * Math.PI * 2.0) + i * 0.9) * 0.25f + 0.75f;
                    float bh = unit * 0.85f * heights[i] * wave;
                    paint.setColor(i % 2 == 0 ? primaryColor : secondaryColor);
                    canvas.drawRoundRect(new RectF(bx - unit * 0.10f, cy - bh / 2f, bx + unit * 0.10f, cy + bh / 2f),
                            unit * 0.10f, unit * 0.10f, paint);
                }
            } else if (kind == 7) {
                // Step 5 (SMS Permissions): Animated SMS speech bubble
                paint.setStyle(Paint.Style.FILL);
                paint.setShader(new LinearGradient(cx - unit, cy - unit, cx + unit, cy + unit,
                        primaryColor, secondaryColor, Shader.TileMode.CLAMP));
                RectF bubble = new RectF(cx - unit * 0.92f, cy - unit * 0.68f, cx + unit * 0.92f, cy + unit * 0.48f);
                canvas.drawRoundRect(bubble, unit * 0.30f, unit * 0.30f, paint);
                Path tail = new Path();
                tail.moveTo(cx - unit * 0.40f, cy + unit * 0.44f);
                tail.lineTo(cx - unit * 0.68f, cy + unit * 0.80f);
                tail.lineTo(cx - unit * 0.08f, cy + unit * 0.44f);
                tail.close();
                canvas.drawPath(tail, paint);
                paint.setShader(null);
                paint.setColor(Color.WHITE);
                for (int i = -1; i <= 1; i++) {
                    float dist = Math.abs(phase * 2f - (i + 1));
                    int alpha = (int) Math.max(110, 255 - dist * 110);
                    paint.setColor(Color.argb(alpha, 255, 255, 255));
                    canvas.drawCircle(cx + i * unit * 0.34f, cy - unit * 0.10f, unit * 0.10f, paint);
                }
            } else if (kind == 9) {
                // Intro 0 (Language Picker): Animated rotating meridian globe + speech badges
                paint.setStyle(Paint.Style.STROKE);
                paint.setStrokeWidth(unit * 0.08f);
                paint.setColor(primaryColor);
                canvas.drawCircle(cx, cy, unit * 0.82f, paint);
                float tilt = (float) Math.sin(phase * Math.PI * 2.0) * unit * 0.28f;
                canvas.drawOval(new RectF(cx - unit * 0.36f - tilt * 0.25f, cy - unit * 0.82f,
                        cx + unit * 0.36f + tilt * 0.25f, cy + unit * 0.82f), paint);
                canvas.drawLine(cx - unit * 0.80f, cy - unit * 0.26f, cx + unit * 0.80f, cy - unit * 0.26f, paint);
                canvas.drawLine(cx - unit * 0.80f, cy + unit * 0.26f, cx + unit * 0.80f, cy + unit * 0.26f, paint);
                // Floating bilingual badges
                paint.setStyle(Paint.Style.FILL);
                paint.setColor(secondaryColor);
                float bob = (float) Math.sin(phase * Math.PI * 2.0) * unit * 0.08f;
                canvas.drawRoundRect(new RectF(cx + unit * 0.35f, cy - unit * 0.92f + bob,
                        cx + unit * 1.05f, cy - unit * 0.42f + bob), unit * 0.16f, unit * 0.16f, paint);
                paint.setColor(success);
                canvas.drawRoundRect(new RectF(cx - unit * 1.05f, cy + unit * 0.42f - bob,
                        cx - unit * 0.35f, cy + unit * 0.92f - bob), unit * 0.16f, unit * 0.16f, paint);
            } else if (kind == 10) {
                // Step 0 (Developer Options): Animated phone tapping Build Number 7 times with pulse ripple
                float pw = unit * 0.92f;
                float ph = unit * 1.48f;
                drawPhone(canvas, cx, cy, pw, ph, primaryColor, false);
                // List rows inside phone screen
                paint.setStyle(Paint.Style.FILL);
                for (int row = 0; row < 3; row++) {
                    float ry = cy - ph * 0.26f + row * ph * 0.20f;
                    boolean isBuildRow = (row == 2);
                    paint.setColor(isBuildRow ? secondaryColor : (dark ? Color.argb(90, 226, 232, 240) : Color.argb(65, 30, 41, 59)));
                    canvas.drawRoundRect(new RectF(cx - pw * 0.34f, ry, cx + pw * 0.34f, ry + ph * 0.11f),
                            pw * 0.06f, pw * 0.06f, paint);
                }
                // Animated tap ripple on Build Number row
                float tapY = cy + ph * 0.20f;
                paint.setStyle(Paint.Style.STROKE);
                paint.setStrokeWidth(unit * 0.06f);
                paint.setColor(Color.argb((int) ((1f - phase) * 220), Color.red(success), Color.green(success), Color.blue(success)));
                canvas.drawCircle(cx + pw * 0.10f, tapY, unit * (0.14f + phase * 0.38f), paint);
                paint.setStyle(Paint.Style.FILL);
                paint.setColor(success);
                canvas.drawCircle(cx + pw * 0.10f, tapY, unit * 0.12f, paint);
            } else if (kind == 11) {
                paint.setColor(primaryColor);
                paint.setStrokeWidth(unit * .085f);
                paint.setStyle(Paint.Style.STROKE);
                canvas.drawRoundRect(cx-unit, cy-.56f*unit, cx+.85f*unit, cy+.56f*unit,
                        .18f*unit, .18f*unit, paint);
                paint.setStyle(Paint.Style.FILL);
                canvas.drawRoundRect(cx+.94f*unit, cy-.2f*unit, cx+1.08f*unit, cy+.2f*unit,
                        .06f*unit, .06f*unit, paint);
                paint.setColor(success);
                canvas.drawRoundRect(cx-.86f*unit, cy-.42f*unit, cx+(.34f+.36f*phase)*unit,
                        cy+.42f*unit, .1f*unit, .1f*unit, paint);
                Path bolt = new Path();
                bolt.moveTo(cx+.05f*unit, cy-.36f*unit);
                bolt.lineTo(cx-.36f*unit, cy+.05f*unit);
                bolt.lineTo(cx-.10f*unit, cy+.05f*unit);
                bolt.lineTo(cx-.20f*unit, cy+.36f*unit);
                bolt.lineTo(cx+.22f*unit, cy-.05f*unit);
                bolt.lineTo(cx-.02f*unit, cy-.05f*unit);
                bolt.close();
                paint.setColor(Color.WHITE);
                canvas.drawPath(bolt, paint);
            } else {
                // Done Celebration: Mint Green Checkmark
                paint.setStyle(Paint.Style.FILL);
                paint.setShader(new LinearGradient(cx - unit, cy - unit, cx + unit, cy + unit,
                        primaryColor, secondaryColor, Shader.TileMode.CLAMP));
                canvas.drawCircle(cx, cy, unit * 0.88f, paint);
                paint.setShader(null);
                paint.setColor(Color.WHITE);
                paint.setStyle(Paint.Style.STROKE);
                paint.setStrokeCap(Paint.Cap.ROUND);
                paint.setStrokeJoin(Paint.Join.ROUND);
                paint.setStrokeWidth(unit * 0.15f);
                canvas.drawLine(cx - unit * 0.36f, cy + unit * 0.04f, cx - unit * 0.08f, cy + unit * 0.34f, paint);
                canvas.drawLine(cx - unit * 0.08f, cy + unit * 0.34f, cx + unit * 0.42f, cy - unit * 0.26f, paint);
            }
        }

        private void drawPhone(Canvas canvas, float cx, float cy, float pw, float ph, int color, boolean hasIsland) {
            paint.setStyle(Paint.Style.FILL);
            paint.setColor(color);
            RectF body = new RectF(cx - pw / 2f, cy - ph / 2f, cx + pw / 2f, cy + ph / 2f);
            canvas.drawRoundRect(body, pw * 0.22f, pw * 0.22f, paint);
            paint.setColor(dark ? Color.rgb(10, 10, 12) : Color.rgb(248, 250, 252));
            RectF screen = new RectF(body.left + pw * 0.10f, body.top + pw * 0.12f,
                    body.right - pw * 0.10f, body.bottom - pw * 0.12f);
            canvas.drawRoundRect(screen, pw * 0.14f, pw * 0.14f, paint);
            if (hasIsland) {
                paint.setColor(Color.rgb(15, 23, 42));
                canvas.drawRoundRect(new RectF(cx - pw * 0.18f, screen.top + pw * 0.08f,
                        cx + pw * 0.18f, screen.top + pw * 0.18f), pw * 0.05f, pw * 0.05f, paint);
            }
        }
    }

    private static final class StepProgressRingView extends View {
        private final Paint trackPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint arcPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint textPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final int accentColor;
        private final int successColor;
        private float progress = 0.25f;
        private String label = "";
        private boolean completed;

        StepProgressRingView(Context context, int accentColor, int successColor, int textColor, boolean dark, Typeface boldFont) {
            super(context);
            this.accentColor = accentColor;
            this.successColor = successColor;
            trackPaint.setStyle(Paint.Style.STROKE);
            trackPaint.setStrokeWidth(context.getResources().getDisplayMetrics().density * 3.5f);
            trackPaint.setColor(dark ? Color.argb(55, 255, 255, 255) : Color.argb(38, 15, 23, 42));
            arcPaint.setStyle(Paint.Style.STROKE);
            arcPaint.setStrokeCap(Paint.Cap.ROUND);
            arcPaint.setStrokeWidth(context.getResources().getDisplayMetrics().density * 3.5f);
            arcPaint.setColor(accentColor);
            textPaint.setColor(textColor);
            textPaint.setTextAlign(Paint.Align.CENTER);
            textPaint.setTypeface(boldFont);
            textPaint.setTextSize(context.getResources().getDisplayMetrics().scaledDensity * 11.5f);
        }

        void setProgress(int current, int total, String text, boolean completed) {
            this.label = text;
            this.completed = completed;
            float target = total <= 0 ? 1f : Math.max(0.05f, Math.min(1f, (float) current / (float) total));
            arcPaint.setColor(completed ? successColor : accentColor);
            ValueAnimator anim = ValueAnimator.ofFloat(progress, target);
            anim.setDuration(260);
            anim.addUpdateListener(a -> {
                progress = (float) a.getAnimatedValue();
                invalidate();
            });
            anim.start();
        }

        @Override protected void onDraw(Canvas canvas) {
            float pad = trackPaint.getStrokeWidth();
            RectF oval = new RectF(pad, pad, getWidth() - pad, getHeight() - pad);
            canvas.drawArc(oval, 0, 360, false, trackPaint);
            canvas.drawArc(oval, -90, 360f * progress, false, arcPaint);
            Paint.FontMetrics fm = textPaint.getFontMetrics();
            float ty = getHeight() / 2f - (fm.ascent + fm.descent) / 2f;
            canvas.drawText(label, getWidth() / 2f, ty, textPaint);
        }
    }
}
