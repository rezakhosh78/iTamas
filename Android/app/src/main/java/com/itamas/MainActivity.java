package com.itamas;

import android.Manifest;
import android.app.Activity;
import android.bluetooth.BluetoothAdapter;
import android.bluetooth.BluetoothManager;
import android.app.role.RoleManager;
import android.app.AlertDialog;
import android.content.ClipData;
import android.content.ClipboardManager;
import android.content.Intent;
import android.content.pm.PackageManager;
import android.content.res.ColorStateList;
import android.database.Cursor;
import android.graphics.Color;
import android.graphics.Insets;
import android.graphics.Typeface;
import android.graphics.drawable.GradientDrawable;
import android.net.Uri;
import android.os.Build;
import android.os.Bundle;
import android.os.CountDownTimer;
import android.os.Handler;
import android.os.Looper;
import android.provider.Settings;
import android.provider.ContactsContract;
import android.provider.CallLog;
import android.telecom.TelecomManager;
import android.telephony.TelephonyManager;
import android.text.InputType;
import android.text.TextUtils;
import android.view.Gravity;
import android.view.View;
import android.view.ViewGroup;
import android.view.WindowInsets;
import android.widget.CheckBox;
import android.widget.ImageView;
import android.widget.EditText;
import android.widget.FrameLayout;
import android.widget.HorizontalScrollView;
import android.widget.LinearLayout;
import android.widget.RadioButton;
import android.widget.RadioGroup;
import android.widget.ScrollView;
import android.widget.Switch;
import android.widget.TextView;
import android.widget.Toast;
import android.text.TextWatcher;
import android.text.Editable;

import org.json.JSONObject;
import org.json.JSONArray;

import java.net.Inet4Address;
import java.net.InetAddress;
import java.net.NetworkInterface;
import java.util.ArrayList;
import java.util.Enumeration;
import java.util.List;
import java.util.UUID;
import java.util.concurrent.Executors;

public final class MainActivity extends Activity {
    private static final int ROLE_REQUEST = 100;
    private static final int BLUETOOTH_ENABLE_REQUEST = 107;
    private static final int BLUETOOTH_PERMISSION_REQUEST = 108;
    private static final int DEFAULT_APPS_REQUEST = 102;
    private static final int OPTIONAL_SMS_REQUEST = 103;
    private static final int CALL_ACCOUNT_PERMISSION_REQUEST = 104;
    private static final int DIAGNOSTIC_TXT_REQUEST = 106;
    private static final int CONTACTS_PERMISSION_REQUEST = 109;
    private static final int CALL_LOG_PERMISSION_REQUEST = 110;
    private static final java.util.concurrent.ExecutorService DIAGNOSTIC_WORKER = Executors.newSingleThreadExecutor();
    private static final String OPTIONAL_SMS_PROMPTED = "optional_sms_prompted";
    private static final java.util.concurrent.ExecutorService SMS_SCAN_WORKER =
            Executors.newSingleThreadExecutor();

    private static int BG = Color.rgb(243, 245, 255);
    private static int SURFACE = Color.WHITE;
    private static int SURFACE_HIGH = Color.rgb(234, 239, 255);
    private static int BORDER = Color.rgb(214, 221, 241);
    private static int PRIMARY = Color.rgb(20, 157, 111);
    private static int SUCCESS = Color.rgb(16, 185, 129);
    private static int CYAN = Color.rgb(0, 141, 166);
    private static int BLUE = Color.rgb(47, 128, 237);
    private static int TEXT = Color.rgb(30, 39, 66);
    private static int MUTED = Color.rgb(91, 105, 132);
    private static int WARNING = Color.rgb(176, 108, 12);
    private static int DANGER = Color.rgb(218, 55, 83);
    private static final String THEME_PREFS = "airsim_appearance";
    private Typeface vazirRegular, vazirBold;
    private Typeface scenesaHeader;
    private boolean darkMode;

    private void applyAppearance(boolean dark) {
        darkMode = dark;
        setTheme(dark ? android.R.style.Theme_Material_NoActionBar
                : android.R.style.Theme_Material_Light_NoActionBar);
        BG = dark ? Color.rgb(0, 0, 0) : Color.rgb(243, 245, 255);
        SURFACE = dark ? Color.rgb(16, 16, 16) : Color.WHITE;
        SURFACE_HIGH = dark ? Color.rgb(28, 28, 28) : Color.rgb(234, 239, 255);
        BORDER = dark ? Color.rgb(55, 55, 55) : Color.rgb(214, 221, 241);
        PRIMARY = dark ? Color.rgb(57, 211, 156) : Color.rgb(20, 157, 111);
        SUCCESS = dark ? Color.rgb(52, 211, 153) : Color.rgb(16, 185, 129);
        CYAN = dark ? Color.rgb(78, 211, 231) : Color.rgb(0, 141, 166);
        BLUE = dark ? Color.rgb(126, 174, 255) : Color.rgb(47, 128, 237);
        TEXT = dark ? Color.rgb(239, 244, 255) : Color.rgb(30, 39, 66);
        MUTED = dark ? Color.rgb(178, 193, 218) : Color.rgb(91, 105, 132);
        WARNING = dark ? Color.rgb(255, 194, 105) : Color.rgb(176, 108, 12);
        DANGER = dark ? Color.rgb(255, 116, 139) : Color.rgb(218, 55, 83);
    }

    private enum Page { STATUS, FAVORITES, RECENTS, CONTACTS, CALLS, VOICEMAIL, DEBUG, SETTINGS }
    private enum Feature { VOWLAN, AGENT, AUDIO_BRIDGE, PUSH, ITAMAS }

    private FrameLayout contentHost;
    private ViewGroup shellRoot;
    private LinearLayout bottomBar;
    private SetupWizardOverlay wizardOverlay;
    private final List<TextView> navigationItems = new ArrayList<>();
    private LinearLayout contactsRows;
    private EditText contactsSearch;
    private final java.util.concurrent.ExecutorService dataLoader =
            java.util.concurrent.Executors.newSingleThreadExecutor(r -> {
                Thread t = new Thread(r, "itamas-ui-loader");
                t.setDaemon(true);
                return t;
            });
    private final List<ContactPhone> contactPhones = new ArrayList<>();
    private final List<ContactPhone> uniqueContacts = new ArrayList<>();
    private volatile long contactsLoadedAtMs = 0L;
    private volatile boolean contactsLoading = false;
    private final List<RecentCallRow> cachedRecents = new ArrayList<>();
    private volatile long recentsLoadedAtMs = 0L;
    private volatile boolean recentsLoading = false;
    private ContactsListAdapter contactsAdapter;
    private RecentsListAdapter recentsAdapter;
    private TextView contactsEmptyView;
    private TextView contactsCountBadge;
    private TextView recentsEmptyView;
    private TextView recentsSummarySub;
    private TextView recentsFilterAllBtn, recentsFilterMissedBtn;
    private boolean recentsMissedOnly = false;
    private TextView dialMatchedContact;
    private TextView dialSimPill;
    private HomeVisuals.LiveStatusOrbView dialSimOrb;
    private HomeVisuals.ShimmerCallCircleView dialShimmerCall;
    private View dialEraseBtn;
    private final java.util.concurrent.ConcurrentHashMap<Integer, String> settingsPreferredModes =
            new java.util.concurrent.ConcurrentHashMap<>();
    private volatile long lastPreferredModeFetchMs = 0L;
    private long selectedContactId = -1;
    private static final class ContactPhone {
        final long id;
        final String name, number, searchName, searchDigits;
        ContactPhone(long id, String name, String number) {
            this.id = id;
            this.name = name;
            this.number = number;
            this.searchName = name == null ? "" : name.toLowerCase(java.util.Locale.ROOT);
            this.searchDigits = AppLocalization.asciiDigits(number == null ? "" : number).replaceAll("[^0-9+*#]", "");
        }
    }
    private static final class RecentCallRow {
        final String display, dial, subText, timeText, initial;
        final boolean missed;
        final int accent;
        RecentCallRow(String display, String dial, String subText, String timeText, String initial, boolean missed, int accent) {
            this.display = display;
            this.dial = dial;
            this.subText = subText;
            this.timeText = timeText;
            this.initial = initial;
            this.missed = missed;
            this.accent = accent;
        }
    }
    private View dockIndicator;
    private Page currentPage = Page.STATUS;
    private Page detailReturnPage = Page.STATUS;
    private int settingsSection = -1;
    private TextView wlanConnectionState, bleConnectionState;
    private View wlanConnectionDot, bleConnectionDot;
    private BridgeAnimationView bridgeAnimation, pairingAnimation;
    private TextView pairingConnectionHint;
    private TextView heroStatus, heroHint, heroTransportBadge;
    private final GuideCheckBadgeView[] guideChecks = new GuideCheckBadgeView[6];
    private final TextView[] guideActions = new TextView[6];
    private final TextView[] networkLabels = new TextView[2];
    private final Object[] networkCallbacks = new Object[2];
    private final android.telephony.TelephonyManager[] networkDisplayManagers = new android.telephony.TelephonyManager[2];
    private final int[] networkCallbackSubscriptions = {-1, -1};
    private final int[] networkOverrides = {0, 0};
    private final int[] networkDisplayTypes = {0, 0};
    private TextView bluetoothHeroButton;
    private TextView homeAudioSetupButton;
    private HomeVisuals.AuroraHeroContainer homeAuroraHero;
    private HomeVisuals.LiveStatusOrbView homeHeroOrb;
    private HomeVisuals.ShimmerActionButton homeConnectButton;
    private View homeTelemetryDivider;
    private LinearLayout homeTelemetryRow;
    private LinearLayout homeBleTelemetryChip, homeRemoteTelemetryChip;
    private HomeVisuals.LinkQualityBarsView homeBleQualityBars, homeRemoteQualityBars;
    private TextView homeBleTelemetryText, homeRemoteTelemetryText;
    private HomeServiceRow callsFeatureRow, messagesFeatureRow, audioFeatureRow, privilegeFeatureRow;
    private TextView callsFeatureStatus, messagesFeatureStatus, audioFeatureStatus, privilegeFeatureStatus;
    private static final class HomeServiceRow {
        final LinearLayout container;
        final HomeVisuals.HomeVectorBadgeView icon;
        final HomeVisuals.LiveStatusOrbView orb;
        final LinearLayout pill;
        final TextView state;
        final int baseAccent;
        HomeServiceRow(LinearLayout container, HomeVisuals.HomeVectorBadgeView icon,
                       HomeVisuals.LiveStatusOrbView orb, LinearLayout pill, TextView state, int baseAccent) {
            this.container = container;
            this.icon = icon;
            this.orb = orb;
            this.pill = pill;
            this.state = state;
            this.baseAccent = baseAccent;
        }
    }
    private long connectingUntil;
    private TextView blePairingInstruction, blePairingSubtitle;
    private HomeVisuals.AuroraHeroContainer pairingAuroraHero;
    private HomeVisuals.AuroraAccentBanner pairingCodeAuroraCard;
    private HomeVisuals.LiveStatusOrbView pairingBadgeOrb;
    private LinearLayout pairingBadgePill;
    private TextView pairingBadgeText;
    private HomeVisuals.ShimmerActionButton pairingPrimaryAction;
    private String lastBLEQR = "";
    private final Runnable connectionRefresh = new Runnable() {
        @Override public void run() {
            if (!resumed) return;
            renderConnectionState();
            renderPairingAnimation();
            renderDialAction();
            refreshGuideChecks();
        if (wizardOverlay != null) wizardOverlay.refreshLiveState();
            if (simNames[0] != null && simNames[0].isShown() && simNames[0].isAttachedToWindow()
                    && android.os.SystemClock.elapsedRealtime() - simReadTime >= 1000) refreshSimCards();
            handler.postDelayed(this, 1000);
        }
    };
    private HealthTile pcmHealthTile;
    private HealthTile privilegeHealthTile;
    private HealthTile agentHealthTile, pushHealthTile;
    private TextView audioCompatibilityTitle;
    private TextView audioCompatibilityDetails;
    private LiveStatusPoller pcmStatusPoller;
    private boolean resumed;
    private AppUpdatePresenter appUpdates;
    private DonationManager donationManager;

    private EditText endpoint;
    private EditText token;
    private EditText number;
    private ImageView dialAction;
    private EditText feedbackDescription;
    private EditText feedbackRemark;
    private String selectedMode;
    private TextView status;
    private TextView itamasStatus;

    private TextView voBLEPairingCodeView;
    private TextView voBLEClearCredentialButton;
    private boolean voBLEAuthenticationVisible;
    private LinearLayout debugRows;
    private String lastRenderedDebugLog;
    private String lastRenderedDebugFilter;
    private TextView agentRefreshResult;
    private String agentRefreshMessage = "";
    private int agentRefreshColor = MUTED;
    private int agentRefreshGeneration;
    // Store the stable log category key; the chip label is localized separately.
    private String activeDebugFilter = "All";
    private boolean realtimeLogging = false;
    private boolean agentOnline;
    private String agentDetail = AppLocalization.t("Not checked");
    private boolean pushConfigured;
    private String pushDetail = AppLocalization.t("Not checked yet");
    private String pushDiagnostic = AppLocalization.t("The agent’s push status has not been read");
	private boolean cloudEnabled;
	private boolean cloudRelayConfigured;
	private String cloudLastError = "";
	private boolean crashPromptShown;
    private boolean startupSetupPending;
    private boolean startupSetupInFlight;
    private boolean startupSetupCompleted;
    private boolean directSetupPromptedThisLaunch;
    private final long activityCreatedAtMs = android.os.SystemClock.elapsedRealtime();
    private final Runnable startupSetup = () -> {
        if (startupSetupPending) continueStartupSetup();
    };


    private final Handler handler = new Handler(Looper.getMainLooper());
    private final Runnable debugRefresh = new Runnable() {
        @Override public void run() {
            if (currentPage == Page.DEBUG && realtimeLogging) {
                refreshDebugLog();
                handler.postDelayed(this, 2_000);
            }
        }
    };
    private final Runnable voBLEAuthenticationRefresh = new Runnable() {
        @Override public void run() {
            if (!voBLEAuthenticationVisible) return;
            renderVoBLEAuthenticationStatus();
            renderPairingAnimation();
            handler.postDelayed(this, 500);
        }
    };

    @Override protected void onCreate(Bundle state) {
        super.onCreate(state);
        android.content.SharedPreferences themePrefs = getSharedPreferences(THEME_PREFS, MODE_PRIVATE);
        boolean systemDark = (getResources().getConfiguration().uiMode
                & android.content.res.Configuration.UI_MODE_NIGHT_MASK)
                == android.content.res.Configuration.UI_MODE_NIGHT_YES;
        applyAppearance(themePrefs.contains("dark") ? themePrefs.getBoolean("dark", systemDark) : systemDark);
        AppLocalization.initialize(this);
        try {
            vazirRegular = Typeface.createFromAsset(getAssets(), "fonts/Vazirmatn-Regular.ttf");
            vazirBold = Typeface.createFromAsset(getAssets(), "fonts/Vazirmatn-Bold.ttf");
            scenesaHeader = Typeface.createFromAsset(getAssets(), "fonts/Scenesa.ttf");
        } catch (RuntimeException error) { BridgeLog.error("vazirmatn_load_failed", error); }
        getWindow().getDecorView().setLayoutDirection(AppLocalization.isPersian() ? View.LAYOUT_DIRECTION_RTL : View.LAYOUT_DIRECTION_LTR);
        appUpdates = new AppUpdatePresenter(this, () -> resumed && startupSetupCompleted
                && !startupSetupPending && !startupSetupInFlight && CallRepository.firstId().isEmpty());
        appUpdates.setOnStateChanged(() -> {
            if (currentPage == Page.SETTINGS && (settingsSection == 8 || settingsSection < 0)) {
                showPage(Page.SETTINGS);
            }
        });
        appUpdates.setOnPopupRequested(this::showAppUpdatePopup);
        donationManager = new DonationManager();
        pcmStatusPoller = new LiveStatusPoller(() -> {
            ItamasBridgeManager bridge = ItamasBridgeManager.get(this);
            bridge.refreshBridgeStatus();
            renderAudioCompatibility();
            refreshPrivilegeTile();
            if (currentPage == Page.SETTINGS) refreshItamasStatus();
            return bridge.bridgeRunning();
        }, this::renderPCMStatus, new LiveStatusPoller.Scheduler() {
            @Override public void postDelayed(Runnable task, long delayMillis) {
                handler.postDelayed(task, delayMillis);
            }
            @Override public void removeCallbacks(Runnable task) {
                handler.removeCallbacks(task);
            }
        }, 1_000);
        configureWindow();
        setContentView(buildShell());
        showPage(Page.STATUS);
        handleDonateDeepLink(getIntent());
        if (state != null && state.getBoolean("wizard_battery", false)) {
            showSetupWizard(true);
            wizardOverlay.restoreBatteryStep();
        } else if (!getSharedPreferences("setup_guide", MODE_PRIVATE).getBoolean("onboarding_v35_done", false)) {
            showSetupWizard(false);
        }
        Uri data = getIntent().getData();
        if (Intent.ACTION_DIAL.equals(getIntent().getAction()) && data != null) {
            showPage(Page.CALLS);
            if (number != null) number.setText(data.getSchemeSpecificPart());
        }
        refreshStatus();
        refreshAgent();
        if (wizardOverlay == null) {
            requestCoreRuntimePermissions();
        }
        // Pre-warm Contacts & Recent Calls caches on background thread so tabs open instantaneously!
        handler.postDelayed(this::prewarmPhoneDataAsync, 350L);
    }

    private void requestCoreRuntimePermissions() {
		String[] missingPermissions = RuntimePermissionPolicy.missingPermissions(
				Build.VERSION.SDK_INT,
				checkSelfPermission(Manifest.permission.CALL_PHONE) == PackageManager.PERMISSION_GRANTED,
				checkSelfPermission(Manifest.permission.SEND_SMS) == PackageManager.PERMISSION_GRANTED,
				checkSelfPermission(Manifest.permission.RECEIVE_SMS) == PackageManager.PERMISSION_GRANTED,
				checkSelfPermission(Manifest.permission.READ_PHONE_STATE) == PackageManager.PERMISSION_GRANTED,
				checkSelfPermission(Manifest.permission.READ_PHONE_NUMBERS) == PackageManager.PERMISSION_GRANTED,
				Build.VERSION.SDK_INT < 33 || checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS)
						== PackageManager.PERMISSION_GRANTED,
				Build.VERSION.SDK_INT < 31 || checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT)
						== PackageManager.PERMISSION_GRANTED,
				Build.VERSION.SDK_INT < 31 || checkSelfPermission(Manifest.permission.BLUETOOTH_ADVERTISE)
						== PackageManager.PERMISSION_GRANTED);
		if (missingPermissions.length > 0) {
            requestPermissions(missingPermissions, 101);
		} else {
			requestOptionalSMSPermission();
		}
    }

	@Override public void onRequestPermissionsResult(
			int requestCode, String[] permissions, int[] grantResults) {
		super.onRequestPermissionsResult(requestCode, permissions, grantResults);
		if (requestCode == DirectSetupDialog.REQ_PAIRING_NOTIFICATIONS
				&& (Build.VERSION.SDK_INT < 33
					|| checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED)) {
			DirectSetupDialog.startWirelessPairingNow(this);
		}
		if (wizardOverlay != null) {
			if (requestCode == 101) {
				startSMSInboxBaselineIfAuthorized();
				if (hasVoBLEPermissions()) com.itamas.voble.VoBLEGatewayService.start(this);
			}
			wizardOverlay.refreshLiveState();
			return;
		}
		if (requestCode == 101) requestOptionalSMSPermission();
		if (requestCode == 101 && hasVoBLEPermissions()) {
			com.itamas.voble.VoBLEGatewayService.start(this);
		}
		if (requestCode == BLUETOOTH_PERMISSION_REQUEST && hasVoBLEPermissions()) requestBluetoothEnable();
		if (requestCode == OPTIONAL_SMS_REQUEST) {
			startSMSInboxBaselineIfAuthorized();
			continueStartupSetup();
			if (currentPage == Page.SETTINGS) showPage(Page.SETTINGS);
		}
		if (requestCode == CONTACTS_PERMISSION_REQUEST && currentPage == Page.CONTACTS) {
			showPage(Page.CONTACTS);
		}
		if (requestCode == CALL_LOG_PERMISSION_REQUEST && currentPage == Page.RECENTS) {
			showPage(Page.RECENTS);
		}
		if (requestCode == CALL_ACCOUNT_PERMISSION_REQUEST && currentPage == Page.SETTINGS) {
			showPage(Page.SETTINGS);
		}
	}

	private void requestOptionalSMSPermission() {
		boolean granted = checkSelfPermission(Manifest.permission.READ_SMS) == PackageManager.PERMISSION_GRANTED;
		boolean prompted = getPreferences(MODE_PRIVATE).getBoolean(OPTIONAL_SMS_PROMPTED, false);
		String[] missing = RuntimePermissionPolicy.optionalInboxPermissions(granted, prompted);
		if (missing.length == 0) {
			continueStartupSetup();
			return;
		}
		getPreferences(MODE_PRIVATE).edit().putBoolean(OPTIONAL_SMS_PROMPTED, true).apply();
		requestPermissions(missing, OPTIONAL_SMS_REQUEST);
	}

	private boolean hasVoBLEPermissions() {
		return Build.VERSION.SDK_INT < 31
				|| (checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) == PackageManager.PERMISSION_GRANTED
				&& checkSelfPermission(Manifest.permission.BLUETOOTH_ADVERTISE) == PackageManager.PERMISSION_GRANTED);
	}

	private void startSMSInboxBaselineIfAuthorized() {
		if (checkSelfPermission(Manifest.permission.READ_SMS) == PackageManager.PERMISSION_GRANTED) {
			SMS_SCAN_WORKER.execute(() -> SMSInboxScanner.scanIfDue(getApplicationContext()));
		}
	}

    private void configureWindow() {
        getWindow().setSoftInputMode(android.view.WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE);
        if (Build.VERSION.SDK_INT >= 30) getWindow().setDecorFitsSystemWindows(false);
        getWindow().setStatusBarColor(BG);
        getWindow().setNavigationBarColor(BG);
        getWindow().getDecorView().setSystemUiVisibility(darkMode ? 0
                : View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR | View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR);
    }

    private View buildShell() {
        FrameLayout root = new FrameLayout(this);
        shellRoot = root;
        root.setBackgroundColor(BG);
        root.setLayoutDirection(AppLocalization.isPersian() ? View.LAYOUT_DIRECTION_RTL : View.LAYOUT_DIRECTION_LTR);
        root.setFitsSystemWindows(false);

        contentHost = new FrameLayout(this);
        root.addView(contentHost, new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));

        bottomBar = buildBottomBar();
        bottomBar.setElevation(dp(14));
        FrameLayout.LayoutParams barParams = new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, dp(66), Gravity.BOTTOM);
        barParams.bottomMargin = dp(10);
        root.addView(bottomBar, barParams);

        root.setOnApplyWindowInsetsListener((view, insets) -> {
            if (Build.VERSION.SDK_INT >= 30) {
                Insets bars = insets.getInsets(WindowInsets.Type.systemBars());
                Insets ime = insets.getInsets(WindowInsets.Type.ime());
                view.setPadding(bars.left, bars.top, bars.right, Math.max(bars.bottom, ime.bottom));
                View focused = getCurrentFocus();
                if (focused instanceof EditText && ime.bottom > 0) focused.post(() ->
                        focused.requestRectangleOnScreen(new android.graphics.Rect(0, 0,
                                focused.getWidth(), focused.getHeight()), false));
            } else {
                view.setPadding(0, insets.getSystemWindowInsetTop(), 0,
                        insets.getSystemWindowInsetBottom());
            }
            return insets;
        });
        return root;
    }

    private LinearLayout buildBottomBar() {
        LinearLayout bar = new LinearLayout(this);
        bar.setOrientation(LinearLayout.HORIZONTAL);
        bar.setLayoutDirection(View.LAYOUT_DIRECTION_LTR);
        bar.setGravity(Gravity.CENTER);
        bar.setPadding(dp(10), 0, dp(10), 0);
        bar.setBackgroundColor(Color.TRANSPARENT);
        FrameLayout glass = new FrameLayout(this);
        android.graphics.drawable.GradientDrawable glassBackground = new android.graphics.drawable.GradientDrawable(
                android.graphics.drawable.GradientDrawable.Orientation.TOP_BOTTOM,
                darkMode ? new int[]{Color.argb(188, 30, 34, 42), Color.argb(210, 18, 20, 26)}
                        : new int[]{Color.argb(196, 255, 255, 255), Color.argb(214, 244, 247, 251)});
        glassBackground.setCornerRadius(dp(30));
        glassBackground.setStroke(dp(1), darkMode ? Color.argb(72, 255, 255, 255) : Color.argb(175, 255, 255, 255));
        glass.setBackground(glassBackground);
        glass.setElevation(dp(8));
        glass.setClipToOutline(true);
        dockIndicator = new View(this);
        android.graphics.drawable.GradientDrawable sheen = new android.graphics.drawable.GradientDrawable(
                android.graphics.drawable.GradientDrawable.Orientation.TOP_BOTTOM,
                darkMode ? new int[]{Color.argb(82, 255, 255, 255), Color.argb(52, 255, 255, 255)}
                        : new int[]{Color.argb(38, 13, 148, 136), Color.argb(24, 13, 148, 136)});
        sheen.setCornerRadius(dp(24));
        dockIndicator.setBackground(sheen);
        FrameLayout.LayoutParams indicatorParams = new FrameLayout.LayoutParams(0,
                ViewGroup.LayoutParams.MATCH_PARENT);
        indicatorParams.topMargin = dp(5);
        indicatorParams.bottomMargin = dp(5);
        glass.addView(dockIndicator, indicatorParams);
        LinearLayout items = row();
        items.setLayoutDirection(View.LAYOUT_DIRECTION_LTR);
        items.setGravity(Gravity.CENTER);
        navigationItems.clear();
        items.addView(navigationItem(AppLocalization.isPersian() ? "خانه" : "Home", Page.STATUS),
                new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 1));
        items.addView(navigationItem(AppLocalization.t("Recents"), Page.RECENTS),
                new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 1));
        items.addView(navigationItem(AppLocalization.t("Contacts"), Page.CONTACTS),
                new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 1));
        items.addView(navigationItem(AppLocalization.t("Keypad"), Page.CALLS),
                new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 1));
        items.addView(navigationItem(AppLocalization.isPersian() ? "تنظیمات" : "Settings", Page.SETTINGS),
                new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.MATCH_PARENT, 1));
        glass.addView(items, new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        bar.addView(glass, new LinearLayout.LayoutParams(0, dp(62), 1));
        return bar;
    }

    private final class DockSymbol extends android.graphics.drawable.Drawable {
        private final Page page;
        private int color;
        private final android.graphics.Paint paint = new android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG);
        DockSymbol(Page page) { this.page = page; color = darkMode ? Color.WHITE : Color.BLACK; setBounds(0, 0, dp(25), dp(25)); }
        void setColor(int value) { color = value; invalidateSelf(); }
        @Override public int getIntrinsicWidth() { return dp(25); }
        @Override public int getIntrinsicHeight() { return dp(25); }
        @Override public void draw(android.graphics.Canvas canvas) {
            android.graphics.Rect b = getBounds();
            canvas.save(); canvas.translate(b.left, b.top);
            canvas.scale(b.width() / 24f, b.height() / 24f);
            paint.setColor(color);
            paint.setStyle(android.graphics.Paint.Style.FILL);
            if (page == Page.STATUS) {
                // Modern filled rounded Home silhouette with arched roof & clean doorway cutout
                android.graphics.Path house = new android.graphics.Path();
                house.moveTo(12f, 2.8f);
                house.cubicTo(12.6f, 2.8f, 13.2f, 3.0f, 13.7f, 3.4f);
                house.lineTo(20.6f, 9.2f);
                house.cubicTo(21.2f, 9.7f, 21.5f, 10.4f, 21.5f, 11.2f);
                house.lineTo(21.5f, 18.6f);
                house.cubicTo(21.5f, 20.1f, 20.3f, 21.2f, 18.8f, 21.2f);
                house.lineTo(5.2f, 21.2f);
                house.cubicTo(3.7f, 21.2f, 2.5f, 20.1f, 2.5f, 18.6f);
                house.lineTo(2.5f, 11.2f);
                house.cubicTo(2.5f, 10.4f, 2.8f, 9.7f, 3.4f, 9.2f);
                house.lineTo(10.3f, 3.4f);
                house.cubicTo(10.8f, 3.0f, 11.4f, 2.8f, 12f, 2.8f);
                house.close();
                paint.setStyle(android.graphics.Paint.Style.FILL);
                canvas.drawPath(house, paint);
                // Clean pill-shaped doorway cutout
                paint.setColor(darkMode ? Color.rgb(24, 28, 36) : Color.rgb(246, 248, 252));
                canvas.drawRoundRect(9.5f, 14.0f, 14.5f, 21.5f, 2.4f, 2.4f, paint);
                paint.setColor(color);
            } else if (page == Page.SETTINGS) {
                paint.setStyle(android.graphics.Paint.Style.STROKE);
                paint.setStrokeWidth(3.4f);
                paint.setStrokeCap(android.graphics.Paint.Cap.SQUARE);
                canvas.drawCircle(12, 12, 7.7f, paint);
                for (int tooth = 0; tooth < 8; tooth++) {
                    double angle = tooth * Math.PI / 4;
                    float x1 = 12 + 7.8f * (float)Math.cos(angle);
                    float y1 = 12 + 7.8f * (float)Math.sin(angle);
                    float x2 = 12 + 10.2f * (float)Math.cos(angle);
                    float y2 = 12 + 10.2f * (float)Math.sin(angle);
                    canvas.drawLine(x1, y1, x2, y2, paint);
                }
                paint.setColor(darkMode ? Color.rgb(43, 43, 45) : Color.WHITE);
                paint.setStyle(android.graphics.Paint.Style.FILL);
                canvas.drawCircle(12, 12, 3.6f, paint);
                paint.setColor(color);
                paint.setStyle(android.graphics.Paint.Style.STROKE);
                paint.setStrokeWidth(2.3f);
                canvas.drawCircle(12, 12, 3.6f, paint);
            } else if (page == Page.FAVORITES) {
                android.graphics.Path star = new android.graphics.Path();
                for (int i = 0; i < 10; i++) {
                    double a = -Math.PI / 2 + i * Math.PI / 5;
                    float radius = i % 2 == 0 ? 11f : 5.2f;
                    float x = 12 + radius * (float)Math.cos(a), y = 12 + radius * (float)Math.sin(a);
                    if (i == 0) star.moveTo(x, y); else star.lineTo(x, y);
                }
                star.close(); canvas.drawPath(star, paint);
            } else if (page == Page.RECENTS) {
                canvas.drawCircle(12, 12, 10, paint);
                paint.setColor(darkMode ? Color.rgb(43, 43, 45) : Color.WHITE);
                paint.setStyle(android.graphics.Paint.Style.STROKE);
                paint.setStrokeCap(android.graphics.Paint.Cap.ROUND);
                paint.setStrokeWidth(2.2f);
                canvas.drawLine(12, 5.7f, 12, 12, paint);
                canvas.drawLine(12, 12, 7.5f, 12, paint);
            } else if (page == Page.CONTACTS) {
                canvas.drawCircle(12, 12, 10, paint);
                paint.setColor(darkMode ? Color.rgb(43, 43, 45) : Color.WHITE);
                canvas.drawCircle(12, 9, 3.5f, paint);
                canvas.drawOval(5.5f, 14, 18.5f, 21, paint);
            } else if (page == Page.CALLS) {
                for (int row = 0; row < 3; row++)
                    for (int col = 0; col < 3; col++)
                        canvas.drawCircle(5 + col * 7, 5 + row * 7, 2.5f, paint);
            } else if (page == Page.VOICEMAIL) {
                paint.setStyle(android.graphics.Paint.Style.STROKE);
                paint.setStrokeWidth(2.1f);
                canvas.drawCircle(6.3f, 10, 4.2f, paint);
                canvas.drawCircle(17.7f, 10, 4.2f, paint);
                canvas.drawLine(6.3f, 14.2f, 17.7f, 14.2f, paint);
            }
            canvas.restore();
        }
        @Override public void setAlpha(int alpha) { paint.setAlpha(alpha); invalidateSelf(); }
        @Override public void setColorFilter(android.graphics.ColorFilter filter) { paint.setColorFilter(filter); invalidateSelf(); }
        @Override public int getOpacity() { return android.graphics.PixelFormat.TRANSLUCENT; }
    }

    private TextView navigationItem(String title, Page page) {
        TextView item = label(title, 10, darkMode ? Color.WHITE : Color.BLACK, Gravity.CENTER);
        item.setCompoundDrawablesWithIntrinsicBounds(null, new DockSymbol(page), null, null);
        item.setCompoundDrawablePadding(dp(3));
        item.setIncludeFontPadding(false);
        item.setPadding(dp(2), dp(8), dp(2), dp(8));
        item.setMaxLines(1);
        item.setTextSize(10);
        item.setLayoutDirection(View.LAYOUT_DIRECTION_LTR);
        item.setGravity(Gravity.CENTER);
        item.setOnClickListener(ignored -> { settingsSection = -1; showPage(page); });
        item.setTag(page);
        navigationItems.add(item);
        return item;
    }

    private void showPage(Page page) {
        if (pcmStatusPoller != null) pcmStatusPoller.stop();
        voBLEAuthenticationVisible = false;
        handler.removeCallbacks(voBLEAuthenticationRefresh);
        voBLEPairingCodeView = null;
        blePairingInstruction = null; blePairingSubtitle = null;
        pairingAuroraHero = null; pairingCodeAuroraCard = null;
        pairingBadgeOrb = null; pairingBadgePill = null; pairingBadgeText = null;
        pairingPrimaryAction = null;
        voBLEClearCredentialButton = null;
        pcmHealthTile = null;
        privilegeHealthTile = null;
        agentHealthTile = null; pushHealthTile = null;
        itamasStatus = null;
        audioCompatibilityTitle = null;
        audioCompatibilityDetails = null;

        contactsRows = null; contactsSearch = null;
        contactsAdapter = null; recentsAdapter = null;
        contactsEmptyView = null; contactsCountBadge = null;
        recentsEmptyView = null; recentsSummarySub = null;
        recentsFilterAllBtn = null; recentsFilterMissedBtn = null;
        dialMatchedContact = null; dialSimPill = null; dialSimOrb = null;
        dialShimmerCall = null; dialEraseBtn = null;
        java.util.Arrays.fill(guideChecks, null);
        java.util.Arrays.fill(guideActions, null);
        if (page != Page.CONTACTS) selectedContactId = -1;
        wlanConnectionState = null; bleConnectionState = null;
        wlanConnectionDot = null; bleConnectionDot = null;
        bridgeAnimation = null;
        homeAuroraHero = null;
        homeHeroOrb = null;
        homeConnectButton = null;
        homeTelemetryDivider = null;
        homeTelemetryRow = null;
        homeBleTelemetryChip = null; homeRemoteTelemetryChip = null;
        homeBleQualityBars = null; homeRemoteQualityBars = null;
        homeBleTelemetryText = null; homeRemoteTelemetryText = null;
        pairingAnimation = null; pairingConnectionHint = null;
        heroStatus = null; heroHint = null; heroTransportBadge = null;
        callsFeatureRow = null; messagesFeatureRow = null; audioFeatureRow = null; privilegeFeatureRow = null;
        callsFeatureStatus = null; messagesFeatureStatus = null; audioFeatureStatus = null; privilegeFeatureStatus = null;
        currentPage = page;
        int pageBackground = BG;
        if (shellRoot != null) shellRoot.setBackgroundColor(pageBackground);
        getWindow().setStatusBarColor(pageBackground);
        getWindow().setNavigationBarColor(pageBackground);
        handler.removeCallbacks(debugRefresh);
        bottomBar.setVisibility(View.VISIBLE);
        contentHost.removeAllViews();
        View content;
        switch (page) {
        case FAVORITES: content = favoritesPage(); break;
        case RECENTS: content = recentsPage(); break;
        case CALLS: content = callsPage(); break;
        case VOICEMAIL: content = voicemailPage(); break;
        case CONTACTS: content = contactsPage(); break;
        case DEBUG: content = debugPage(); break;
        case SETTINGS: content = settingsPage(); break;
        case STATUS:
        default: content = statusPage(); break;
        }
        applyPersianTypeface(content);
        contentHost.addView(content, new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        content.setAlpha(0f);
        content.setTranslationY(dp(6));
        content.animate().alpha(1f).translationY(0f).setDuration(140).start();
        updateNavigation();
        if (page == Page.DEBUG && realtimeLogging) handler.post(debugRefresh);
        if ((page == Page.STATUS || page == Page.SETTINGS) && resumed) pcmStatusPoller.start();
    }

    private View contactsPage() {
        LinearLayout root = pageRoot();
        root.setPadding(dp(18), dp(20), dp(18), 0);
        LinearLayout headerRow = row();
        headerRow.setGravity(Gravity.CENTER_VERTICAL);
        headerRow.addView(pageTitle(AppLocalization.t("Contacts"), null),
                new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1));
        if (selectedContactId >= 0) {
            TextView back = secondaryButton(AppLocalization.isPersian() ? "بازگشت" : "Back");
            back.setPadding(dp(14), dp(8), dp(14), dp(8));
            back.setOnClickListener(v -> { selectedContactId = -1; showPage(Page.CONTACTS); });
            animateButton(back);
            LinearLayout.LayoutParams backLp = new LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
            backLp.setMarginStart(dp(10));
            headerRow.addView(back, backLp);
        } else {
            headerRow.addView(phonePageMenu(), new LinearLayout.LayoutParams(dp(46), dp(46)));
        }
        root.addView(headerRow);

        if (checkSelfPermission(Manifest.permission.READ_CONTACTS) != PackageManager.PERMISSION_GRANTED) {
            TextView grant = primaryButton(AppLocalization.t("Allow contacts permission"), BLUE);
            grant.setOnClickListener(v -> requestPermissions(
                    new String[]{Manifest.permission.READ_CONTACTS}, CONTACTS_PERMISSION_REQUEST));
            animateButton(grant);
            root.addView(grant, matchWithTop(18));
            return root;
        }

        if (selectedContactId >= 0) {
            contactsRows = column(0);
            contactsRows.setPadding(0, dp(6), 0, dp(104));
            contactsRows.setClipToPadding(false);
            ScrollView detailScroll = new ScrollView(this);
            detailScroll.setFillViewport(true);
            detailScroll.setClipToPadding(false);
            detailScroll.setOverScrollMode(View.OVER_SCROLL_NEVER);
            detailScroll.addView(contactsRows);
            root.addView(detailScroll, new LinearLayout.LayoutParams(-1, 0, 1));
            renderContactDetails();
            return root;
        }

        boolean fa = AppLocalization.isPersian();
        // Live Aurora Contacts Header Banner
        HomeVisuals.AuroraAccentBanner contactsBanner = new HomeVisuals.AuroraAccentBanner(
                this, darkMode, Color.rgb(14, 165, 233), Color.rgb(99, 102, 241));
        contactsBanner.setCornerDp(22f);
        contactsBanner.setElevation(dp(4));

        LinearLayout cbBody = row();
        cbBody.setGravity(Gravity.CENTER_VERTICAL);
        cbBody.setPadding(dp(14), dp(12), dp(14), dp(12));
        HomeVisuals.HomeVectorBadgeView cbIcon = new HomeVisuals.HomeVectorBadgeView(
                this, HomeVisuals.HomeVectorBadgeView.ICON_SMS, Color.rgb(14, 165, 233), darkMode);
        cbIcon.setActiveState(true, Color.rgb(14, 165, 233));
        cbBody.addView(cbIcon, new LinearLayout.LayoutParams(dp(40), dp(40)));

        LinearLayout cbCopy = column(0);
        TextView cbTitle = label(fa ? "دفترچه مخاطبان" : "Phone Directory", 15, TEXT, Gravity.START);
        cbTitle.setTypeface(uiTypeface(true));
        cbCopy.addView(cbTitle);
        TextView cbSub = label(fa ? "جست‌وجوی سریع و تماس مستقیم با یک لمس" : "Instant search & one-tap calling", 11, MUTED, Gravity.START);
        cbCopy.addView(cbSub, matchWithTop(2));
        LinearLayout.LayoutParams cbLp = weighted();
        cbLp.setMarginStart(dp(11));
        cbBody.addView(cbCopy, cbLp);

        contactsCountBadge = label(uniqueContacts.isEmpty() ? "—"
                : (uniqueContacts.size() + (fa ? " مخاطب" : " saved")), 11, BLUE, Gravity.CENTER);
        contactsCountBadge.setTypeface(uiTypeface(true));
        contactsCountBadge.setPadding(dp(10), dp(5), dp(10), dp(5));
        contactsCountBadge.setBackground(rounded(
                Color.argb(darkMode ? 44 : 24, Color.red(BLUE), Color.green(BLUE), Color.blue(BLUE)),
                12,
                Color.argb(darkMode ? 95 : 65, Color.red(BLUE), Color.green(BLUE), Color.blue(BLUE)), 1));
        cbBody.addView(contactsCountBadge, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        contactsBanner.addView(cbBody, new FrameLayout.LayoutParams(-1, -2));
        root.addView(contactsBanner, matchWithTop(10));

        // Sleek Frosted Glass Search Capsule with clear button
        LinearLayout searchBox = row();
        searchBox.setGravity(Gravity.CENTER_VERTICAL);
        searchBox.setPadding(dp(14), dp(3), dp(10), dp(3));
        android.graphics.drawable.GradientDrawable searchBg = new android.graphics.drawable.GradientDrawable(
                android.graphics.drawable.GradientDrawable.Orientation.TL_BR,
                darkMode ? new int[]{Color.rgb(22, 28, 42), Color.rgb(15, 20, 32)}
                         : new int[]{Color.WHITE, Color.rgb(244, 248, 255)});
        searchBg.setCornerRadius(dp(20));
        searchBg.setStroke(dp(1), darkMode ? Color.argb(65, 148, 163, 184) : Color.argb(150, 203, 213, 225));
        searchBox.setBackground(searchBg);
        searchBox.setElevation(dp(2));

        ImageView searchIcon = icon(android.R.drawable.ic_menu_search, BLUE, 20);
        searchBox.addView(searchIcon, new LinearLayout.LayoutParams(dp(20), dp(20)));
        contactsSearch = new EditText(this);
        contactsSearch.setInputType(InputType.TYPE_CLASS_TEXT);
        contactsSearch.setSingleLine(true);
        contactsSearch.setBackgroundColor(Color.TRANSPARENT);
        contactsSearch.setTextColor(TEXT);
        contactsSearch.setHintTextColor(MUTED);
        contactsSearch.setTextSize(15);
        contactsSearch.setTypeface(uiTypeface(false));
        contactsSearch.setPadding(dp(10), dp(10), dp(8), dp(10));
        contactsSearch.setHint(AppLocalization.t("Search contacts"));
        searchBox.addView(contactsSearch, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1));

        TextView clearSearchBtn = label("✕", 13, MUTED, Gravity.CENTER);
        clearSearchBtn.setTypeface(uiTypeface(true));
        clearSearchBtn.setBackground(rounded(
                darkMode ? Color.argb(40, 148, 163, 184) : Color.argb(30, 100, 116, 139), 14, 0, 0));
        clearSearchBtn.setVisibility(View.GONE);
        clearSearchBtn.setOnClickListener(v -> contactsSearch.setText(""));
        animateButton(clearSearchBtn);
        searchBox.addView(clearSearchBtn, new LinearLayout.LayoutParams(dp(28), dp(28)));
        root.addView(searchBox, matchWithTop(10));

        if (android.animation.ValueAnimator.areAnimatorsEnabled()) {
            contactsBanner.setAlpha(0f); contactsBanner.setTranslationY(dp(10));
            contactsBanner.animate().alpha(1f).translationY(0f).setDuration(260).start();
            searchBox.setAlpha(0f); searchBox.setTranslationY(dp(10));
            searchBox.animate().alpha(1f).translationY(0f).setStartDelay(55L).setDuration(260).start();
        }

        FrameLayout listHost = new FrameLayout(this);
        android.widget.ListView listView = new android.widget.ListView(this);
        listView.setDivider(null);
        listView.setDividerHeight(0);
        listView.setSelector(android.R.color.transparent);
        listView.setPadding(0, dp(8), 0, dp(104));
        listView.setClipToPadding(false);
        listView.setOverScrollMode(View.OVER_SCROLL_NEVER);
        listView.setFastScrollEnabled(true);
        contactsAdapter = new ContactsListAdapter();
        listView.setAdapter(contactsAdapter);
        listHost.addView(listView, new FrameLayout.LayoutParams(-1, -1));

        contactsEmptyView = description(fa ? "در حال بارگذاری مخاطبان…" : "Loading contacts…");
        contactsEmptyView.setGravity(Gravity.CENTER);
        contactsEmptyView.setPadding(dp(16), dp(36), dp(16), dp(16));
        listHost.addView(contactsEmptyView, new FrameLayout.LayoutParams(-1, -2, Gravity.TOP | Gravity.CENTER_HORIZONTAL));
        root.addView(listHost, new LinearLayout.LayoutParams(-1, 0, 1));

        contactsSearch.addTextChangedListener(new TextWatcher() {
            @Override public void beforeTextChanged(CharSequence s, int start, int count, int after) {}
            @Override public void onTextChanged(CharSequence s, int start, int before, int count) {
                clearSearchBtn.setVisibility(s.length() > 0 ? View.VISIBLE : View.GONE);
                renderContacts(s.toString());
            }
            @Override public void afterTextChanged(Editable s) {}
        });

        // Show cached contacts IMMEDIATELY (0ms UI block) and refresh asynchronously if stale!
        if (!uniqueContacts.isEmpty()) {
            renderContacts("");
        }
        long age = android.os.SystemClock.elapsedRealtime() - contactsLoadedAtMs;
        if (uniqueContacts.isEmpty() || age > 20_000L) {
            loadContactsAsync(false);
        }
        return root;
    }

    private View phonePageMenu() {
        TextView menu = label("•••", 19, darkMode ? Color.WHITE : Color.BLACK, Gravity.CENTER);
        menu.setContentDescription(AppLocalization.t("Settings"));
        menu.setOnClickListener(v -> {
            android.widget.PopupMenu popup = new android.widget.PopupMenu(this, menu);
            popup.getMenu().add(AppLocalization.t("Dashboard")).setOnMenuItemClickListener(item -> {
                showPage(Page.STATUS); return true;
            });
            popup.getMenu().add(AppLocalization.t("Settings")).setOnMenuItemClickListener(item -> {
                settingsSection = -1; showPage(Page.SETTINGS); return true;
            });
            if (currentPage == Page.CALLS) popup.getMenu().add(AppLocalization.t("Select Default Calling SIM"))
                    .setOnMenuItemClickListener(item -> { chooseDefaultCallAccount(); return true; });
            popup.show();
        });
        return menu;
    }

    private View favoritesPage() {
        LinearLayout root = pageRoot();
        root.addView(pageTitle(AppLocalization.t("Favorites"), null));
        root.addView(phonePageMenu(), new LinearLayout.LayoutParams(dp(46), dp(46)));
        LinearLayout list = column(0);
        root.addView(scroll(list), new LinearLayout.LayoutParams(-1, 0, 1));
        if (checkSelfPermission(Manifest.permission.READ_CONTACTS) != PackageManager.PERMISSION_GRANTED) {
            TextView grant = secondaryButton(AppLocalization.t("Allow contacts permission"));
            grant.setOnClickListener(v -> requestPermissions(new String[]{Manifest.permission.READ_CONTACTS}, CONTACTS_PERMISSION_REQUEST));
            list.addView(grant); return root;
        }
        String[] fields = {ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME,
                ContactsContract.CommonDataKinds.Phone.NUMBER};
        try (Cursor cursor = getContentResolver().query(ContactsContract.CommonDataKinds.Phone.CONTENT_URI,
                fields, ContactsContract.CommonDataKinds.Phone.STARRED + "=1", null,
                ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME + " ASC")) {
            if (cursor != null) while (cursor.moveToNext()) {
                String name = cursor.getString(0), dial = cursor.getString(1);
                TextView row = label((name == null ? dial : name) + "  ›", 18, TEXT, Gravity.START | Gravity.CENTER_VERTICAL);
                row.setPadding(dp(16), 0, dp(12), 0);
                row.setOnClickListener(v -> { showPage(Page.CALLS); number.setText(dial); });
                list.addView(row, new LinearLayout.LayoutParams(-1, dp(62)));
            }
        } catch (RuntimeException error) { BridgeLog.error("favorites_query_failed", error); }
        return root;
    }

    private View recentsPage() {
        LinearLayout root = pageRoot();
        root.setPadding(dp(18), dp(20), dp(18), 0);
        LinearLayout headerRow = row();
        headerRow.setGravity(Gravity.CENTER_VERTICAL);
        headerRow.addView(pageTitle(AppLocalization.t("Recents"), null),
                new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1));
        headerRow.addView(phonePageMenu(), new LinearLayout.LayoutParams(dp(46), dp(46)));
        root.addView(headerRow);

        if (checkSelfPermission(Manifest.permission.READ_CALL_LOG) != PackageManager.PERMISSION_GRANTED) {
            TextView grant = secondaryButton(AppLocalization.isPersian() ? "اجازهٔ نمایش تاریخچهٔ تماس" : "Allow call history");
            grant.setOnClickListener(v -> requestPermissions(new String[]{Manifest.permission.READ_CALL_LOG, Manifest.permission.WRITE_CALL_LOG}, CALL_LOG_PERMISSION_REQUEST));
            root.addView(grant, matchWithTop(18));
            return root;
        }

        boolean fa = AppLocalization.isPersian();
        // Live Aurora Call History Summary Card + All/Missed Glass Filter Pills
        HomeVisuals.AuroraAccentBanner recentsBanner = new HomeVisuals.AuroraAccentBanner(
                this, darkMode, Color.rgb(16, 185, 129), Color.rgb(14, 165, 233));
        recentsBanner.setCornerDp(22f);
        recentsBanner.setElevation(dp(4));

        LinearLayout rbBody = new LinearLayout(this);
        rbBody.setOrientation(LinearLayout.VERTICAL);
        rbBody.setPadding(dp(14), dp(12), dp(14), dp(12));

        LinearLayout rbTop = row();
        rbTop.setGravity(Gravity.CENTER_VERTICAL);
        HomeVisuals.HomeVectorBadgeView rbIcon = new HomeVisuals.HomeVectorBadgeView(
                this, HomeVisuals.HomeVectorBadgeView.ICON_CALL, Color.rgb(16, 185, 129), darkMode);
        rbIcon.setActiveState(true, Color.rgb(16, 185, 129));
        rbTop.addView(rbIcon, new LinearLayout.LayoutParams(dp(40), dp(40)));

        LinearLayout rbCopy = column(0);
        TextView rbTitle = label(fa ? "تاریخچه تماس‌های اخیر" : "Recent Call History", 15, TEXT, Gravity.START);
        rbTitle.setTypeface(uiTypeface(true));
        rbCopy.addView(rbTitle);
        recentsSummarySub = label(fa ? "به‌روزرسانی زنده تماس‌ها" : "Live call log synced", 11, MUTED, Gravity.START);
        rbCopy.addView(recentsSummarySub, matchWithTop(2));
        LinearLayout.LayoutParams rbLp = weighted();
        rbLp.setMarginStart(dp(11));
        rbTop.addView(rbCopy, rbLp);
        rbBody.addView(rbTop);

        LinearLayout filterRow = row();
        filterRow.setGravity(Gravity.CENTER_VERTICAL);
        recentsFilterAllBtn = label(fa ? "همه تماس‌ها" : "All Calls", 12, TEXT, Gravity.CENTER);
        recentsFilterAllBtn.setTypeface(uiTypeface(true));
        recentsFilterAllBtn.setPadding(dp(10), dp(7), dp(10), dp(7));
        recentsFilterAllBtn.setOnClickListener(v -> {
            if (!recentsMissedOnly) return;
            recentsMissedOnly = false;
            applyRecentsFilterAndSummary();
        });
        animateButton(recentsFilterAllBtn);

        recentsFilterMissedBtn = label(fa ? "تماس‌های بی‌پاسخ" : "Missed", 12, TEXT, Gravity.CENTER);
        recentsFilterMissedBtn.setTypeface(uiTypeface(true));
        recentsFilterMissedBtn.setPadding(dp(10), dp(7), dp(10), dp(7));
        recentsFilterMissedBtn.setOnClickListener(v -> {
            if (recentsMissedOnly) return;
            recentsMissedOnly = true;
            applyRecentsFilterAndSummary();
        });
        animateButton(recentsFilterMissedBtn);

        filterRow.addView(recentsFilterAllBtn, weightedWithEnd(4));
        filterRow.addView(recentsFilterMissedBtn, weightedWithStart(4));
        rbBody.addView(filterRow, matchWithTop(10));

        recentsBanner.addView(rbBody, new FrameLayout.LayoutParams(-1, -2));
        root.addView(recentsBanner, matchWithTop(10));
        if (android.animation.ValueAnimator.areAnimatorsEnabled()) {
            recentsBanner.setAlpha(0f); recentsBanner.setTranslationY(dp(10));
            recentsBanner.animate().alpha(1f).translationY(0f).setDuration(260).start();
        }

        FrameLayout listHost = new FrameLayout(this);
        android.widget.ListView listView = new android.widget.ListView(this);
        listView.setDivider(null);
        listView.setDividerHeight(0);
        listView.setSelector(android.R.color.transparent);
        listView.setPadding(0, dp(8), 0, dp(104));
        listView.setClipToPadding(false);
        listView.setOverScrollMode(View.OVER_SCROLL_NEVER);
        recentsAdapter = new RecentsListAdapter();
        listView.setAdapter(recentsAdapter);
        listHost.addView(listView, new FrameLayout.LayoutParams(-1, -1));

        recentsEmptyView = description(fa ? "در حال بارگذاری تماس‌ها…" : "Loading recent calls…");
        recentsEmptyView.setGravity(Gravity.CENTER);
        recentsEmptyView.setPadding(dp(16), dp(36), dp(16), dp(16));
        listHost.addView(recentsEmptyView, new FrameLayout.LayoutParams(-1, -2, Gravity.TOP | Gravity.CENTER_HORIZONTAL));
        root.addView(listHost, new LinearLayout.LayoutParams(-1, 0, 1));

        // Display cached recent calls IMMEDIATELY (0ms UI freeze), then refresh in background!
        applyRecentsFilterAndSummary();
        long age = android.os.SystemClock.elapsedRealtime() - recentsLoadedAtMs;
        if (cachedRecents.isEmpty() || age > 8_000L) {
            loadRecentsAsync(false);
        }
        return root;
    }

    private View voicemailPage() {
        LinearLayout root = pageRoot();
        root.addView(pageTitle(AppLocalization.t("Voicemail"), null));
        root.addView(phonePageMenu(), new LinearLayout.LayoutParams(dp(46), dp(46)));
        TextView call = primaryButton(AppLocalization.isPersian() ? "تماس با پیام‌گیر صوتی" : "Call Voicemail", PRIMARY);
        call.setOnClickListener(v -> {
            try {
                TelephonyManager telephony = getSystemService(TelephonyManager.class);
                String voiceNumber = telephony == null ? null : telephony.getVoiceMailNumber();
                startActivity(new Intent(Intent.ACTION_DIAL,
                        voiceNumber == null || voiceNumber.isEmpty() ? Uri.parse("voicemail:")
                                : Uri.fromParts("tel", voiceNumber, null)));
            } catch (RuntimeException error) { toast(error.getMessage()); }
        });
        root.addView(call, matchWithTop(24));
        return root;
    }

    private void prewarmPhoneDataAsync() {
        if (isFinishing() || isDestroyed()) return;
        if (checkSelfPermission(Manifest.permission.READ_CONTACTS) == PackageManager.PERMISSION_GRANTED) {
            loadContactsAsync(true);
        }
        if (checkSelfPermission(Manifest.permission.READ_CALL_LOG) == PackageManager.PERMISSION_GRANTED) {
            loadRecentsAsync(true);
        }
    }

    private void loadContactsAsync(boolean silent) {
        if (contactsLoading) return;
        if (checkSelfPermission(Manifest.permission.READ_CONTACTS) != PackageManager.PERMISSION_GRANTED) return;
        contactsLoading = true;
        final String unknownName = AppLocalization.t("Unknown contact");
        dataLoader.execute(() -> {
            List<ContactPhone> all = new ArrayList<>(256);
            List<ContactPhone> unique = new ArrayList<>(256);
            java.util.HashSet<Long> seenIds = new java.util.HashSet<>(256);
            String[] projection = {
                    ContactsContract.CommonDataKinds.Phone.CONTACT_ID,
                    ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME,
                    ContactsContract.CommonDataKinds.Phone.NUMBER
            };
            try (Cursor cursor = getContentResolver().query(
                    ContactsContract.CommonDataKinds.Phone.CONTENT_URI,
                    projection, null, null,
                    ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME + " COLLATE LOCALIZED ASC")) {
                if (cursor != null) {
                    int idCol = cursor.getColumnIndexOrThrow(ContactsContract.CommonDataKinds.Phone.CONTACT_ID);
                    int nameCol = cursor.getColumnIndexOrThrow(ContactsContract.CommonDataKinds.Phone.DISPLAY_NAME);
                    int numCol = cursor.getColumnIndexOrThrow(ContactsContract.CommonDataKinds.Phone.NUMBER);
                    while (cursor.moveToNext()) {
                        String num = cursor.getString(numCol);
                        if (num == null) continue;
                        String trimmedNum = num.trim();
                        if (trimmedNum.isEmpty()) continue;
                        String rawName = cursor.getString(nameCol);
                        String cleanName = (rawName == null || rawName.trim().isEmpty()) ? unknownName : rawName.trim();
                        ContactPhone cp = new ContactPhone(cursor.getLong(idCol), cleanName, trimmedNum);
                        all.add(cp);
                        if (seenIds.add(cp.id)) unique.add(cp);
                    }
                }
            } catch (RuntimeException error) {
                BridgeLog.error("contacts_query_failed", error);
            }
            handler.post(() -> {
                contactsLoading = false;
                if (isFinishing() || isDestroyed()) return;
                contactPhones.clear();
                contactPhones.addAll(all);
                uniqueContacts.clear();
                uniqueContacts.addAll(unique);
                contactsLoadedAtMs = android.os.SystemClock.elapsedRealtime();
                if (!silent && currentPage == Page.CONTACTS && contactsAdapter != null) {
                    renderContacts(contactsSearch == null ? "" : contactsSearch.getText().toString());
                } else if (currentPage == Page.CALLS && number != null) {
                    updateDialContactMatch(number.getText().toString());
                }
            });
        });
    }

    private void loadRecentsAsync(boolean silent) {
        if (recentsLoading) return;
        if (checkSelfPermission(Manifest.permission.READ_CALL_LOG) != PackageManager.PERMISSION_GRANTED) return;
        recentsLoading = true;
        final boolean fa = AppLocalization.isPersian();
        final int cDanger = DANGER, cBlue = BLUE, cPrimary = PRIMARY;
        dataLoader.execute(() -> {
            List<RecentCallRow> loaded = new ArrayList<>(80);
            String[] fields = {CallLog.Calls.CACHED_NAME, CallLog.Calls.NUMBER, CallLog.Calls.TYPE, CallLog.Calls.DATE};
            try (Cursor cursor = getContentResolver().query(
                    CallLog.Calls.CONTENT_URI, fields, null, null, CallLog.Calls.DATE + " DESC")) {
                int count = 0;
                if (cursor != null) {
                    while (cursor.moveToNext() && count < 80) {
                        String name = cursor.getString(0);
                        String dial = cursor.getString(1);
                        int type = cursor.getInt(2);
                        long ts = cursor.getLong(3);
                        String cleanName = name == null ? "" : name.trim();
                        String cleanDial = dial == null ? "" : dial.trim();
                        String display = cleanName.isEmpty() ? (cleanDial.isEmpty() ? "—" : cleanDial) : cleanName;
                        String when = android.text.format.DateFormat.format("HH:mm", ts).toString();
                        boolean missed = type == CallLog.Calls.MISSED_TYPE || type == CallLog.Calls.REJECTED_TYPE;
                        boolean outgoing = type == CallLog.Calls.OUTGOING_TYPE;
                        int accent = missed ? cDanger : (outgoing ? cBlue : cPrimary);
                        String typeLabel = missed ? (fa ? "تماس بی‌پاسخ" : "Missed")
                                : (outgoing ? (fa ? "تماس خروجی" : "Outgoing") : (fa ? "تماس ورودی" : "Incoming"));
                        String arrow = missed ? "↙" : (outgoing ? "↗" : "↘");
                        String sub = arrow + " " + typeLabel + (!cleanName.isEmpty() && !cleanDial.isEmpty() ? " · " + cleanDial : "");
                        String initial = display.isEmpty() ? "#" : display.substring(0, 1).toUpperCase(java.util.Locale.ROOT);
                        loaded.add(new RecentCallRow(display, cleanDial, sub, when, initial, missed, accent));
                        count++;
                    }
                }
            } catch (RuntimeException error) {
                BridgeLog.error("recents_query_failed", error);
            }
            handler.post(() -> {
                recentsLoading = false;
                if (isFinishing() || isDestroyed()) return;
                cachedRecents.clear();
                cachedRecents.addAll(loaded);
                recentsLoadedAtMs = android.os.SystemClock.elapsedRealtime();
                if (!silent && currentPage == Page.RECENTS && recentsAdapter != null) {
                    applyRecentsFilterAndSummary();
                }
            });
        });
    }

    private int contactAvatarColor(String name) {
        int[] palette = {
                Color.rgb(16, 185, 129), Color.rgb(14, 165, 233), Color.rgb(99, 102, 241),
                Color.rgb(245, 158, 11), Color.rgb(236, 72, 153), Color.rgb(20, 184, 166)
        };
        int hash = name == null ? 0 : Math.abs(name.hashCode());
        return palette[hash % palette.length];
    }

    private void applyRecentsFilterAndSummary() {
        boolean fa = AppLocalization.isPersian();
        int totalCount = cachedRecents.size();
        int missedCount = 0;
        List<RecentCallRow> filtered = new ArrayList<>(totalCount);
        for (RecentCallRow r : cachedRecents) {
            if (r.missed) missedCount++;
            if (!recentsMissedOnly || r.missed) filtered.add(r);
        }
        if (recentsSummarySub != null) {
            if (totalCount == 0) {
                recentsSummarySub.setText(fa ? "هنوز تماسی ثبت نشده است" : "No calls recorded yet");
            } else {
                recentsSummarySub.setText(fa
                        ? (totalCount + " تماس اخیر · " + missedCount + " بی‌پاسخ")
                        : (totalCount + " recent · " + missedCount + " missed"));
            }
        }
        if (recentsFilterAllBtn != null) {
            int allClr = !recentsMissedOnly ? PRIMARY : MUTED;
            recentsFilterAllBtn.setTextColor(!recentsMissedOnly ? Color.WHITE : MUTED);
            recentsFilterAllBtn.setBackground(!recentsMissedOnly
                    ? rounded(PRIMARY, 14, 0, 0)
                    : rounded(darkMode ? Color.argb(38, 148, 163, 184) : Color.argb(24, 15, 23, 42), 14, 0, 0));
        }
        if (recentsFilterMissedBtn != null) {
            String mLabel = (fa ? "بی‌پاسخ" : "Missed") + (missedCount > 0 ? " (" + missedCount + ")" : "");
            recentsFilterMissedBtn.setText(mLabel);
            recentsFilterMissedBtn.setTextColor(recentsMissedOnly ? Color.WHITE : (missedCount > 0 ? DANGER : MUTED));
            recentsFilterMissedBtn.setBackground(recentsMissedOnly
                    ? rounded(DANGER, 14, 0, 0)
                    : rounded(darkMode ? Color.argb(38, 148, 163, 184) : Color.argb(24, 15, 23, 42), 14, 0, 0));
        }
        if (recentsAdapter != null) {
            recentsAdapter.setItems(filtered);
        }
        if (recentsEmptyView != null) {
            if (filtered.isEmpty()) {
                if (recentsLoading && totalCount == 0) {
                    recentsEmptyView.setText(fa ? "در حال بارگذاری تماس‌ها…" : "Loading recent calls…");
                } else {
                    recentsEmptyView.setText(recentsMissedOnly
                            ? (fa ? "تماس بی‌پاسخی وجود ندارد" : "No missed calls")
                            : (fa ? "تماس اخیری ثبت نشده است" : "No recent calls"));
                }
                recentsEmptyView.setVisibility(View.VISIBLE);
            } else {
                recentsEmptyView.setVisibility(View.GONE);
            }
        }
    }

    private void renderContacts(String query) {
        if (selectedContactId >= 0) {
            renderContactDetails();
            return;
        }
        if (contactsAdapter == null) return;
        String filter = AppLocalization.asciiDigits(query == null ? "" : query.trim())
                .toLowerCase(java.util.Locale.ROOT);
        List<ContactPhone> filtered;
        if (filter.isEmpty()) {
            filtered = uniqueContacts;
        } else {
            filtered = new ArrayList<>();
            java.util.HashSet<Long> matchedIds = new java.util.HashSet<>();
            for (ContactPhone entry : contactPhones) {
                if ((entry.searchName.contains(filter) || entry.searchDigits.contains(filter))
                        && matchedIds.add(entry.id)) {
                    filtered.add(entry);
                }
            }
        }
        contactsAdapter.setItems(filtered);
        if (contactsCountBadge != null) {
            boolean faBadge = AppLocalization.isPersian();
            contactsCountBadge.setText(filtered.size() + (faBadge ? " مخاطب" : " saved"));
        }
        if (contactsEmptyView != null) {
            if (filtered.isEmpty()) {
                contactsEmptyView.setText(AppLocalization.t(
                        contactPhones.isEmpty() ? "No contacts with phone numbers" : "No contacts found"));
                contactsEmptyView.setVisibility(View.VISIBLE);
            } else {
                contactsEmptyView.setVisibility(View.GONE);
            }
        }
    }

    private final class ContactsListAdapter extends android.widget.BaseAdapter {
        private List<ContactPhone> items = new ArrayList<>();
        private int lastAnimatedPos = -1;
        private final int callIconRes = getResources().getIdentifier("line_sym_action_call", "drawable", getPackageName());

        void setItems(List<ContactPhone> next) {
            items = new ArrayList<>(next);
            lastAnimatedPos = -1;
            notifyDataSetChanged();
        }

        @Override public int getCount() { return items.size(); }
        @Override public ContactPhone getItem(int position) { return items.get(position); }
        @Override public long getItemId(int position) { return items.get(position).id; }

        private final class Holder {
            LinearLayout cardRow;
            TextView avatar, nameView, numView;
            ImageView callBtn;
            ContactPhone bound;
        }

        @Override public View getView(int position, View convertView, ViewGroup parent) {
            Holder h;
            View rowContainer;
            if (convertView == null) {
                FrameLayout wrapper = new FrameLayout(MainActivity.this);
                wrapper.setPadding(0, dp(4), 0, dp(4));
                LinearLayout cardRow = new LinearLayout(MainActivity.this);
                cardRow.setOrientation(LinearLayout.HORIZONTAL);
                cardRow.setGravity(Gravity.CENTER_VERTICAL);
                cardRow.setPadding(dp(12), dp(11), dp(12), dp(11));
                android.graphics.drawable.GradientDrawable rowBg = new android.graphics.drawable.GradientDrawable(
                        android.graphics.drawable.GradientDrawable.Orientation.TL_BR,
                        darkMode ? new int[]{Color.rgb(22, 28, 42), Color.rgb(15, 20, 31)}
                                 : new int[]{Color.WHITE, Color.rgb(246, 250, 255)});
                rowBg.setCornerRadius(dp(20));
                rowBg.setStroke(dp(1), darkMode ? Color.argb(52, 148, 163, 184) : Color.argb(135, 203, 213, 225));
                cardRow.setBackground(rowBg);
                cardRow.setElevation(dp(2));

                TextView avatar = label("", 17, Color.WHITE, Gravity.CENTER);
                avatar.setTypeface(uiTypeface(true));
                cardRow.addView(avatar, new LinearLayout.LayoutParams(dp(44), dp(44)));

                LinearLayout info = column(0);
                LinearLayout.LayoutParams ip = new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1);
                ip.setMarginStart(dp(12));
                ip.setMarginEnd(dp(10));
                TextView nameView = label("", 15, TEXT, Gravity.START);
                nameView.setTypeface(uiTypeface(true));
                nameView.setMaxLines(1);
                nameView.setEllipsize(TextUtils.TruncateAt.END);
                info.addView(nameView);

                TextView numView = label("", 12, MUTED, Gravity.START);
                numView.setTypeface(uiTypeface(false));
                numView.setTextDirection(View.TEXT_DIRECTION_LTR);
                numView.setMaxLines(1);
                numView.setEllipsize(TextUtils.TruncateAt.END);
                info.addView(numView, matchWithTop(2));
                cardRow.addView(info, ip);

                ImageView callBtn = icon(callIconRes, PRIMARY, 38);
                callBtn.setPadding(dp(9), dp(9), dp(9), dp(9));
                callBtn.setBackground(rounded(
                        Color.argb(darkMode ? 48 : 26, Color.red(PRIMARY), Color.green(PRIMARY), Color.blue(PRIMARY)),
                        19, Color.argb(darkMode ? 95 : 65, Color.red(PRIMARY), Color.green(PRIMARY), Color.blue(PRIMARY)), 1));
                animateButton(callBtn);
                cardRow.addView(callBtn, new LinearLayout.LayoutParams(dp(38), dp(38)));

                wrapper.addView(cardRow, new FrameLayout.LayoutParams(-1, -2));
                h = new Holder();
                h.cardRow = cardRow;
                h.avatar = avatar;
                h.nameView = nameView;
                h.numView = numView;
                h.callBtn = callBtn;
                callBtn.setOnClickListener(v -> {
                    if (h.bound == null) return;
                    showPage(Page.CALLS);
                    if (number != null) number.setText(h.bound.number);
                    placeSystemCall();
                });
                cardRow.setOnClickListener(v -> {
                    if (h.bound == null) return;
                    selectedContactId = h.bound.id;
                    showPage(Page.CONTACTS);
                });
                animateButton(cardRow);
                wrapper.setTag(h);
                rowContainer = wrapper;
            } else {
                rowContainer = convertView;
                h = (Holder) convertView.getTag();
            }
            ContactPhone entry = items.get(position);
            h.bound = entry;
            int accent = contactAvatarColor(entry.name);
            String initial = entry.name.isEmpty() ? "#" : entry.name.substring(0, 1).toUpperCase(java.util.Locale.ROOT);
            h.avatar.setText(initial);
            h.avatar.setTextColor(accent);
            android.graphics.drawable.GradientDrawable avBg = new android.graphics.drawable.GradientDrawable(
                    android.graphics.drawable.GradientDrawable.Orientation.TL_BR,
                    new int[]{
                            Color.argb(darkMode ? 68 : 38, Color.red(accent), Color.green(accent), Color.blue(accent)),
                            Color.argb(darkMode ? 32 : 16, Color.red(accent), Color.green(accent), Color.blue(accent))
                    });
            avBg.setShape(android.graphics.drawable.GradientDrawable.OVAL);
            avBg.setStroke(dp(1), Color.argb(darkMode ? 110 : 75, Color.red(accent), Color.green(accent), Color.blue(accent)));
            h.avatar.setBackground(avBg);
            h.nameView.setText(entry.name);
            h.numView.setText(entry.number);
            if (position > lastAnimatedPos && position < 10 && android.animation.ValueAnimator.areAnimatorsEnabled()) {
                lastAnimatedPos = position;
                rowContainer.setAlpha(0f);
                rowContainer.setTranslationY(dp(10));
                rowContainer.animate().alpha(1f).translationY(0f)
                        .setStartDelay(Math.min(position, 6) * 28L).setDuration(220L).start();
            }
            return rowContainer;
        }
    }

    private final class RecentsListAdapter extends android.widget.BaseAdapter {
        private List<RecentCallRow> items = new ArrayList<>();
        private int lastAnimatedPos = -1;
        private final int callIconRes = getResources().getIdentifier("line_sym_action_call", "drawable", getPackageName());

        void setItems(List<RecentCallRow> next) {
            items = new ArrayList<>(next);
            lastAnimatedPos = -1;
            notifyDataSetChanged();
        }

        @Override public int getCount() { return items.size(); }
        @Override public RecentCallRow getItem(int position) { return items.get(position); }
        @Override public long getItemId(int position) { return position; }

        private final class Holder {
            LinearLayout cardRow;
            TextView avatar, titleView, subView, timeView;
            ImageView callBtn;
            RecentCallRow bound;
        }

        @Override public View getView(int position, View convertView, ViewGroup parent) {
            Holder h;
            View rowContainer;
            if (convertView == null) {
                FrameLayout wrapper = new FrameLayout(MainActivity.this);
                wrapper.setPadding(0, dp(4), 0, dp(4));
                LinearLayout cardRow = new LinearLayout(MainActivity.this);
                cardRow.setOrientation(LinearLayout.HORIZONTAL);
                cardRow.setGravity(Gravity.CENTER_VERTICAL);
                cardRow.setPadding(dp(12), dp(11), dp(12), dp(11));
                android.graphics.drawable.GradientDrawable rowBg = new android.graphics.drawable.GradientDrawable(
                        android.graphics.drawable.GradientDrawable.Orientation.TL_BR,
                        darkMode ? new int[]{Color.rgb(22, 28, 42), Color.rgb(15, 20, 31)}
                                 : new int[]{Color.WHITE, Color.rgb(246, 250, 255)});
                rowBg.setCornerRadius(dp(20));
                rowBg.setStroke(dp(1), darkMode ? Color.argb(52, 148, 163, 184) : Color.argb(135, 203, 213, 225));
                cardRow.setBackground(rowBg);
                cardRow.setElevation(dp(2));

                TextView avatar = label("", 17, PRIMARY, Gravity.CENTER);
                avatar.setTypeface(uiTypeface(true));
                cardRow.addView(avatar, new LinearLayout.LayoutParams(dp(44), dp(44)));

                LinearLayout info = column(0);
                LinearLayout.LayoutParams ip = new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1);
                ip.setMarginStart(dp(12));
                TextView titleView = label("", 15, TEXT, Gravity.START);
                titleView.setTypeface(uiTypeface(true));
                titleView.setMaxLines(1);
                titleView.setEllipsize(TextUtils.TruncateAt.END);
                info.addView(titleView);

                TextView subView = label("", 12, MUTED, Gravity.START);
                subView.setTypeface(uiTypeface(false));
                subView.setMaxLines(1);
                subView.setEllipsize(TextUtils.TruncateAt.END);
                info.addView(subView, matchWithTop(2));
                cardRow.addView(info, ip);

                TextView timeView = label("", 11, MUTED, Gravity.CENTER);
                timeView.setTypeface(Typeface.MONOSPACE, Typeface.BOLD);
                timeView.setTextDirection(View.TEXT_DIRECTION_LTR);
                timeView.setPadding(dp(8), dp(4), dp(8), dp(4));
                timeView.setBackground(rounded(
                        darkMode ? Color.argb(35, 148, 163, 184) : Color.argb(22, 15, 23, 42), 10, 0, 0));
                LinearLayout.LayoutParams timeLp = new LinearLayout.LayoutParams(
                        ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
                timeLp.setMarginStart(dp(6));
                timeLp.setMarginEnd(dp(8));
                cardRow.addView(timeView, timeLp);

                ImageView callBtn = icon(callIconRes, PRIMARY, 36);
                callBtn.setPadding(dp(8), dp(8), dp(8), dp(8));
                callBtn.setBackground(rounded(
                        Color.argb(darkMode ? 48 : 26, Color.red(PRIMARY), Color.green(PRIMARY), Color.blue(PRIMARY)),
                        18, Color.argb(darkMode ? 95 : 65, Color.red(PRIMARY), Color.green(PRIMARY), Color.blue(PRIMARY)), 1));
                animateButton(callBtn);
                cardRow.addView(callBtn, new LinearLayout.LayoutParams(dp(36), dp(36)));

                wrapper.addView(cardRow, new FrameLayout.LayoutParams(-1, -2));
                h = new Holder();
                h.cardRow = cardRow;
                h.avatar = avatar;
                h.titleView = titleView;
                h.subView = subView;
                h.timeView = timeView;
                h.callBtn = callBtn;
                cardRow.setOnClickListener(v -> {
                    if (h.bound == null || h.bound.dial.isEmpty()) return;
                    showPage(Page.CALLS);
                    if (number != null) number.setText(h.bound.dial);
                });
                callBtn.setOnClickListener(v -> {
                    if (h.bound == null || h.bound.dial.isEmpty()) return;
                    showPage(Page.CALLS);
                    if (number != null) number.setText(h.bound.dial);
                    placeSystemCall();
                });
                animateButton(cardRow);
                wrapper.setTag(h);
                rowContainer = wrapper;
            } else {
                rowContainer = convertView;
                h = (Holder) convertView.getTag();
            }
            RecentCallRow entry = items.get(position);
            h.bound = entry;
            h.avatar.setText(entry.initial);
            h.avatar.setTextColor(entry.accent);
            android.graphics.drawable.GradientDrawable avBg = new android.graphics.drawable.GradientDrawable(
                    android.graphics.drawable.GradientDrawable.Orientation.TL_BR,
                    new int[]{
                            Color.argb(darkMode ? 68 : 38, Color.red(entry.accent), Color.green(entry.accent), Color.blue(entry.accent)),
                            Color.argb(darkMode ? 30 : 16, Color.red(entry.accent), Color.green(entry.accent), Color.blue(entry.accent))
                    });
            avBg.setShape(android.graphics.drawable.GradientDrawable.OVAL);
            avBg.setStroke(dp(1), Color.argb(darkMode ? 115 : 75, Color.red(entry.accent), Color.green(entry.accent), Color.blue(entry.accent)));
            h.avatar.setBackground(avBg);
            h.titleView.setText(entry.display);
            h.titleView.setTextColor(entry.missed ? DANGER : TEXT);
            h.subView.setText(entry.subText);
            h.subView.setTextColor(entry.missed ? Color.argb(215, Color.red(DANGER), Color.green(DANGER), Color.blue(DANGER)) : MUTED);
            h.timeView.setText(entry.timeText);
            if (position > lastAnimatedPos && position < 10 && android.animation.ValueAnimator.areAnimatorsEnabled()) {
                lastAnimatedPos = position;
                rowContainer.setAlpha(0f);
                rowContainer.setTranslationY(dp(10));
                rowContainer.animate().alpha(1f).translationY(0f)
                        .setStartDelay(Math.min(position, 6) * 28L).setDuration(220L).start();
            }
            return rowContainer;
        }
    }

    private void renderContactDetails() {
        ContactPhone selected = null;
        for (ContactPhone entry : contactPhones) {
            if (entry.id == selectedContactId) { selected = entry; break; }
        }
        if (selected == null) {
            selectedContactId = -1;
            renderContacts("");
            return;
        }
        int accent = contactAvatarColor(selected.name);
        String initial = selected.name.isEmpty() ? "#" : selected.name.substring(0, 1).toUpperCase(java.util.Locale.ROOT);

        boolean fa = AppLocalization.isPersian();
        HomeVisuals.AuroraAccentBanner heroAurora = new HomeVisuals.AuroraAccentBanner(this, darkMode, accent, BLUE);
        heroAurora.setCornerDp(26f);
        heroAurora.setElevation(dp(5));

        LinearLayout heroCard = new LinearLayout(this);
        heroCard.setOrientation(LinearLayout.VERTICAL);
        heroCard.setGravity(Gravity.CENTER_HORIZONTAL);
        heroCard.setPadding(dp(20), dp(24), dp(20), dp(24));

        TextView bigAvatar = label(initial, 32, Color.WHITE, Gravity.CENTER);
        bigAvatar.setTypeface(uiTypeface(true));
        android.graphics.drawable.GradientDrawable avBg = new android.graphics.drawable.GradientDrawable(
                android.graphics.drawable.GradientDrawable.Orientation.TL_BR,
                new int[]{accent, BLUE});
        avBg.setShape(android.graphics.drawable.GradientDrawable.OVAL);
        avBg.setStroke(dp(2), Color.argb(120, 255, 255, 255));
        bigAvatar.setBackground(avBg);
        bigAvatar.setElevation(dp(4));
        heroCard.addView(bigAvatar, new LinearLayout.LayoutParams(dp(80), dp(80)));

        TextView heading = label(selected.name, 22, TEXT, Gravity.CENTER);
        heading.setTypeface(uiTypeface(true));
        heroCard.addView(heading, matchWithTop(14));

        heroAurora.addView(heroCard, new FrameLayout.LayoutParams(-1, -2));
        contactsRows.addView(heroAurora, matchWithTop(10));
        if (android.animation.ValueAnimator.areAnimatorsEnabled()) {
            heroAurora.setAlpha(0f); heroAurora.setTranslationY(dp(12));
            heroAurora.animate().alpha(1f).translationY(0f).setDuration(280).start();
        }

        java.util.HashSet<String> numbers = new java.util.HashSet<>();
        int rowIdx = 0;
        for (ContactPhone entry : contactPhones) {
            if (entry.id != selectedContactId || !numbers.add(AppLocalization.asciiDigits(entry.number)
                    .replaceAll("[\\s()\\-]", ""))) continue;
            LinearLayout phone = new LinearLayout(this);
            phone.setOrientation(LinearLayout.HORIZONTAL);
            phone.setLayoutDirection(View.LAYOUT_DIRECTION_LTR);
            phone.setGravity(Gravity.CENTER_VERTICAL);
            phone.setPadding(dp(16), dp(12), dp(12), dp(12));
            android.graphics.drawable.GradientDrawable phBg = new android.graphics.drawable.GradientDrawable(
                    android.graphics.drawable.GradientDrawable.Orientation.TL_BR,
                    darkMode ? new int[]{Color.rgb(22, 28, 42), Color.rgb(15, 20, 31)}
                             : new int[]{Color.WHITE, Color.rgb(246, 250, 255)});
            phBg.setCornerRadius(dp(20));
            phBg.setStroke(dp(1), darkMode ? Color.argb(55, 148, 163, 184) : Color.argb(135, 203, 213, 225));
            phone.setBackground(phBg);
            phone.setElevation(dp(2));

            TextView numberLabel = label(entry.number, 16, TEXT, Gravity.LEFT | Gravity.CENTER_VERTICAL);
            numberLabel.setTypeface(Typeface.MONOSPACE, Typeface.BOLD);
            numberLabel.setTextDirection(View.TEXT_DIRECTION_LTR);
            numberLabel.setLayoutDirection(View.LAYOUT_DIRECTION_LTR);
            numberLabel.setSingleLine(true);
            numberLabel.setEllipsize(TextUtils.TruncateAt.END);
            numberLabel.setPadding(0, 0, dp(10), 0);
            phone.addView(numberLabel, new LinearLayout.LayoutParams(0, dp(46), 1));

            TextView copyBtn = label(fa ? "کپی" : "Copy", 12, BLUE, Gravity.CENTER);
            copyBtn.setTypeface(uiTypeface(true));
            copyBtn.setPadding(dp(11), dp(8), dp(11), dp(8));
            copyBtn.setBackground(rounded(
                    Color.argb(darkMode ? 42 : 22, Color.red(BLUE), Color.green(BLUE), Color.blue(BLUE)),
                    14, Color.argb(darkMode ? 90 : 60, Color.red(BLUE), Color.green(BLUE), Color.blue(BLUE)), 1));
            copyBtn.setOnClickListener(v -> {
                ClipboardManager cm = getSystemService(ClipboardManager.class);
                if (cm != null) {
                    cm.setPrimaryClip(android.content.ClipData.newPlainText("Phone", entry.number));
                    toast(fa ? "شماره کپی شد" : "Number copied");
                }
            });
            animateButton(copyBtn);
            phone.addView(copyBtn, new LinearLayout.LayoutParams(-2, -2));

            ImageView dial = icon(getResources().getIdentifier("line_sym_action_call", "drawable", getPackageName()), Color.WHITE, 44);
            dial.setPadding(dp(11), dp(11), dp(11), dp(11));
            android.graphics.drawable.GradientDrawable callGrad = new android.graphics.drawable.GradientDrawable(
                    android.graphics.drawable.GradientDrawable.Orientation.TL_BR,
                    new int[]{Color.rgb(52, 211, 102), Color.rgb(16, 185, 129)});
            callGrad.setShape(android.graphics.drawable.GradientDrawable.OVAL);
            callGrad.setStroke(dp(1), Color.argb(95, 255, 255, 255));
            dial.setBackground(callGrad);
            dial.setElevation(dp(4));
            dial.setContentDescription(AppLocalization.t("Call") + " " + entry.number);
            dial.setOnClickListener(v -> {
                showPage(Page.CALLS);
                if (number != null) number.setText(entry.number);
                placeSystemCall();
            });
            animateButton(dial);
            LinearLayout.LayoutParams dialLp = new LinearLayout.LayoutParams(dp(44), dp(44));
            dialLp.leftMargin = dp(8);
            phone.addView(dial, dialLp);
            contactsRows.addView(phone, matchWithTop(10));
            if (android.animation.ValueAnimator.areAnimatorsEnabled()) {
                phone.setAlpha(0f); phone.setTranslationY(dp(10));
                phone.animate().alpha(1f).translationY(0f)
                        .setStartDelay(70L + rowIdx * 45L).setDuration(240L).start();
            }
            rowIdx++;
        }
    }

    private void updateNavigation() {
        Page activeDockPage = (currentPage == Page.DEBUG) ? Page.SETTINGS : currentPage;
        TextView selectedItem = null;
        for (TextView item : navigationItems) {
            boolean selected = item.getTag() == activeDockPage;
            int color = selected ? Color.rgb(0, 136, 245) : darkMode ? Color.WHITE : Color.BLACK;
            item.setTextColor(color);
            item.setTypeface(uiTypeface(selected));
            android.graphics.drawable.Drawable icon = item.getCompoundDrawables()[1];
            if (icon instanceof DockSymbol) ((DockSymbol) icon).setColor(color);
            item.animate().scaleX(selected ? 1.07f : 1f).scaleY(selected ? 1.07f : 1f).setDuration(240).start();
            if (selected) selectedItem = item;
        }
        if (dockIndicator != null) dockIndicator.setVisibility(selectedItem == null ? View.INVISIBLE : View.VISIBLE);
        if (selectedItem != null && dockIndicator != null) {
            TextView target = selectedItem;
            target.post(() -> {
                if (dockIndicator == null || target.getParent() == null || target.getWidth() == 0) return;
                FrameLayout.LayoutParams params = (FrameLayout.LayoutParams) dockIndicator.getLayoutParams();
                params.width = target.getWidth() - dp(8);
                dockIndicator.setLayoutParams(params);
                float x = target.getLeft() + dp(4);
                if (dockIndicator.getTag() == null) dockIndicator.setX(x);
                else dockIndicator.animate().x(x).setDuration(300)
                        .setInterpolator(new android.view.animation.OvershootInterpolator(0.65f)).start();
                dockIndicator.setTag(target.getTag());
            });
        }
    }

    private View statusPage() {
        boolean fa = AppLocalization.isPersian();
        LinearLayout root = pageRoot();
        root.addView(homeWordmarkHeader());

        // 1. Live Animated Aurora Glass Hero Card
        homeAuroraHero = new HomeVisuals.AuroraHeroContainer(this, darkMode);
        homeAuroraHero.setElevation(dp(6));

        LinearLayout hero = new LinearLayout(this);
        hero.setOrientation(LinearLayout.VERTICAL);
        hero.setGravity(Gravity.CENTER_HORIZONTAL);
        hero.setPadding(dp(14), dp(10), dp(14), dp(13));

        bridgeAnimation = new BridgeAnimationView(this, darkMode);
        bridgeAnimation.setOnClickListener(v -> triggerHeroTelemetryInspect());
        hero.addView(bridgeAnimation, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, dp(128)));

        // Unified Compact Frosted Glass Status & Control Panel (zero redundancy!)
        LinearLayout heroDock = new LinearLayout(this);
        heroDock.setOrientation(LinearLayout.VERTICAL);
        heroDock.setPadding(dp(12), dp(9), dp(12), dp(9));
        heroDock.setBackground(rounded(
                darkMode ? Color.argb(122, 11, 16, 28) : Color.argb(195, 255, 255, 255),
                18,
                darkMode ? Color.argb(56, 148, 163, 184) : Color.argb(135, 203, 213, 225),
                1));

        // Row 1: Live Status Orb + Title (Start) opposite Compact Manage/Connect Pill (End)
        LinearLayout statusActionRow = row();
        statusActionRow.setGravity(Gravity.CENTER_VERTICAL);

        LinearLayout statusCol = column(0);
        LinearLayout statusHead = row();
        statusHead.setGravity(Gravity.CENTER_VERTICAL);

        homeHeroOrb = new HomeVisuals.LiveStatusOrbView(this);
        LinearLayout.LayoutParams heroOrbLp = new LinearLayout.LayoutParams(dp(12), dp(12));
        heroOrbLp.setMarginEnd(dp(6));
        statusHead.addView(homeHeroOrb, heroOrbLp);

        heroStatus = label("", 15, TEXT, Gravity.START | Gravity.CENTER_VERTICAL);
        heroStatus.setTypeface(uiTypeface(true));
        heroStatus.setMaxLines(1);
        heroStatus.setEllipsize(TextUtils.TruncateAt.END);
        statusHead.addView(heroStatus, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1));
        statusCol.addView(statusHead);

        heroHint = label("", 11, MUTED, Gravity.START);
        heroHint.setMaxLines(1);
        heroHint.setEllipsize(TextUtils.TruncateAt.END);
        heroHint.setVisibility(View.GONE);
        statusCol.addView(heroHint, matchWithTop(1));

        LinearLayout.LayoutParams stColLp = new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1);
        stColLp.setMarginEnd(dp(8));
        statusActionRow.addView(statusCol, stColLp);

        homeConnectButton = new HomeVisuals.ShimmerActionButton(this);
        homeConnectButton.setText(AppLocalization.t("Connect To iPhone"));
        homeConnectButton.setTextSize(12);
        homeConnectButton.setTextColor(Color.WHITE);
        homeConnectButton.setTypeface(uiTypeface(true));
        homeConnectButton.setGravity(Gravity.CENTER);
        homeConnectButton.setMaxLines(1);
        homeConnectButton.setEllipsize(TextUtils.TruncateAt.END);
        homeConnectButton.setShowActionBadge(true);
        homeConnectButton.setMinHeight(dp(40));
        homeConnectButton.setPaddingRelative(dp(14), dp(8), dp(34), dp(8));
        homeConnectButton.setElevation(0f);
        homeConnectButton.setOnClickListener(ignored -> openConnectionPage(true));
        animateButton(homeConnectButton);
        statusActionRow.addView(homeConnectButton, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        heroDock.addView(statusActionRow);

        // Subtle divider between Status Row and Live Channel/Quality Strip
        homeTelemetryDivider = new View(this);
        homeTelemetryDivider.setBackgroundColor(darkMode ? Color.argb(44, 148, 163, 184) : Color.argb(95, 203, 213, 225));
        homeTelemetryDivider.setVisibility(View.GONE);
        LinearLayout.LayoutParams tdLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(1));
        tdLp.topMargin = dp(8);
        tdLp.bottomMargin = dp(8);
        heroDock.addView(homeTelemetryDivider, tdLp);

        // Row 2: Merged Channel + Live Signal/Ping Quality Strip (replaces redundant heroTransportBadge!)
        heroTransportBadge = null;
        homeTelemetryRow = row();
        homeTelemetryRow.setGravity(Gravity.CENTER);
        homeTelemetryRow.setVisibility(View.GONE);

        homeBleTelemetryChip = row();
        homeBleTelemetryChip.setGravity(Gravity.CENTER);
        homeBleTelemetryChip.setPadding(dp(10), dp(5), dp(10), dp(5));
        homeBleQualityBars = new HomeVisuals.LinkQualityBarsView(this, darkMode);
        LinearLayout.LayoutParams bleBarsLp = new LinearLayout.LayoutParams(dp(15), dp(11));
        bleBarsLp.setMarginEnd(dp(6));
        homeBleTelemetryChip.addView(homeBleQualityBars, bleBarsLp);
        homeBleTelemetryText = label("", 11, PRIMARY, Gravity.CENTER);
        homeBleTelemetryText.setTypeface(uiTypeface(true));
        homeBleTelemetryText.setSingleLine(true);
        homeBleTelemetryChip.addView(homeBleTelemetryText, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        homeBleTelemetryChip.setVisibility(View.GONE);
        homeBleTelemetryChip.setOnClickListener(v -> triggerHeroTelemetryInspect());
        animateButton(homeBleTelemetryChip);

        homeRemoteTelemetryChip = row();
        homeRemoteTelemetryChip.setGravity(Gravity.CENTER);
        homeRemoteTelemetryChip.setPadding(dp(10), dp(5), dp(10), dp(5));
        homeRemoteQualityBars = new HomeVisuals.LinkQualityBarsView(this, darkMode);
        LinearLayout.LayoutParams remBarsLp = new LinearLayout.LayoutParams(dp(15), dp(11));
        remBarsLp.setMarginEnd(dp(6));
        homeRemoteTelemetryChip.addView(homeRemoteQualityBars, remBarsLp);
        homeRemoteTelemetryText = label("", 11, BLUE, Gravity.CENTER);
        homeRemoteTelemetryText.setTypeface(uiTypeface(true));
        homeRemoteTelemetryText.setSingleLine(true);
        homeRemoteTelemetryChip.addView(homeRemoteTelemetryText, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        homeRemoteTelemetryChip.setVisibility(View.GONE);
        homeRemoteTelemetryChip.setOnClickListener(v -> {
            RemoteRelayClient.get(this).requestLivePingNow();
            triggerHeroTelemetryInspect();
        });
        animateButton(homeRemoteTelemetryChip);

        LinearLayout.LayoutParams bleChipLp = new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1);
        bleChipLp.setMarginEnd(dp(3));
        homeTelemetryRow.addView(homeBleTelemetryChip, bleChipLp);

        LinearLayout.LayoutParams remChipLp = new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1);
        remChipLp.setMarginStart(dp(3));
        homeTelemetryRow.addView(homeRemoteTelemetryChip, remChipLp);

        heroDock.addView(homeTelemetryRow, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));

        hero.addView(heroDock, matchWithTop(6));

        bluetoothHeroButton = primaryButton(AppLocalization.t("Turn on Bluetooth"), DANGER);
        bluetoothHeroButton.setMinHeight(dp(42));
        bluetoothHeroButton.setOnClickListener(v -> requestBluetoothEnable());
        animateButton(bluetoothHeroButton);
        hero.addView(bluetoothHeroButton, matchWithTop(8));

        homeAudioSetupButton = secondaryButton(AppLocalization.t("Audio bridge setup"));
        homeAudioSetupButton.setMinHeight(dp(40));
        homeAudioSetupButton.setTextColor(PRIMARY);
        homeAudioSetupButton.setBackground(rounded(
                darkMode ? Color.argb(44, 16, 185, 129) : Color.argb(26, 13, 148, 136),
                14, Color.argb(darkMode ? 110 : 75, 16, 185, 129), 1));
        homeAudioSetupButton.setOnClickListener(ignored -> DirectSetupDialog.show(this));
        homeAudioSetupButton.setVisibility(pcmBridgeRunning() ? View.GONE : View.VISIBLE);
        animateButton(homeAudioSetupButton);
        hero.addView(homeAudioSetupButton, matchWithTop(8));

        homeAuroraHero.addView(hero, new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        root.addView(homeAuroraHero, matchWithTop(12));

        // 2. Modern Dual SIM Cards with Vector SIM Chips & Signal Bars
        LinearLayout lines = row();
        for (int slot = 0; slot < 2; slot++) {
            int simAccent = slot == 0 ? PRIMARY : BLUE;
            LinearLayout panel = new LinearLayout(this);
            panel.setOrientation(LinearLayout.VERTICAL);
            panel.setPadding(dp(12), dp(11), dp(12), dp(11));
            android.graphics.drawable.GradientDrawable simBg = new android.graphics.drawable.GradientDrawable(
                    android.graphics.drawable.GradientDrawable.Orientation.TL_BR,
                    darkMode ? new int[]{Color.rgb(22, 26, 36), Color.rgb(15, 18, 26)}
                             : new int[]{Color.WHITE, Color.rgb(245, 249, 255)});
            simBg.setCornerRadius(dp(20));
            simBg.setStroke(dp(1), Color.argb(darkMode ? 60 : 90, Color.red(simAccent), Color.green(simAccent), Color.blue(simAccent)));
            panel.setBackground(simBg);
            panel.setElevation(dp(2));

            LinearLayout slotHeader = row();
            slotHeader.setGravity(Gravity.CENTER_VERTICAL);
            HomeVisuals.HomeVectorBadgeView simChip = new HomeVisuals.HomeVectorBadgeView(
                    this, HomeVisuals.HomeVectorBadgeView.ICON_SIM, simAccent, darkMode);
            simChip.setActiveState(true, simAccent);
            slotHeader.addView(simChip, new LinearLayout.LayoutParams(dp(22), dp(22)));

            String title = fa ? (slot == 0 ? "سیم‌کارت ۱" : "سیم‌کارت ۲") : "SIM " + (slot + 1);
            TextView slotBadge = label(title, 10, MUTED, Gravity.START | Gravity.CENTER_VERTICAL);
            slotBadge.setTypeface(uiTypeface(true));
            LinearLayout.LayoutParams sbLp = new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1);
            sbLp.setMarginStart(dp(6));
            slotHeader.addView(slotBadge, sbLp);

            LinearLayout bars = new LinearLayout(this);
            bars.setGravity(Gravity.BOTTOM);
            bars.setLayoutDirection(View.LAYOUT_DIRECTION_LTR);
            for (int i = 0; i < 4; i++) {
                View bar = new View(this);
                simBars[slot][i] = bar;
                LinearLayout.LayoutParams size = new LinearLayout.LayoutParams(dp(4), dp(5 + i * 3));
                size.rightMargin = dp(2);
                bars.addView(bar, size);
            }
            slotHeader.addView(bars);
            panel.addView(slotHeader);

            // Row 1: Operator Name
            simNames[slot] = label("", 14, TEXT, Gravity.START | Gravity.CENTER_VERTICAL);
            simNames[slot].setTypeface(uiTypeface(true));
            simNames[slot].setMaxLines(1);
            simNames[slot].setEllipsize(TextUtils.TruncateAt.END);
            panel.addView(simNames[slot], matchWithTop(6));

            simSignals[slot] = label("", 11, MUTED, Gravity.START);
            simSignals[slot].setVisibility(View.GONE);
            panel.addView(simSignals[slot]);

            // Row 2: Network Type (e.g. LTE) opposite Change Network
            LinearLayout networkRow = row();
            networkRow.setGravity(Gravity.CENTER_VERTICAL);
            networkLabels[slot] = label("", 11, simAccent, Gravity.START | Gravity.CENTER_VERTICAL);
            networkLabels[slot].setTypeface(uiTypeface(true));
            networkLabels[slot].setPadding(dp(8), dp(3), dp(8), dp(3));
            networkLabels[slot].setBackground(rounded(
                    Color.argb(darkMode ? 44 : 24, Color.red(simAccent), Color.green(simAccent), Color.blue(simAccent)), 8, 0, 0));
            networkRow.addView(networkLabels[slot], new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT));

            View spacer = new View(this);
            networkRow.addView(spacer, new LinearLayout.LayoutParams(0, 1, 1));

            final int selectedSlot = slot;
            TextView changeNet = label(fa ? "تغییر شبکه ‹" : "Change ›", 11, BLUE, Gravity.END | Gravity.CENTER_VERTICAL);
            changeNet.setTypeface(uiTypeface(true));
            networkRow.addView(changeNet, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT));
            panel.addView(networkRow, matchWithTop(8));

            panel.setOnClickListener(v -> chooseNetworkType(selectedSlot));
            animateButton(panel);
            lines.addView(panel, slot == 0 ? weightedWithEnd(5) : weightedWithStart(5));
        }
        root.addView(lines, matchWithTop(12));
        refreshSimCards();

        // 3. Live System & Bridge Status Hub (Synced directly with System Health)
        LinearLayout hubHeader = row();
        hubHeader.setGravity(Gravity.CENTER_VERTICAL);
        hubHeader.setPadding(dp(4), dp(2), dp(4), dp(2));
        TextView hubTitle = label(fa ? "وضعیت زنده سرویس‌ها" : "Live System Status", 13, MUTED, Gravity.START);
        hubTitle.setTypeface(uiTypeface(true));
        hubHeader.addView(hubTitle, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1));

        TextView openHealthChip = label(fa ? "سلامت سیستم ‹" : "System Health ›", 12, BLUE, Gravity.END);
        openHealthChip.setTypeface(uiTypeface(true));
        openHealthChip.setPadding(dp(8), dp(4), dp(8), dp(4));
        openHealthChip.setOnClickListener(v -> {
            settingsSection = 5;
            showPage(Page.SETTINGS);
        });
        animateButton(openHealthChip);
        hubHeader.addView(openHealthChip, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        root.addView(hubHeader, matchWithTop(14));

        LinearLayout featuresBox = new LinearLayout(this);
        featuresBox.setOrientation(LinearLayout.VERTICAL);
        featuresBox.setPadding(dp(14), dp(8), dp(14), dp(8));
        android.graphics.drawable.GradientDrawable hubBg = new android.graphics.drawable.GradientDrawable(
                android.graphics.drawable.GradientDrawable.Orientation.TL_BR,
                darkMode ? new int[]{Color.rgb(20, 24, 34), Color.rgb(14, 17, 25)}
                         : new int[]{Color.WHITE, Color.rgb(246, 250, 255)});
        hubBg.setCornerRadius(dp(22));
        hubBg.setStroke(dp(1), BORDER);
        featuresBox.setBackground(hubBg);
        featuresBox.setElevation(dp(2));

        callsFeatureRow = modernHomeServiceRow(featuresBox,
                fa ? "تماس" : "Calls",
                fa ? "انتقال تماس دوطرفه با آیفون" : "Two-way call forwarding",
                HomeVisuals.HomeVectorBadgeView.ICON_CALL, PRIMARY, true, null);
        callsFeatureStatus = callsFeatureRow.state;

        messagesFeatureRow = modernHomeServiceRow(featuresBox,
                fa ? "پیامک" : "Messages",
                fa ? "دریافت و ارسال پیامک روی آیفون" : "Live SMS sync & reply",
                HomeVisuals.HomeVectorBadgeView.ICON_SMS, BLUE, true, null);
        messagesFeatureStatus = messagesFeatureRow.state;

        audioFeatureRow = modernHomeServiceRow(featuresBox,
                fa ? "پل صوتی تماس" : "Call Audio Bridge",
                fa ? "همگام با سلامت سیستم" : "Synced with System Health",
                HomeVisuals.HomeVectorBadgeView.ICON_AUDIO_BRIDGE, CYAN, true,
                v -> {
                    if (pcmBridgeRunning()) {
                        settingsSection = 5;
                        showPage(Page.SETTINGS);
                    } else {
                        DirectSetupDialog.show(this);
                    }
                });
        audioFeatureStatus = audioFeatureRow.state;

        privilegeFeatureRow = modernHomeServiceRow(featuresBox,
                fa ? "دسترسی سیستمی" : "System Access",
                fa ? "کانال دسترسی مستقیم (ADB)" : "Direct privilege channel (ADB)",
                HomeVisuals.HomeVectorBadgeView.ICON_SYSTEM_ACCESS, Color.rgb(139, 92, 246), false,
                v -> {
                    if (privilegeReady()) {
                        settingsSection = 5;
                        showPage(Page.SETTINGS);
                    } else {
                        DirectSetupDialog.show(this);
                    }
                });
        privilegeFeatureStatus = privilegeFeatureRow.state;

        root.addView(featuresBox, matchWithTop(6));
        renderConnectionState();

        // Smooth staggered entrance animations
        if (android.animation.ValueAnimator.areAnimatorsEnabled()) {
            View[] animatedBlocks = {homeAuroraHero, lines, featuresBox};
            for (int i = 0; i < animatedBlocks.length; i++) {
                View block = animatedBlocks[i];
                block.setTranslationY(dp(14));
                block.setAlpha(0f);
                block.animate()
                        .alpha(1f)
                        .translationY(0f)
                        .setStartDelay(i * 70L)
                        .setDuration(320L)
                        .setInterpolator(new android.view.animation.DecelerateInterpolator(1.8f))
                        .start();
            }
        }

        status = label("", 12, MUTED, Gravity.START);
        status.setVisibility(View.GONE);
        root.addView(status);
        return scroll(root);
    }

    private HomeServiceRow modernHomeServiceRow(
            LinearLayout container, String title, String subtitle,
            int vectorKind, int accent, boolean withDivider, View.OnClickListener onClick) {
        LinearLayout entry = row();
        entry.setGravity(Gravity.CENTER_VERTICAL);
        entry.setPadding(dp(2), dp(10), dp(2), dp(10));

        HomeVisuals.HomeVectorBadgeView iconView = new HomeVisuals.HomeVectorBadgeView(this, vectorKind, accent, darkMode);
        entry.addView(iconView, new LinearLayout.LayoutParams(dp(40), dp(40)));

        LinearLayout textCol = column(0);
        TextView heading = label(title, 14, TEXT, Gravity.START | Gravity.CENTER_VERTICAL);
        heading.setTypeface(uiTypeface(true));
        textCol.addView(heading);
        TextView sub = label(subtitle, 11, MUTED, Gravity.START | Gravity.CENTER_VERTICAL);
        textCol.addView(sub, matchWithTop(1));
        LinearLayout.LayoutParams tp = new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1);
        tp.setMarginStart(dp(12));
        tp.setMarginEnd(dp(8));
        entry.addView(textCol, tp);

        LinearLayout pill = row();
        pill.setGravity(Gravity.CENTER_VERTICAL);
        pill.setPadding(dp(9), dp(5), dp(10), dp(5));

        HomeVisuals.LiveStatusOrbView orb = new HomeVisuals.LiveStatusOrbView(this);
        LinearLayout.LayoutParams orbLp = new LinearLayout.LayoutParams(dp(14), dp(14));
        orbLp.setMarginEnd(dp(5));
        pill.addView(orb, orbLp);

        TextView state = label("", 12, DANGER, Gravity.CENTER);
        state.setTypeface(uiTypeface(true));
        pill.addView(state, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        entry.addView(pill, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT));

        if (onClick != null) {
            entry.setOnClickListener(onClick);
            animateButton(entry);
        }
        container.addView(entry, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        if (withDivider) {
            View div = new View(this);
            div.setBackgroundColor(BORDER);
            LinearLayout.LayoutParams dpDiv = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(1));
            dpDiv.setMarginStart(dp(52));
            container.addView(div, dpDiv);
        }
        return new HomeServiceRow(entry, iconView, orb, pill, state, accent);
    }

    private String qualityWord(int level) {
        boolean fa = AppLocalization.isPersian();
        if (level >= 4) return fa ? "عالی" : "Excellent";
        if (level == 3) return fa ? "خوب" : "Good";
        if (level == 2) return fa ? "متوسط" : "Fair";
        return fa ? "ضعیف" : "Weak";
    }

    private int qualityColor(int level) {
        if (level >= 3) return PRIMARY;
        if (level == 2) return WARNING;
        return DANGER;
    }

    private void triggerHeroTelemetryInspect() {
        boolean fa = AppLocalization.isPersian();
        boolean ble = com.itamas.voble.VoBLEGatewayService.isAuthenticated();
        RemoteRelayClient relay = RemoteRelayClient.get(this);
        boolean remoteConn = relay.isEnabled() && relay.isConnected();
        if (remoteConn) relay.requestLivePingNow();
        if (!ble && !remoteConn) return;
        StringBuilder sb = new StringBuilder();
        if (ble) {
            com.itamas.voble.VoBLEGatewayService.LiveLinkTelemetry t =
                    com.itamas.voble.VoBLEGatewayService.liveLinkTelemetry();
            sb.append(fa ? "بلوتوث: " : "Bluetooth: ");
            if (t.latencyMs() > 0) sb.append(t.latencyMs()).append(" ms · ");
            sb.append(qualityWord(t.qualityLevel())).append(" (MTU ").append(t.mtu()).append(")");
        }
        if (remoteConn) {
            if (sb.length() > 0) sb.append("  |  ");
            int p = relay.lastPingMs();
            sb.append(fa ? "ریموت: " : "Remote: ");
            if (p > 0) sb.append(p).append(" ms");
            else sb.append(fa ? "در حال سنجش…" : "Measuring…");
            String route = relay.activeRouteLabel();
            if (route != null && !route.isEmpty()) sb.append(" · ").append(route);
        }
        toast(sb.toString());
        handler.postDelayed(this::renderConnectionState, 450L);
    }

    private void renderHeroTelemetry(boolean ble, boolean wlan, boolean remoteOnline, boolean remoteServerUp, RemoteRelayClient relay) {
        if (homeTelemetryRow == null) return;
        boolean fa = AppLocalization.isPersian();
        boolean showLocal = ble || wlan;
        boolean showRemote = remoteOnline || remoteServerUp;
        if (!showLocal && !showRemote) {
            homeTelemetryRow.setVisibility(View.GONE);
            if (homeTelemetryDivider != null) homeTelemetryDivider.setVisibility(View.GONE);
            return;
        }
        homeTelemetryRow.setVisibility(View.VISIBLE);
        if (homeTelemetryDivider != null) homeTelemetryDivider.setVisibility(View.VISIBLE);
        boolean dual = showLocal && showRemote;

        if (homeBleTelemetryChip != null) {
            if (showLocal) {
                int lvl;
                int clr;
                String text;
                if (ble) {
                    com.itamas.voble.VoBLEGatewayService.LiveLinkTelemetry t =
                            com.itamas.voble.VoBLEGatewayService.liveLinkTelemetry();
                    lvl = Math.max(1, t.qualityLevel());
                    clr = qualityColor(lvl);
                    if (dual) {
                        text = t.latencyMs() > 0
                                ? ((fa ? "بلوتوث · " : "BT · ") + t.latencyMs() + "ms")
                                : ((fa ? "بلوتوث · " : "BT · ") + qualityWord(lvl));
                    } else {
                        text = t.latencyMs() > 0
                                ? ((fa ? "بلوتوث (VoBLE) · " : "Bluetooth (VoBLE) · ") + t.latencyMs() + " ms · " + qualityWord(lvl))
                                : ((fa ? "بلوتوث (VoBLE) · " : "Bluetooth (VoBLE) · ") + qualityWord(lvl));
                    }
                } else {
                    lvl = 4;
                    clr = CYAN;
                    text = fa ? "Wi-Fi محلی · عالی" : "Local Wi-Fi · Excellent";
                }
                if (homeBleQualityBars != null) homeBleQualityBars.setQuality(lvl, clr);
                if (homeBleTelemetryText != null) {
                    homeBleTelemetryText.setText(text);
                    homeBleTelemetryText.setTextColor(clr);
                }
                homeBleTelemetryChip.setBackground(rounded(
                        Color.argb(darkMode ? 38 : 20, Color.red(clr), Color.green(clr), Color.blue(clr)),
                        12,
                        Color.argb(darkMode ? 90 : 60, Color.red(clr), Color.green(clr), Color.blue(clr)),
                        1));
                homeBleTelemetryChip.setVisibility(View.VISIBLE);
            } else {
                homeBleTelemetryChip.setVisibility(View.GONE);
            }
        }

        if (homeRemoteTelemetryChip != null) {
            if (showRemote) {
                int pingMs = relay.lastPingMs();
                int lvl = Math.max(1, relay.pingQualityLevel());
                int clr = remoteServerUp ? WARNING : (pingMs > 0 ? qualityColor(lvl) : BLUE);
                if (homeRemoteQualityBars != null) homeRemoteQualityBars.setQuality(lvl, clr);
                String text;
                if (remoteServerUp) {
                    text = pingMs > 0
                            ? ((fa ? "سرور ریموت آماده · " : "Relay ready · ") + pingMs + " ms")
                            : (fa ? "سرور ریموت آماده" : "Relay ready");
                } else if (dual) {
                    text = pingMs > 0
                            ? ((fa ? "ریموت · " : "Remote · ") + pingMs + "ms")
                            : (fa ? "ریموت · آنلاین" : "Remote · Live");
                } else {
                    text = pingMs > 0
                            ? ((fa ? "سرور ریموت · " : "Remote Server · ") + pingMs + " ms · " + qualityWord(lvl))
                            : (fa ? "سرور ریموت · آنلاین" : "Remote Server · Online");
                }
                if (homeRemoteTelemetryText != null) {
                    homeRemoteTelemetryText.setText(text);
                    homeRemoteTelemetryText.setTextColor(clr);
                }
                homeRemoteTelemetryChip.setBackground(rounded(
                        Color.argb(darkMode ? 38 : 20, Color.red(clr), Color.green(clr), Color.blue(clr)),
                        12,
                        Color.argb(darkMode ? 90 : 60, Color.red(clr), Color.green(clr), Color.blue(clr)),
                        1));
                homeRemoteTelemetryChip.setVisibility(View.VISIBLE);
            } else {
                homeRemoteTelemetryChip.setVisibility(View.GONE);
            }
        }
    }

    private String unifiedHealthLabel(boolean running) {
        boolean fa = AppLocalization.isPersian();
        return running ? (fa ? "در حال اجرا" : "Running") : (fa ? "قطع" : "Disconnected");
    }

    private void renderHomeServiceRow(HomeServiceRow row, boolean active) {
        if (row == null) return;
        int pillAccent = active ? PRIMARY : DANGER;
        row.state.setText(unifiedHealthLabel(active));
        row.state.setTextColor(pillAccent);
        row.orb.setState(active, pillAccent);
        row.icon.setActiveState(active, active ? row.baseAccent : MUTED);
        row.pill.setBackground(rounded(
                Color.argb(darkMode ? 42 : 24, Color.red(pillAccent), Color.green(pillAccent), Color.blue(pillAccent)),
                14,
                Color.argb(darkMode ? 95 : 65, Color.red(pillAccent), Color.green(pillAccent), Color.blue(pillAccent)),
                1));
    }

    private final TextView[] simNames = new TextView[2], simSignals = new TextView[2];
    private final View[][] simBars = new View[2][4];
    private long simReadTime;
    private final int[] lastSimSubscription = {-1, -1};
    private final int[] lastSimLevel = {-1, -1};

    private void refreshSimCards() {
        simReadTime = android.os.SystemClock.elapsedRealtime();
        boolean fa = AppLocalization.isPersian();
        android.telephony.SubscriptionManager subs = getSystemService(android.telephony.SubscriptionManager.class);
        android.telephony.TelephonyManager phones = getSystemService(android.telephony.TelephonyManager.class);
        for (int slot = 0; slot < 2; slot++) {
            String name = fa ? "نامشخص" : "Unavailable";
            String signal = "—";
            int level = -1;
            try {
                if (subs != null && checkSelfPermission(Manifest.permission.READ_PHONE_STATE) == PackageManager.PERMISSION_GRANTED) {
                    android.telephony.SubscriptionInfo info = subs.getActiveSubscriptionInfoForSimSlotIndex(slot);
                    if (info == null) {
                        stopNetworkDisplay(slot, phones);
                        lastSimSubscription[slot] = -1;
                        lastSimLevel[slot] = -1;
                        name = fa ? "بدون خط فعال" : "No active line";
                        signal = "—";
                    } else {
                        CharSequence carrier = info.getCarrierName();
                        if (TextUtils.isEmpty(carrier)) carrier = info.getDisplayName();
                        if (!TextUtils.isEmpty(carrier)) name = carrier.toString();
                        android.telephony.SignalStrength strength = phones == null ? null :
                                phones.createForSubscriptionId(info.getSubscriptionId()).getSignalStrength();
                        observeNetworkDisplay(slot, info.getSubscriptionId(), phones);
                        if (info.getSubscriptionId() != lastSimSubscription[slot]) {
                            lastSimSubscription[slot] = info.getSubscriptionId();
                            lastSimLevel[slot] = -1;
                        }
                        if (strength != null) lastSimLevel[slot] = strength.getLevel();
                        level = lastSimLevel[slot];
                        if (level >= 0) signal = fa ? String.valueOf((char) ('۰' + level)) + " از ۴" : level + " / 4";
                    }
                } else if (subs != null) {
                    signal = fa ? "مجوز تلفن لازم است" : "Phone access needed";
                }
            } catch (RuntimeException unavailable) {
                // Some devices restrict per-line readings.
            }
            simNames[slot].setText(name);
            simSignals[slot].setText(signal);
            if (networkLabels[slot] != null) {
                String technology = "—";
                try {
                    if (phones != null && lastSimSubscription[slot] >= 0) {
                        int subId = lastSimSubscription[slot];
                        android.telephony.TelephonyManager scopedPhones = phones.createForSubscriptionId(subId);
                        // Prefer the user's Preferred Network Mode setting from Android Settings (5G / LTE / 3G / 2G)
                        String fromSettings = readLocalPreferredNetworkMode(subId, slot, scopedPhones);
                        if (!fromSettings.isEmpty()) {
                            technology = fromSettings;
                        } else {
                            int type = scopedPhones.getDataNetworkType();
                            technology = switch (type) {
                                case android.telephony.TelephonyManager.NETWORK_TYPE_NR -> "5G";
                                case android.telephony.TelephonyManager.NETWORK_TYPE_LTE -> "LTE";
                                case android.telephony.TelephonyManager.NETWORK_TYPE_UMTS,
                                        android.telephony.TelephonyManager.NETWORK_TYPE_HSPA,
                                        android.telephony.TelephonyManager.NETWORK_TYPE_HSPAP,
                                        android.telephony.TelephonyManager.NETWORK_TYPE_HSDPA,
                                        android.telephony.TelephonyManager.NETWORK_TYPE_HSUPA,
                                        android.telephony.TelephonyManager.NETWORK_TYPE_EVDO_0,
                                        android.telephony.TelephonyManager.NETWORK_TYPE_EVDO_A,
                                        android.telephony.TelephonyManager.NETWORK_TYPE_EVDO_B -> "3G";
                                default -> "—";
                            };
                            boolean nrDisplayOverride = networkOverrides[slot] == android.telephony.TelephonyDisplayInfo.OVERRIDE_NETWORK_TYPE_NR_NSA
                                    || networkOverrides[slot] == android.telephony.TelephonyDisplayInfo.OVERRIDE_NETWORK_TYPE_NR_ADVANCED;
                            if (networkDisplayTypes[slot] == android.telephony.TelephonyManager.NETWORK_TYPE_NR
                                    || nrDisplayOverride)
                                technology = "5G";
                        }
                    }
                } catch (RuntimeException unavailable) { /* Network type may be restricted by the device. */ }
                networkLabels[slot].setText(technology);
            }
            for (int i = 0; i < 4; i++)
                simBars[slot][i].setBackground(rounded(i < level ? PRIMARY : BORDER, 2, 0, 0));
        }
        refreshPreferredNetworkModesAsync(false);
    }

    private static String mapPreferredNetworkModeInt(int mode) {
        if (mode < 0) return "";
        if (mode >= 23 && mode <= 33) return "5G";
        return switch (mode) {
            case 8, 9, 10, 11, 12, 15, 17, 19, 20, 22 -> "LTE";
            case 0, 2, 3, 4, 5, 6, 7, 13, 14, 16, 18, 21 -> "3G";
            case 1 -> "2G";
            default -> "";
        };
    }

    private String readLocalPreferredNetworkMode(int subId, int slot, android.telephony.TelephonyManager scopedPhones) {
        // 1. Live mode from privileged bridge (exact Android Settings preferred network)
        String fromBridge = settingsPreferredModes.get(subId);
        if (fromBridge != null && !fromBridge.isEmpty()) return fromBridge;

        // 2. Recent mode changed from iPhone
        String fromSimJson = SimSlotJson.preferredMode(subId);
        if (fromSimJson != null && !fromSimJson.isEmpty()) return fromSimJson;

        // 3. Direct Android 12+ TelephonyManager allowed network types (if permitted)
        if (Build.VERSION.SDK_INT >= 31 && scopedPhones != null) {
            try {
                long mask = scopedPhones.getAllowedNetworkTypesForReason(
                        android.telephony.TelephonyManager.ALLOWED_NETWORK_TYPES_REASON_USER);
                if (mask > 0) {
                    if ((mask & android.telephony.TelephonyManager.NETWORK_TYPE_BITMASK_NR) != 0) return "5G";
                    if ((mask & (android.telephony.TelephonyManager.NETWORK_TYPE_BITMASK_LTE
                            | android.telephony.TelephonyManager.NETWORK_TYPE_BITMASK_LTE_CA)) != 0) return "LTE";
                    if ((mask & (android.telephony.TelephonyManager.NETWORK_TYPE_BITMASK_UMTS
                            | android.telephony.TelephonyManager.NETWORK_TYPE_BITMASK_HSDPA
                            | android.telephony.TelephonyManager.NETWORK_TYPE_BITMASK_HSUPA
                            | android.telephony.TelephonyManager.NETWORK_TYPE_BITMASK_HSPA
                            | android.telephony.TelephonyManager.NETWORK_TYPE_BITMASK_HSPAP)) != 0) return "3G";
                    if ((mask & (android.telephony.TelephonyManager.NETWORK_TYPE_BITMASK_GSM
                            | android.telephony.TelephonyManager.NETWORK_TYPE_BITMASK_GPRS
                            | android.telephony.TelephonyManager.NETWORK_TYPE_BITMASK_EDGE)) != 0) return "2G";
                }
            } catch (Throwable ignored) { }
        }

        // 4. Settings.Global preferred_network_mode<subId> or comma-separated preferred_network_mode
        try {
            int val = Settings.Global.getInt(getContentResolver(), "preferred_network_mode" + subId, -1);
            String mapped = mapPreferredNetworkModeInt(val);
            if (!mapped.isEmpty()) return mapped;
        } catch (Throwable ignored) { }
        try {
            String raw = Settings.Global.getString(getContentResolver(), "preferred_network_mode");
            if (raw != null && !raw.isEmpty()) {
                String[] parts = raw.split(",");
                String token = (slot >= 0 && slot < parts.length) ? parts[slot].trim() : parts[0].trim();
                String mapped = mapPreferredNetworkModeInt(Integer.parseInt(token));
                if (!mapped.isEmpty()) return mapped;
            }
        } catch (Throwable ignored) { }
        return "";
    }

    private void refreshPreferredNetworkModesAsync(boolean force) {
        long now = android.os.SystemClock.elapsedRealtime();
        if (!force && (now - lastPreferredModeFetchMs) < 3_500L) return;
        lastPreferredModeFetchMs = now;
        dataLoader.execute(() -> {
            try {
                String raw = ItamasBridgeManager.preferredNetworks(this);
                if (raw == null || !raw.startsWith("{")) return;
                JSONObject obj = new JSONObject(raw);
                boolean changed = false;
                java.util.Iterator<String> keys = obj.keys();
                while (keys.hasNext()) {
                    String k = keys.next();
                    try {
                        int sub = Integer.parseInt(k);
                        String val = obj.optString(k, "").trim();
                        if (!val.isEmpty() && !val.equals(settingsPreferredModes.get(sub))) {
                            settingsPreferredModes.put(sub, val);
                            changed = true;
                        }
                    } catch (NumberFormatException ignored) { }
                }
                if (changed) {
                    handler.post(() -> {
                        if (!isFinishing() && currentPage == Page.STATUS) {
                            for (int slot = 0; slot < 2; slot++) {
                                if (networkLabels[slot] != null && lastSimSubscription[slot] >= 0) {
                                    String v = settingsPreferredModes.get(lastSimSubscription[slot]);
                                    if (v != null && !v.isEmpty()) networkLabels[slot].setText(v);
                                }
                            }
                        }
                    });
                }
            } catch (Throwable ignored) { }
        });
    }

    private final class NetworkDisplayCallback extends android.telephony.TelephonyCallback
            implements android.telephony.TelephonyCallback.DisplayInfoListener {
        private final int slot;
        NetworkDisplayCallback(int slot) { this.slot = slot; }
        @Override public void onDisplayInfoChanged(android.telephony.TelephonyDisplayInfo info) {
            updateNetworkDisplay(slot, info);
        }
    }

    @SuppressWarnings("deprecation")
    private final class LegacyNetworkDisplayCallback extends android.telephony.PhoneStateListener {
        private final int slot;
        LegacyNetworkDisplayCallback(int slot) { this.slot = slot; }
        @Override public void onDisplayInfoChanged(android.telephony.TelephonyDisplayInfo info) {
            updateNetworkDisplay(slot, info);
        }
    }

    private void updateNetworkDisplay(int slot, android.telephony.TelephonyDisplayInfo info) {
        networkOverrides[slot] = info.getOverrideNetworkType();
        networkDisplayTypes[slot] = info.getNetworkType();
        if (simNames[slot] != null && simNames[slot].isAttachedToWindow()) refreshSimCards();
    }

    private void observeNetworkDisplay(int slot, int subId, android.telephony.TelephonyManager phones) {
        if (Build.VERSION.SDK_INT < 30 || phones == null
                || networkCallbackSubscriptions[slot] == subId) return;
        stopNetworkDisplay(slot, phones);
        try {
            android.telephony.TelephonyManager scopedPhones = phones.createForSubscriptionId(subId);
            if (Build.VERSION.SDK_INT >= 31) {
                NetworkDisplayCallback callback = new NetworkDisplayCallback(slot);
                scopedPhones.registerTelephonyCallback(getMainExecutor(), callback);
                networkCallbacks[slot] = callback;
            } else {
                LegacyNetworkDisplayCallback callback = new LegacyNetworkDisplayCallback(slot);
                scopedPhones.listen(callback, android.telephony.PhoneStateListener.LISTEN_DISPLAY_INFO_CHANGED);
                networkCallbacks[slot] = callback;
            }
            networkDisplayManagers[slot] = scopedPhones;
            networkCallbackSubscriptions[slot] = subId;
        } catch (RuntimeException denied) {
            networkOverrides[slot] = 0;
        }
    }

    private void stopNetworkDisplay(int slot, android.telephony.TelephonyManager phones) {
        Object callback = networkCallbacks[slot];
        android.telephony.TelephonyManager observed = networkDisplayManagers[slot] != null
                ? networkDisplayManagers[slot] : phones;
        if (callback != null && observed != null) {
            try {
                if (Build.VERSION.SDK_INT >= 31 && callback instanceof android.telephony.TelephonyCallback telephonyCallback)
                    observed.unregisterTelephonyCallback(telephonyCallback);
                else if (Build.VERSION.SDK_INT >= 30 && callback instanceof android.telephony.PhoneStateListener legacyCallback)
                    observed.listen(legacyCallback, android.telephony.PhoneStateListener.LISTEN_NONE);
            } catch (RuntimeException ignored) { /* The subscription may have disappeared. */ }
        }
        networkCallbacks[slot] = null;
        networkDisplayManagers[slot] = null;
        networkCallbackSubscriptions[slot] = -1;
        networkOverrides[slot] = 0;
        networkDisplayTypes[slot] = 0;
    }

    private void chooseNetworkType(int slot) {
        boolean fa = AppLocalization.isPersian();
        if (slot < 0 || slot >= lastSimSubscription.length || lastSimSubscription[slot] < 0) {
            toast(fa ? "برای این کارت سیم‌کارت فعالی پیدا نشد" : "No active SIM in this slot");
            return;
        }
        // Android reserves radio-mode changes for carrier/system privileged apps.
        // Open the system's network selection screen directly, without ADB pairing.
        Intent network = new Intent(Settings.ACTION_DATA_ROAMING_SETTINGS);
        network.putExtra(Settings.EXTRA_SUB_ID, lastSimSubscription[slot]);
        try {
            startActivity(network);
        } catch (RuntimeException unavailable) {
            try { startActivity(new Intent(Settings.ACTION_WIRELESS_SETTINGS)); }
            catch (RuntimeException error) {
                toast(fa ? "تنظیمات شبکه در این دستگاه در دسترس نیست" : "Network settings unavailable on this device");
            }
        }
    }

    private boolean bluetoothEnabled() {
        try {
            BluetoothManager manager = getSystemService(BluetoothManager.class);
            BluetoothAdapter adapter = manager == null ? null : manager.getAdapter();
            return adapter != null && (Build.VERSION.SDK_INT < 31
                    || checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) == PackageManager.PERMISSION_GRANTED)
                    && adapter.isEnabled();
        } catch (SecurityException denied) { return false; }
    }

    private void requestBluetoothEnable() {
        if (Build.VERSION.SDK_INT >= 31 && !hasVoBLEPermissions()) {
            requestPermissions(new String[]{Manifest.permission.BLUETOOTH_CONNECT,
                    Manifest.permission.BLUETOOTH_ADVERTISE}, BLUETOOTH_PERMISSION_REQUEST);
            return;
        }
        try { startActivityForResult(new Intent(BluetoothAdapter.ACTION_REQUEST_ENABLE), BLUETOOTH_ENABLE_REQUEST); }
        catch (RuntimeException error) { toast(AppLocalization.t("Bluetooth is unavailable")); }
    }

    private void systemHealthSection(LinearLayout root) {
        boolean fa = AppLocalization.isPersian();
        boolean pcmRunning = pcmBridgeRunning();
        boolean channelOk = pushConfigured || com.itamas.voble.VoBLEGatewayService.isAuthenticated();
        boolean privOk = privilegeReady();
        boolean allHealthy = agentOnline && pcmRunning && channelOk && privOk;
        int okCount = (agentOnline ? 1 : 0) + (pcmRunning ? 1 : 0) + (channelOk ? 1 : 0) + (privOk ? 1 : 0);

        // Live Aurora System Health Hero Banner
        int hAccent1 = allHealthy ? Color.rgb(16, 185, 129) : Color.rgb(245, 158, 11);
        int hAccent2 = allHealthy ? Color.rgb(6, 182, 212) : Color.rgb(234, 88, 12);
        HomeVisuals.AuroraAccentBanner healthBanner = new HomeVisuals.AuroraAccentBanner(
                this, darkMode, hAccent1, hAccent2);
        healthBanner.setCornerDp(24f);
        healthBanner.setElevation(dp(4));

        LinearLayout hbBody = row();
        hbBody.setGravity(Gravity.CENTER_VERTICAL);
        hbBody.setPadding(dp(15), dp(15), dp(15), dp(15));
        hbBody.addView(new SettingsCategoryIcon(this, 5, hAccent1),
                new LinearLayout.LayoutParams(dp(48), dp(48)));

        LinearLayout hbCopy = column(0);
        TextView hbTitle = label(allHealthy
                ? (fa ? "تمام سرویس‌ها در حال اجرا هستند" : "All Services Running")
                : (fa ? ("وضعیت سلامت سیستم (" + AppLocalization.localizedDigits(okCount + "/4") + ")")
                      : ("System Health (" + okCount + "/4 Active)")), 15, TEXT, Gravity.START);
        hbTitle.setTypeface(uiTypeface(true));
        hbCopy.addView(hbTitle);
        hbCopy.addView(label(allHealthy
                ? (fa ? "تماس صوتی، کانال ارتباطی و دسترسی سیستمی آماده است." : "Voice bridge, radio channel, and ADB access are ready.")
                : (fa ? "بخش‌های قطع‌شده را بررسی یا پل صوتی را راه‌اندازی کنید." : "Review disconnected items or launch Audio Bridge setup."),
                12, MUTED, Gravity.START), matchWithTop(2));
        LinearLayout.LayoutParams hbLp = weighted();
        hbLp.setMarginStart(dp(12));
        hbBody.addView(hbCopy, hbLp);
        healthBanner.addView(hbBody, new FrameLayout.LayoutParams(-1, -2));
        root.addView(healthBanner, matchWithTop(10));

        LinearLayout container = card(SURFACE, 22);
        container.setOrientation(LinearLayout.VERTICAL);
        container.setPadding(dp(14), dp(8), dp(14), dp(8));

        agentHealthTile = healthRowTile(
                fa ? "سرویس برنامه" : "App Service",
                unifiedHealthLabel(agentOnline),
                getResources().getIdentifier("line_sym_action_call", "drawable", getPackageName()),
                agentOnline, true);
        container.addView(agentHealthTile.view);

        pcmHealthTile = healthRowTile(
                fa ? "پل صوتی تماس" : "Call Audio Bridge",
                unifiedHealthLabel(pcmRunning),
                getResources().getIdentifier("line_ic_btn_speak_now", "drawable", getPackageName()),
                pcmRunning, true);
        container.addView(pcmHealthTile.view);

        pushHealthTile = healthRowTile(
                fa ? "کانال بلوتوث / اعلان" : "Bluetooth / Push Channel",
                unifiedHealthLabel(channelOk),
                android.R.drawable.stat_sys_data_bluetooth,
                channelOk, true);
        container.addView(pushHealthTile.view);

        privilegeHealthTile = healthRowTile(
                fa ? "دسترسی سیستمی (ADB)" : "System Privilege (ADB)",
                unifiedHealthLabel(privOk),
                android.R.drawable.ic_lock_idle_lock,
                privOk, false);
        container.addView(privilegeHealthTile.view);

        root.addView(container, matchWithTop(12));

        // Balanced 2-button quick action row
        LinearLayout healthActions = row();
        TextView refreshHealthBtn = tintedButton(fa ? "↻ بروزرسانی وضعیت" : "↻ Refresh Status", BLUE);
        refreshHealthBtn.setOnClickListener(v -> {
            ItamasBridgeManager.get(this).refreshBridgeStatus();
            refreshAgent(false);
            toast(fa ? "وضعیت سرویس‌ها بررسی شد" : "Service status refreshed");
            showPage(Page.SETTINGS);
        });
        healthActions.addView(refreshHealthBtn, pcmRunning ? weighted() : weightedWithEnd(5));
        if (!pcmRunning) {
            TextView setupAudioBtn = tintedButton(fa ? "راه‌اندازی پل صوتی" : "Setup Audio Bridge", PRIMARY);
            setupAudioBtn.setOnClickListener(v -> DirectSetupDialog.show(this));
            healthActions.addView(setupAudioBtn, weightedWithStart(5));
        }
        root.addView(healthActions, matchWithTop(12));
    }

    private void styleHealthTileState(HealthTile tile, boolean ok) {
        if (tile == null) return;
        int accent = ok ? PRIMARY : DANGER;
        tile.state.setText(unifiedHealthLabel(ok));
        tile.state.setTextColor(accent);
        tile.state.setPadding(dp(10), dp(4), dp(10), dp(4));
        tile.state.setBackground(rounded(
                Color.argb(darkMode ? 42 : 24, Color.red(accent), Color.green(accent), Color.blue(accent)),
                12,
                Color.argb(darkMode ? 90 : 60, Color.red(accent), Color.green(accent), Color.blue(accent)),
                1));
        tile.icon.setImageTintList(ColorStateList.valueOf(accent));
        tile.icon.setBackground(rounded(
                Color.argb(darkMode ? 45 : 26, Color.red(accent), Color.green(accent), Color.blue(accent)), 11, 0, 0));
    }

    private HealthTile healthRowTile(String title, String value, int iconRes, boolean ok, boolean withDivider) {
        LinearLayout wrapper = column(0);
        LinearLayout rowLayout = row();
        rowLayout.setGravity(Gravity.CENTER_VERTICAL);
        rowLayout.setPadding(dp(2), dp(10), dp(2), dp(10));
        int accent = ok ? PRIMARY : DANGER;
        ImageView img = icon(iconRes, accent, 34);
        img.setPadding(dp(7), dp(7), dp(7), dp(7));
        img.setBackground(rounded(Color.argb(darkMode ? 45 : 26, Color.red(accent), Color.green(accent), Color.blue(accent)), 11, 0, 0));
        rowLayout.addView(img, new LinearLayout.LayoutParams(dp(34), dp(34)));

        TextView titleView = label(title, 14, TEXT, Gravity.START | Gravity.CENTER_VERTICAL);
        titleView.setTypeface(uiTypeface(true));
        LinearLayout.LayoutParams tp = new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1);
        tp.setMarginStart(dp(12));
        rowLayout.addView(titleView, tp);

        TextView valueView = label(value, 12, accent, Gravity.CENTER);
        valueView.setTypeface(uiTypeface(true));
        rowLayout.addView(valueView, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        wrapper.addView(rowLayout);
        if (withDivider) {
            View div = new View(this);
            div.setBackgroundColor(BORDER);
            LinearLayout.LayoutParams dpDiv = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(1));
            dpDiv.setMarginStart(dp(46));
            wrapper.addView(div, dpDiv);
        }
        HealthTile tile = new HealthTile(wrapper, img, valueView);
        styleHealthTileState(tile, ok);
        return tile;
    }

    private void insertDialDigit(String value) {
        int start = Math.max(0, number.getSelectionStart());
        int end = Math.max(0, number.getSelectionEnd());
        number.getText().replace(Math.min(start, end), Math.max(start, end), value);
        number.performHapticFeedback(android.view.HapticFeedbackConstants.KEYBOARD_TAP);
    }

    private View connectionTile(String title, boolean wlan) {
        LinearLayout tile = card(darkMode ? SURFACE_HIGH
                : wlan ? Color.rgb(224, 240, 255) : Color.rgb(241, 229, 255), 20);
        tile.setOrientation(LinearLayout.VERTICAL);
        tile.setGravity(Gravity.CENTER);
        tile.setPadding(dp(8), dp(8), dp(8), dp(8));
        View symbol = wlan ? new WifiIconView(this, BLUE)
                : icon(android.R.drawable.stat_sys_data_bluetooth,
                    darkMode ? Color.rgb(190, 154, 255) : Color.rgb(131, 86, 213), 28);
        tile.addView(symbol, new LinearLayout.LayoutParams(dp(28), dp(28)));
        TextView heading = label(title, 16, wlan ? BLUE
                : darkMode ? Color.rgb(190, 154, 255) : Color.rgb(131, 86, 213), Gravity.CENTER);
        heading.setTypeface(uiTypeface(true));
        LinearLayout titleRow = row();
        titleRow.setGravity(Gravity.CENTER);
        titleRow.addView(heading);
        View dot = new View(this);
        LinearLayout.LayoutParams dotParams = new LinearLayout.LayoutParams(dp(8), dp(8));
        dotParams.setMarginStart(dp(7));
        titleRow.addView(dot, dotParams);
        tile.addView(titleRow, matchWithTop(4));
        android.view.animation.AlphaAnimation pulse = new android.view.animation.AlphaAnimation(0.3f, 1f);
        pulse.setDuration(900); pulse.setRepeatCount(android.view.animation.Animation.INFINITE);
        pulse.setRepeatMode(android.view.animation.Animation.REVERSE);
        dot.startAnimation(pulse);
        if (wlan) wlanConnectionDot = dot;
        else bleConnectionDot = dot;
        return tile;
    }

    private TextView connectionFeatureRow(LinearLayout root, String title, int iconResource, int accent) {
        LinearLayout entry = row();
        entry.setGravity(Gravity.CENTER_VERTICAL);
        entry.setPadding(dp(12), dp(9), dp(12), dp(9));
        entry.setBackground(rounded(SURFACE, 18, BORDER, 1));
        ImageView symbol = icon(iconResource, accent, 38);
        symbol.setPadding(dp(8), dp(8), dp(8), dp(8));
        symbol.setBackground(rounded(SURFACE_HIGH, 12, Color.TRANSPARENT, 0));
        entry.addView(symbol, new LinearLayout.LayoutParams(dp(38), dp(38)));
        TextView heading = label(title, 14, TEXT, Gravity.START);
        heading.setTypeface(uiTypeface(true));
        LinearLayout.LayoutParams headingParams = new LinearLayout.LayoutParams(0,
                ViewGroup.LayoutParams.WRAP_CONTENT, 1);
        headingParams.setMarginStart(dp(12));
        entry.addView(heading, headingParams);
        TextView state = label("", 12, DANGER, Gravity.END | Gravity.CENTER_VERTICAL);
        state.setTypeface(uiTypeface(true));
        state.setGravity(Gravity.CENTER);
        state.setMinWidth(dp(70));
        state.setPadding(dp(10), dp(5), dp(10), dp(5));
        entry.addView(state);
        root.addView(entry, matchWithTop(8));
        return state;
    }

    private TextView compactJustifiedFeatureRow(LinearLayout container, String title, int iconResource, int accent, boolean withDivider) {
        LinearLayout entry = row();
        entry.setGravity(Gravity.CENTER_VERTICAL);
        entry.setPadding(dp(2), dp(8), dp(2), dp(8));
        ImageView symbol = icon(iconResource, accent, 22);
        entry.addView(symbol, new LinearLayout.LayoutParams(dp(22), dp(22)));
        TextView heading = label(title, 14, TEXT, Gravity.START | Gravity.CENTER_VERTICAL);
        heading.setTypeface(uiTypeface(true));
        LinearLayout.LayoutParams hp = new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1);
        hp.setMarginStart(dp(10));
        entry.addView(heading, hp);
        TextView state = label("", 13, DANGER, Gravity.END | Gravity.CENTER_VERTICAL);
        state.setTypeface(uiTypeface(true));
        entry.addView(state, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        container.addView(entry, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        if (withDivider) {
            View div = new View(this);
            div.setBackgroundColor(BORDER);
            LinearLayout.LayoutParams dpDiv = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(1));
            dpDiv.setMarginStart(dp(32));
            container.addView(div, dpDiv);
        }
        return state;
    }

    private void renderFeatureState(TextView label, boolean connected) {
        if (label == null) return;
        label.setText(connected && AppLocalization.isPersian()
                ? "● متصل" : (AppLocalization.isPersian() ? "○ قطع" : (connected ? "● Connected" : "○ Disconnected")));
        label.setTextColor(connected ? PRIMARY : DANGER);
        label.setBackground(null);
    }

    private void renderConnectionState() {
        boolean fa = AppLocalization.isPersian();
        boolean wlan = BridgeConnectionState.wlanConnected();
        boolean ble = com.itamas.voble.VoBLEGatewayService.isAuthenticated();
        RemoteRelayClient relay = RemoteRelayClient.get(this);
        boolean remoteOnline = relay.isEnabled() && relay.isPartnerOnline();
        boolean remoteServerUp = relay.isEnabled() && relay.isConnected() && !remoteOnline;
        boolean bridgeConnected = wlan || ble || remoteOnline;
        boolean connecting = !bridgeConnected && (remoteServerUp || android.os.SystemClock.elapsedRealtime() < connectingUntil);
        boolean bluetoothOff = !bluetoothEnabled() && !bridgeConnected && !remoteServerUp;
        if (bluetoothHeroButton != null) bluetoothHeroButton.setVisibility(bluetoothOff ? View.VISIBLE : View.GONE);
        int visualMode = bridgeConnected
                ? BridgeAnimationView.CONNECTED : connecting
                    ? BridgeAnimationView.CONNECTING : bluetoothOff
                        ? BridgeAnimationView.BLUETOOTH_OFF : BridgeAnimationView.OFFLINE;
        int visualTransport;
        if (ble && remoteOnline) {
            visualTransport = BridgeAnimationView.TRANSPORT_DUAL;
        } else if (remoteOnline) {
            visualTransport = BridgeAnimationView.TRANSPORT_REMOTE;
        } else if (ble) {
            visualTransport = BridgeAnimationView.TRANSPORT_BLUETOOTH;
        } else if (wlan) {
            visualTransport = BridgeAnimationView.TRANSPORT_WIFI;
        } else if (remoteServerUp) {
            visualTransport = BridgeAnimationView.TRANSPORT_REMOTE_WAITING;
        } else {
            visualTransport = BridgeAnimationView.TRANSPORT_NONE;
        }
        if (bridgeAnimation != null) bridgeAnimation.setState(visualMode, visualTransport);
        if (homeAuroraHero != null) homeAuroraHero.setState(visualMode, visualTransport);
        if (homeConnectButton != null) {
            homeConnectButton.setConnectedStyle(bridgeConnected);
            homeConnectButton.setText(bridgeConnected
                    ? (fa ? "مدیریت اتصال" : "Manage")
                    : (fa ? "اتصال به آیفون" : "Connect"));
        }
        int heroOrbColor = bridgeConnected ? PRIMARY : (connecting ? WARNING : DANGER);
        if (homeHeroOrb != null) {
            homeHeroOrb.setState(bridgeConnected || connecting, heroOrbColor);
        }
        if (heroStatus != null) {
            if (bridgeConnected) {
                String iPhoneName = (wlan || ble)
                        ? BridgeConnectionState.connectedIPhoneName(wlan, ble)
                        : "";
                String cleanName = iPhoneName == null ? "" : iPhoneName.trim();
                boolean hasCustomName = !cleanName.isEmpty() && !"iPhone".equalsIgnoreCase(cleanName);
                heroStatus.setText(fa ? "متصل به آیفون" : "Connected to iPhone");
                heroStatus.setTextColor(PRIMARY);
                if (heroHint != null) {
                    if (hasCustomName) {
                        heroHint.setText(cleanName);
                        heroHint.setVisibility(View.VISIBLE);
                    } else {
                        heroHint.setVisibility(View.GONE);
                    }
                }
            } else if (remoteServerUp) {
                heroStatus.setText(fa ? "سرور ریموت آماده" : "Remote Server Ready");
                heroStatus.setTextColor(WARNING);
                if (heroHint != null) {
                    heroHint.setText(fa ? "در انتظار آنلاین شدن آیفون" : "Waiting for iPhone");
                    heroHint.setVisibility(View.VISIBLE);
                }
            } else if (connecting) {
                heroStatus.setText(fa ? "در حال اتصال…" : "Connecting…");
                heroStatus.setTextColor(WARNING);
                if (heroHint != null) {
                    heroHint.setText(AppLocalization.t("Waiting for authentication"));
                    heroHint.setVisibility(View.VISIBLE);
                }
            } else if (bluetoothOff) {
                heroStatus.setText(fa ? "بلوتوث خاموش است" : "Bluetooth is off");
                heroStatus.setTextColor(DANGER);
                if (heroHint != null) {
                    heroHint.setText(fa ? "برای اتصال بلوتوث را روشن کنید" : "Turn on Bluetooth to connect");
                    heroHint.setVisibility(View.VISIBLE);
                }
            } else {
                heroStatus.setText(fa ? "متصل به آیفون نیست" : "Not connected");
                heroStatus.setTextColor(TEXT);
                if (heroHint != null) {
                    heroHint.setText(fa ? "برای جفت‌سازی ضربه بزنید" : "Tap Connect to pair");
                    heroHint.setVisibility(View.VISIBLE);
                }
            }
        }
        renderHeroTelemetry(ble, wlan, remoteOnline, remoteServerUp, relay);
        View[] dots = {wlanConnectionDot, bleConnectionDot};
        boolean[] connected = {wlan, ble};
        for (int i = 0; i < 2; i++) {
            if (dots[i] == null) continue;
            dots[i].setBackground(rounded(connected[i] ? PRIMARY : DANGER, 6, Color.TRANSPARENT, 0));
        }
        boolean pcmLive = pcmBridgeRunning();
        boolean privilegeLive = privilegeReady();
        if (homeAudioSetupButton != null)
            homeAudioSetupButton.setVisibility(pcmLive ? View.GONE : View.VISIBLE);
        boolean callsOk = bridgeConnected
                && checkSelfPermission(Manifest.permission.READ_PHONE_STATE) == PackageManager.PERMISSION_GRANTED;
        boolean smsOk = bridgeConnected
                && checkSelfPermission(Manifest.permission.RECEIVE_SMS) == PackageManager.PERMISSION_GRANTED;
        if (callsFeatureRow != null) renderHomeServiceRow(callsFeatureRow, callsOk);
        else renderFeatureState(callsFeatureStatus, callsOk);
        if (messagesFeatureRow != null) renderHomeServiceRow(messagesFeatureRow, smsOk);
        else renderFeatureState(messagesFeatureStatus, smsOk);
        // Audio Bridge & System Access on Home mirror System Health directly (live state!)
        if (audioFeatureRow != null) renderHomeServiceRow(audioFeatureRow, pcmLive);
        else renderFeatureState(audioFeatureStatus, pcmLive);
        if (privilegeFeatureRow != null) renderHomeServiceRow(privilegeFeatureRow, privilegeLive);
        else renderFeatureState(privilegeFeatureStatus, privilegeLive);
    }

    private void chooseConnection() { openConnectionPage(true); }

    private void openConnectionPage(boolean ble) {
        ble = true;
        if (bottomBar.getVisibility() != View.GONE) detailReturnPage = currentPage;
        // Re-enable both discovery listeners after an explicit Disconnect.
        BridgeConnectionState.connect(this, false);
        com.itamas.voble.VoBLEGatewayService.start(this);
        connectingUntil = android.os.SystemClock.elapsedRealtime() + 30_000;
        handler.removeCallbacks(voBLEAuthenticationRefresh);
        voBLEAuthenticationVisible = true;
        bottomBar.setVisibility(View.GONE);
        contentHost.removeAllViews();
        pairingAnimation = null; pairingConnectionHint = null;
        pairingAuroraHero = null; pairingCodeAuroraCard = null;
        pairingBadgeOrb = null; pairingBadgePill = null; pairingBadgeText = null;
        pairingPrimaryAction = null;
        contentHost.addView(voBLEAuthenticationPage(), new FrameLayout.LayoutParams(-1, -1));
        handler.post(voBLEAuthenticationRefresh);
    }

    private void updateDialSimPill() {
        if (dialSimPill == null) return;
        boolean fa = AppLocalization.isPersian();
        String labelText = fa ? "سیم‌کارت پیش‌فرض" : "Default SIM";
        try {
            DefaultCallAccount.Snapshot snap = DefaultCallAccount.snapshot(this);
            if (snap != null && !snap.accounts().isEmpty()) {
                String selKey = DefaultCallAccount.selectedKey(this);
                DefaultCallAccount.Account chosen = snap.accounts().get(0);
                for (DefaultCallAccount.Account acc : snap.accounts()) {
                    if (acc.key().equals(selKey)) { chosen = acc; break; }
                }
                String carrier = chosen.carrierName() == null ? "" : chosen.carrierName().trim();
                labelText = carrier.isEmpty() ? chosen.label() : (chosen.label() + " · " + carrier);
            }
        } catch (Throwable ignored) { }
        dialSimPill.setText(labelText + " ▾");
    }

    private void updateDialContactMatch(String raw) {
        if (dialMatchedContact == null) return;
        String digits = AppLocalization.asciiDigits(raw == null ? "" : raw).replaceAll("[^0-9+*#]", "");
        if (digits.length() < 3) {
            dialMatchedContact.setVisibility(View.INVISIBLE);
            return;
        }
        String matchedName = null;
        for (ContactPhone cp : contactPhones) {
            if (cp.searchDigits.endsWith(digits) || cp.searchDigits.contains(digits)) {
                matchedName = cp.name;
                break;
            }
        }
        if (matchedName != null && !matchedName.isEmpty()) {
            boolean wasHidden = dialMatchedContact.getVisibility() != View.VISIBLE;
            dialMatchedContact.setText(matchedName);
            dialMatchedContact.setVisibility(View.VISIBLE);
            if (wasHidden && android.animation.ValueAnimator.areAnimatorsEnabled()) {
                dialMatchedContact.setAlpha(0f);
                dialMatchedContact.setScaleX(0.92f);
                dialMatchedContact.setScaleY(0.92f);
                dialMatchedContact.animate().alpha(1f).scaleX(1f).scaleY(1f).setDuration(180L).start();
            }
        } else {
            dialMatchedContact.setVisibility(View.INVISIBLE);
        }
    }

    private View callsPage() {
        FrameLayout root = new FrameLayout(this);

        // 1. Live Ambient Aurora Glass Backdrop — extends edge-to-edge behind the floating bottom dock!
        HomeVisuals.AmbientAuroraBackdrop auroraBg = new HomeVisuals.AmbientAuroraBackdrop(this, darkMode);
        root.addView(auroraBg, new FrameLayout.LayoutParams(-1, -1));

        // 2. Top Bar: Frosted Liquid Glass SIM Selector Pill with live orb + Menu
        FrameLayout topBar = new FrameLayout(this);
        topBar.setPadding(dp(16), dp(14), dp(10), dp(6));

        LinearLayout simPillBox = row();
        simPillBox.setGravity(Gravity.CENTER_VERTICAL);
        simPillBox.setPadding(dp(12), dp(7), dp(14), dp(7));
        android.graphics.drawable.GradientDrawable simPillBg = new android.graphics.drawable.GradientDrawable(
                android.graphics.drawable.GradientDrawable.Orientation.TL_BR,
                darkMode ? new int[]{Color.argb(215, 26, 33, 48), Color.argb(215, 16, 21, 32)}
                         : new int[]{Color.argb(235, 255, 255, 255), Color.argb(215, 240, 247, 255)});
        simPillBg.setCornerRadius(dp(999));
        simPillBg.setStroke(dp(1), darkMode ? Color.argb(65, 148, 163, 184) : Color.argb(220, 255, 255, 255));
        simPillBox.setBackground(simPillBg);
        simPillBox.setElevation(dp(4));

        dialSimOrb = new HomeVisuals.LiveStatusOrbView(this);
        dialSimOrb.setState(true, PRIMARY);
        LinearLayout.LayoutParams simOrbLp = new LinearLayout.LayoutParams(dp(12), dp(12));
        simOrbLp.setMarginEnd(dp(7));
        simPillBox.addView(dialSimOrb, simOrbLp);

        dialSimPill = label("", 13, darkMode ? Color.argb(242, 241, 245, 249) : Color.rgb(30, 41, 59), Gravity.CENTER);
        dialSimPill.setTypeface(uiTypeface(true));
        simPillBox.addView(dialSimPill, new LinearLayout.LayoutParams(-2, -2));

        simPillBox.setOnClickListener(v -> {
            chooseDefaultCallAccount();
            handler.postDelayed(this::updateDialSimPill, 350L);
        });
        animateButton(simPillBox);
        updateDialSimPill();
        topBar.addView(simPillBox, new FrameLayout.LayoutParams(-2, -2, Gravity.CENTER));
        topBar.addView(phonePageMenu(), new FrameLayout.LayoutParams(dp(44), dp(44), Gravity.CENTER_VERTICAL | Gravity.END));
        root.addView(topBar, new FrameLayout.LayoutParams(-1, -2, Gravity.TOP));

        // 3. Main Liquid Glass Keypad Stack
        LinearLayout dialCard = column(0);
        dialCard.setGravity(Gravity.CENTER_HORIZONTAL);

        Typeface numericFont = Typeface.create("sans-serif-light", Typeface.NORMAL);
        number = new EditText(this);
        number.setInputType(InputType.TYPE_CLASS_PHONE);
        number.setShowSoftInputOnFocus(false);
        number.setBackgroundColor(Color.TRANSPARENT);
        number.setSingleLine(true);
        number.setIncludeFontPadding(false);
        number.setPadding(dp(8), dp(4), dp(8), dp(4));
        number.setGravity(Gravity.CENTER);
        number.setTextDirection(View.TEXT_DIRECTION_LTR);
        number.setTextSize(34);
        number.setTypeface(numericFont);
        number.setTextColor(darkMode ? Color.WHITE : Color.rgb(15, 23, 42));
        number.setContentDescription(AppLocalization.t("Phone Number"));
        dialCard.addView(number, new LinearLayout.LayoutParams(-1, dp(64)));

        dialMatchedContact = label("", 13, BLUE, Gravity.CENTER);
        dialMatchedContact.setTypeface(uiTypeface(true));
        dialMatchedContact.setIncludeFontPadding(false);
        dialMatchedContact.setMaxLines(1);
        dialMatchedContact.setEllipsize(TextUtils.TruncateAt.END);
        dialMatchedContact.setPadding(dp(14), dp(4), dp(14), dp(4));
        dialMatchedContact.setBackground(rounded(
                Color.argb(darkMode ? 48 : 26, Color.red(BLUE), Color.green(BLUE), Color.blue(BLUE)),
                999, Color.argb(darkMode ? 95 : 65, Color.red(BLUE), Color.green(BLUE), Color.blue(BLUE)), 1));
        dialMatchedContact.setVisibility(View.INVISIBLE);
        LinearLayout.LayoutParams matchLp = new LinearLayout.LayoutParams(-2, dp(28));
        matchLp.bottomMargin = dp(8);
        dialCard.addView(dialMatchedContact, matchLp);

        String[] digits = {"1", "2", "3", "4", "5", "6", "7", "8", "9", "*", "0", "#"};
        String[] letters = {"", "ABC", "DEF", "GHI", "JKL", "MNO", "PQRS", "TUV", "WXYZ", "", "+", ""};
        for (int rowIndex = 0; rowIndex < 4; rowIndex++) {
            LinearLayout keys = row();
            keys.setLayoutDirection(View.LAYOUT_DIRECTION_LTR);
            for (int col = 0; col < 3; col++) {
                int index = rowIndex * 3 + col;
                String digit = digits[index];
                FrameLayout cell = new FrameLayout(this);
                LinearLayout key = column(0);
                key.setGravity(Gravity.CENTER);
                key.setPadding(0, 0, 0, 0);

                TextView digitLabel = new TextView(this);
                digitLabel.setText(digit);
                digitLabel.setTextSize(31f);
                digitLabel.setTextColor(darkMode ? Color.WHITE : Color.rgb(15, 23, 42));
                digitLabel.setGravity(Gravity.CENTER);
                digitLabel.setTypeface(numericFont);
                digitLabel.setIncludeFontPadding(false);
                digitLabel.setLineSpacing(0f, 1.0f);
                key.addView(digitLabel, new LinearLayout.LayoutParams(-2, -2));
                if (!letters[index].isEmpty()) {
                    TextView caption = new TextView(this);
                    caption.setText(letters[index]);
                    caption.setTextSize(9.5f);
                    caption.setTextColor(darkMode ? Color.argb(175, 203, 213, 225) : Color.argb(175, 71, 85, 105));
                    caption.setGravity(Gravity.CENTER);
                    caption.setLetterSpacing(.16f);
                    caption.setTypeface(Typeface.DEFAULT_BOLD);
                    caption.setIncludeFontPadding(false);
                    LinearLayout.LayoutParams capLp = new LinearLayout.LayoutParams(-2, -2);
                    capLp.topMargin = dp(1);
                    key.addView(caption, capLp);
                }
                android.graphics.drawable.GradientDrawable keyGlass = new android.graphics.drawable.GradientDrawable(
                        android.graphics.drawable.GradientDrawable.Orientation.TL_BR,
                        darkMode ? new int[]{Color.argb(215, 34, 42, 60), Color.argb(215, 18, 22, 34)}
                                 : new int[]{Color.argb(248, 255, 255, 255), Color.argb(220, 232, 241, 254)});
                keyGlass.setShape(android.graphics.drawable.GradientDrawable.OVAL);
                keyGlass.setStroke(dp(1), darkMode ? Color.argb(58, 255, 255, 255) : Color.argb(245, 255, 255, 255));
                key.setBackground(keyGlass);
                key.setElevation(darkMode ? dp(2) : dp(5));
                key.setContentDescription(digit);
                key.setOnClickListener(v -> insertDialDigit(digit));
                if ("0".equals(digit)) key.setOnLongClickListener(v -> { insertDialDigit("+"); return true; });
                animateButton(key);
                FrameLayout.LayoutParams keyParams = new FrameLayout.LayoutParams(dp(76), dp(76), Gravity.CENTER);
                cell.addView(key, keyParams);
                keys.addView(cell, new LinearLayout.LayoutParams(0, dp(88), 1));
            }
            if (android.animation.ValueAnimator.areAnimatorsEnabled()) {
                keys.setAlpha(0f);
                keys.setTranslationY(dp(12));
                keys.animate().alpha(1f).translationY(0f)
                        .setStartDelay(rowIndex * 34L).setDuration(240L)
                        .setInterpolator(new android.view.animation.DecelerateInterpolator(1.6f)).start();
            }
            dialCard.addView(keys);
        }

        LinearLayout dialActions = row();
        dialActions.setLayoutDirection(View.LAYOUT_DIRECTION_LTR);
        dialActions.setGravity(Gravity.CENTER_VERTICAL);
        dialActions.addView(new View(this), new LinearLayout.LayoutParams(0, dp(56), 1));

        HomeVisuals.ShimmerCallCircleView call = new HomeVisuals.ShimmerCallCircleView(this);
        call.setPadding(0, 0, 0, 0);
        call.setImageDrawable(new ModernCallHandsetDrawable(dp(34)));
        dialAction = call;
        dialShimmerCall = call;
        call.setElevation(dp(8));
        call.setClickable(true);
        call.setFocusable(true);
        animateButton(call);
        call.setOnClickListener(ignored -> {
            if (systemCallActive()) endSystemCall();
            else placeSystemCall();
        });
        dialActions.addView(call, new LinearLayout.LayoutParams(dp(80), dp(80)));

        TextView erase = label("⌫", 22, darkMode ? Color.argb(235, 255, 255, 255) : Color.rgb(51, 65, 85), Gravity.CENTER);
        android.graphics.drawable.GradientDrawable eraseBg = new android.graphics.drawable.GradientDrawable(
                android.graphics.drawable.GradientDrawable.Orientation.TL_BR,
                darkMode ? new int[]{Color.argb(215, 32, 40, 56), Color.argb(215, 18, 22, 32)}
                         : new int[]{Color.argb(235, 255, 255, 255), Color.argb(200, 232, 239, 251)});
        eraseBg.setShape(android.graphics.drawable.GradientDrawable.OVAL);
        eraseBg.setStroke(dp(1), darkMode ? Color.argb(55, 255, 255, 255) : Color.argb(235, 255, 255, 255));
        erase.setBackground(eraseBg);
        erase.setContentDescription(AppLocalization.t("Delete digit"));
        erase.setVisibility(View.INVISIBLE);
        dialEraseBtn = erase;
        erase.setOnClickListener(v -> {
            v.performHapticFeedback(android.view.HapticFeedbackConstants.KEYBOARD_TAP);
            int end = Math.max(0, number.getSelectionEnd());
            int start = Math.max(0, number.getSelectionStart());
            if (start != end) number.getText().delete(Math.min(start, end), Math.max(start, end));
            else if (end > 0) number.getText().delete(end - 1, end);
        });
        erase.setOnLongClickListener(v -> { number.setText(""); return true; });
        animateButton(erase);

        FrameLayout eraseSlot = new FrameLayout(this);
        eraseSlot.addView(erase, new FrameLayout.LayoutParams(dp(54), dp(54), Gravity.CENTER));
        dialActions.addView(eraseSlot, new LinearLayout.LayoutParams(0, dp(80), 1));
        if (android.animation.ValueAnimator.areAnimatorsEnabled()) {
            dialActions.setAlpha(0f);
            dialActions.setTranslationY(dp(14));
            dialActions.animate().alpha(1f).translationY(0f).setStartDelay(135L).setDuration(260L).start();
        }
        dialCard.addView(dialActions, matchWithTop(14));

        number.setVisibility(View.INVISIBLE);
        number.addTextChangedListener(new TextWatcher() {
            @Override public void beforeTextChanged(CharSequence s, int start, int count, int after) {}
            @Override public void onTextChanged(CharSequence s, int start, int before, int count) {
                int len = s.length();
                number.setVisibility(len == 0 ? View.INVISIBLE : View.VISIBLE);
                if (dialEraseBtn != null) {
                    boolean wasHidden = dialEraseBtn.getVisibility() != View.VISIBLE;
                    dialEraseBtn.setVisibility(len == 0 ? View.INVISIBLE : View.VISIBLE);
                    if (len > 0 && wasHidden && android.animation.ValueAnimator.areAnimatorsEnabled()) {
                        dialEraseBtn.setAlpha(0f); dialEraseBtn.setScaleX(0.75f); dialEraseBtn.setScaleY(0.75f);
                        dialEraseBtn.animate().alpha(1f).scaleX(1f).scaleY(1f).setDuration(160L).start();
                    }
                }
                number.setTextSize(len > 16 ? 23f : (len > 12 ? 29f : 35f));
                updateDialContactMatch(s.toString());
                renderDialAction();
            }
            @Override public void afterTextChanged(Editable s) {}
        });

        ScrollView keypadScroll = new ScrollView(this);
        keypadScroll.setFillViewport(true);
        keypadScroll.setClipToPadding(false);
        keypadScroll.setOverScrollMode(View.OVER_SCROLL_NEVER);
        keypadScroll.setVerticalScrollBarEnabled(false);
        keypadScroll.setPadding(dp(28), dp(64), dp(28), dp(96));

        FrameLayout keypadAnchor = new FrameLayout(this);
        keypadAnchor.addView(dialCard, new FrameLayout.LayoutParams(-1, -2, Gravity.BOTTOM));
        keypadScroll.addView(keypadAnchor, new FrameLayout.LayoutParams(-1, -1));

        // Insert keypadScroll beneath topBar (index 1, right above auroraBg) so topBar stays clickable on top
        root.addView(keypadScroll, 1, new FrameLayout.LayoutParams(-1, -1));
        renderDialAction();
        return root;
    }

    private LinearLayout settingsSubpageHeader(String titleText) {
        boolean fa = AppLocalization.isPersian();
        LinearLayout headerRow = row();
        headerRow.setTag("airsim-page-header");
        headerRow.setGravity(Gravity.CENTER_VERTICAL);

        TextView heading = label(titleText, 24, TEXT, Gravity.START);
        heading.setTypeface(headerTypeface());
        heading.setMaxLines(1);
        heading.setEllipsize(TextUtils.TruncateAt.END);
        headerRow.addView(heading, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1));

        TextView backPill = label(fa ? "بازگشت ›" : "‹ Back", 12, BLUE, Gravity.CENTER);
        backPill.setTypeface(uiTypeface(true));
        backPill.setPadding(dp(12), dp(7), dp(12), dp(7));
        backPill.setBackground(rounded(
                Color.argb(darkMode ? 44 : 22, Color.red(BLUE), Color.green(BLUE), Color.blue(BLUE)),
                999,
                Color.argb(darkMode ? 95 : 65, Color.red(BLUE), Color.green(BLUE), Color.blue(BLUE)), 1));
        backPill.setOnClickListener(v -> {
            settingsSection = -1;
            showPage(Page.SETTINGS);
        });
        animateButton(backPill);
        LinearLayout.LayoutParams bpLp = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        bpLp.setMarginStart(dp(10));
        headerRow.addView(backPill, bpLp);
        return headerRow;
    }

    private View debugPage() {
        LinearLayout root = pageRoot();
        boolean fa = AppLocalization.isPersian();
        root.addView(settingsSubpageHeader(AppLocalization.t("Debug Diagnostics")));

        // 1. Live Aurora Diagnostics Hero Banner
        int diagAccent = Color.rgb(79, 70, 229);
        HomeVisuals.AuroraAccentBanner diagAurora = new HomeVisuals.AuroraAccentBanner(
                this, darkMode, diagAccent, Color.rgb(14, 165, 233));
        diagAurora.setCornerDp(24f);
        diagAurora.setElevation(dp(4));

        LinearLayout diagBanner = row();
        diagBanner.setGravity(Gravity.CENTER_VERTICAL);
        diagBanner.setPadding(dp(15), dp(15), dp(15), dp(15));
        diagBanner.addView(new SettingsCategoryIcon(this, 6, diagAccent),
                new LinearLayout.LayoutParams(dp(48), dp(48)));
        LinearLayout dCopy = column(0);
        TextView dTitle = label(fa ? "عیب‌یابی و گزارش‌های زنده" : "Diagnostics & Live Logs", 16, TEXT, Gravity.START);
        dTitle.setTypeface(uiTypeface(true));
        dCopy.addView(dTitle);
        dCopy.addView(label(fa ? "بررسی اتصال بلوتوث، پل صوتی، عامل و گزارش خطاها"
                : "Inspect Bluetooth, Audio Bridge, Agent, and error logs", 12, MUTED, Gravity.START), matchWithTop(2));
        LinearLayout.LayoutParams dLp = weighted();
        dLp.setMarginStart(dp(12));
        diagBanner.addView(dCopy, dLp);
        diagAurora.addView(diagBanner, new FrameLayout.LayoutParams(-1, -2));
        root.addView(diagAurora, matchWithTop(10));

        // 2. Unified Logging Switches Glass Card (Debug Mode + Live Logs)
        LinearLayout controlsCard = card(SURFACE, 22);
        controlsCard.setOrientation(LinearLayout.VERTICAL);
        controlsCard.setPadding(dp(16), dp(12), dp(14), dp(12));

        LinearLayout debugModeRow = row();
        debugModeRow.setGravity(Gravity.CENTER_VERTICAL);
        LinearLayout debugModeCopy = column(0);
        TextView debugModeTitle = label(fa ? "حالت دیباگ (ثبت گزارش‌ها)" : "Debug Mode (Logging)", 14, TEXT, Gravity.START);
        debugModeTitle.setTypeface(uiTypeface(true));
        debugModeCopy.addView(debugModeTitle);
        debugModeCopy.addView(label(fa
                ? "به‌صورت پیش‌فرض خاموش است تا سرعت و مصرف باتری بهینه بماند."
                : "Off by default for best speed and battery life.", 11, MUTED, Gravity.START), matchWithTop(2));
        debugModeRow.addView(debugModeCopy, weighted());
        Switch debugModeSwitch = new Switch(this);
        debugModeSwitch.setChecked(AppConfig.debugEnabled(this));
        debugModeSwitch.setThumbTintList(ColorStateList.valueOf(PRIMARY));
        debugModeSwitch.setOnCheckedChangeListener((ignored, enabled) -> {
            BridgeLog.setDebugEnabled(this, enabled);
            if (!enabled) {
                realtimeLogging = false;
                handler.removeCallbacks(debugRefresh);
            }
            toast(enabled ? AppLocalization.t("Debug logging enabled") : AppLocalization.t("Debug logging disabled"));
            refreshDebugLog();
        });
        debugModeRow.addView(debugModeSwitch);
        controlsCard.addView(debugModeRow);

        View ctrlDiv = new View(this);
        ctrlDiv.setBackgroundColor(BORDER);
        LinearLayout.LayoutParams cdLp = matchWithTop(10);
        cdLp.bottomMargin = dp(10);
        cdLp.height = dp(1);
        controlsCard.addView(ctrlDiv, cdLp);

        LinearLayout liveRow = row();
        liveRow.setGravity(Gravity.CENTER_VERTICAL);
        LinearLayout liveCopy = column(0);
        TextView liveTitle = label(AppLocalization.t("Live Logs"), 14, TEXT, Gravity.START);
        liveTitle.setTypeface(uiTypeface(true));
        liveCopy.addView(liveTitle);
        liveCopy.addView(label(AppLocalization.t("Automatically refresh the latest log information"), 11, MUTED, Gravity.START), matchWithTop(2));
        liveRow.addView(liveCopy, weighted());
        Switch toggle = new Switch(this);
        toggle.setChecked(realtimeLogging);
        toggle.setThumbTintList(ColorStateList.valueOf(PRIMARY));
        toggle.setOnCheckedChangeListener((ignored, enabled) -> {
            realtimeLogging = enabled;
            handler.removeCallbacks(debugRefresh);
            if (enabled) handler.post(debugRefresh);
        });
        liveRow.addView(toggle);
        controlsCard.addView(liveRow);
        root.addView(controlsCard, matchWithTop(12));

        // 3. Previous Crash Card (if any)
        if (CrashReportStore.hasReport(getFilesDir())) {
            LinearLayout crashCard = card(darkMode ? Color.rgb(46, 22, 30) : Color.rgb(255, 241, 244), 22);
            crashCard.setOrientation(LinearLayout.VERTICAL);
            crashCard.setPadding(dp(16), dp(15), dp(16), dp(15));
            TextView title = label(AppLocalization.t("Previous Crash Detected"), 15, DANGER, Gravity.START);
            title.setTypeface(uiTypeface(true));
            crashCard.addView(title);
            crashCard.addView(label(AppLocalization.t("A redacted report is saved on this device. It leaves the device only when you tap Send."),
                    12, MUTED, Gravity.START), matchWithTop(4));
            LinearLayout crashActions = row();
            TextView send = tintedButton(AppLocalization.t("Send Crash Report"), PRIMARY);
            send.setOnClickListener(ignored -> shareCrashReport());
            TextView remove = tintedButton(AppLocalization.t("Deleting the report"), DANGER);
            remove.setOnClickListener(ignored -> {
                CrashReportStore.clear(getFilesDir());
                toast(AppLocalization.t("Crash report deleted"));
                showPage(Page.DEBUG);
            });
            crashActions.addView(send, weightedWithEnd(5));
            crashActions.addView(remove, weightedWithStart(5));
            crashCard.addView(crashActions, matchWithTop(12));
            root.addView(crashCard, matchWithTop(12));
        }

        // 4. Filter Pills + Log Viewer Card with Smart Non-Blocking Scroll
        root.addView(debugFilters(), matchWithTop(14));

        LinearLayout logCard = card(SURFACE, 22);
        logCard.setOrientation(LinearLayout.VERTICAL);
        logCard.setPadding(dp(12), dp(8), dp(12), dp(12));
        debugRows = column(0);
        lastRenderedDebugLog = null;
        lastRenderedDebugFilter = null;

        // Smart max-height ScrollView that NEVER hijacks outer page scrolling when not overflowing or at edges!
        final int maxLogHeight = dp(240);
        ScrollView logScroll = new ScrollView(this) {
            @Override protected void onMeasure(int widthMeasureSpec, int heightMeasureSpec) {
                super.onMeasure(widthMeasureSpec,
                        MeasureSpec.makeMeasureSpec(maxLogHeight, MeasureSpec.AT_MOST));
            }
        };
        logScroll.setNestedScrollingEnabled(true);
        logScroll.setOverScrollMode(View.OVER_SCROLL_NEVER);
        logScroll.addView(debugRows, new ScrollView.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        final float[] lastTouchY = {0f};
        logScroll.setOnTouchListener((view, event) -> {
            int action = event.getActionMasked();
            boolean canScrollAny = view.canScrollVertically(1) || view.canScrollVertically(-1);
            if (!canScrollAny) {
                view.getParent().requestDisallowInterceptTouchEvent(false);
                return false;
            }
            if (action == android.view.MotionEvent.ACTION_DOWN) {
                lastTouchY[0] = event.getY();
                view.getParent().requestDisallowInterceptTouchEvent(false);
            } else if (action == android.view.MotionEvent.ACTION_MOVE) {
                float dy = event.getY() - lastTouchY[0];
                lastTouchY[0] = event.getY();
                boolean wantsInternal = (dy < -1f && view.canScrollVertically(1))
                        || (dy > 1f && view.canScrollVertically(-1));
                view.getParent().requestDisallowInterceptTouchEvent(wantsInternal);
            } else if (action == android.view.MotionEvent.ACTION_UP
                    || action == android.view.MotionEvent.ACTION_CANCEL) {
                view.getParent().requestDisallowInterceptTouchEvent(false);
            }
            return false;
        });
        logCard.addView(logScroll, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));

        // Balanced 3-Button Log Action Toolbar inside log card
        LinearLayout logToolbar = row();
        TextView refresh = tintedButton(fa ? "↻ بروزرسانی" : "↻ Refresh", BLUE);
        refresh.setMinHeight(dp(42));
        refresh.setTextSize(12);
        refresh.setOnClickListener(ignored -> refreshDebugLog());

        TextView fullLog = tintedButton(fa ? "گزارش کامل" : "Full Log", PRIMARY);
        fullLog.setMinHeight(dp(42));
        fullLog.setTextSize(12);
        fullLog.setOnClickListener(ignored -> {
            String value = BridgeLog.read();
            StringBuilder problems = new StringBuilder();
            for (String line : value.split("\\R")) {
                if (line.contains(" ERROR ") || line.contains("_failed")
                        || line.contains("Address already in use")) {
                    problems.append(line).append('\n');
                }
            }
            String report = AppLocalization.t("Problems") + "\n"
                    + (problems.length() == 0 ? AppLocalization.t("No errors recorded") : problems.toString())
                    + "\n" + AppLocalization.t("Full log") + "\n" + value;
            AlertDialog fullLogDialog = new AlertDialog.Builder(this)
                    .setTitle(AppLocalization.t("Full log and problems"))
                    .setMessage(report)
                    .setNeutralButton(AppLocalization.t("Copy Logs"), (dialog, which) -> {
                        ClipboardManager clipboard = getSystemService(ClipboardManager.class);
                        if (clipboard != null) clipboard.setPrimaryClip(ClipData.newPlainText(
                                AppLocalization.t("Full log and problems"), report));
                        toast(AppLocalization.t("Logs copied"));
                    })
                    .setPositiveButton(AppLocalization.t("Close"), null)
                    .create();
            showPersianDialog(fullLogDialog);
        });

        TextView clear = tintedButton(fa ? "پاک کردن" : "Clear", DANGER);
        clear.setMinHeight(dp(42));
        clear.setTextSize(12);
        clear.setOnClickListener(ignored -> { BridgeLog.clear(); refreshDebugLog(); });

        logToolbar.addView(refresh, weightedWithEnd(4));
        logToolbar.addView(fullLog, weightedWithBoth(4));
        logToolbar.addView(clear, weightedWithStart(4));
        logCard.addView(logToolbar, matchWithTop(10));
        root.addView(logCard, matchWithTop(10));

        // 5. Agent & Permissions Section at the end of Diagnostics
        appendAgentAndPermissionsSection(root);
        refreshDebugLog();

        if (android.animation.ValueAnimator.areAnimatorsEnabled()) {
            for (int c = 1; c < root.getChildCount(); c++) {
                View child = root.getChildAt(c);
                child.setAlpha(0f);
                child.setTranslationY(dp(10));
                child.animate().alpha(1f).translationY(0f).setDuration(230)
                        .setStartDelay(Math.min(c, 8) * 35L).start();
            }
        }
        return scroll(root);
    }

    private void appendAgentAndPermissionsSection(LinearLayout root) {
        boolean fa = AppLocalization.isPersian();
        boolean standaloneRuntime = RuntimeMode.isStandalone(this);
        root.addView(sectionTitle(AppLocalization.t("Agent and Permissions")), matchWithTop(20));

        LinearLayout agentCard = card(SURFACE, 22);
        agentCard.setOrientation(LinearLayout.VERTICAL);
        agentCard.setPadding(dp(16), dp(16), dp(16), dp(16));

        LinearLayout agentHeader = row();
        agentHeader.setGravity(Gravity.CENTER_VERTICAL);
        HomeVisuals.HomeVectorBadgeView agIcon = new HomeVisuals.HomeVectorBadgeView(
                this, HomeVisuals.HomeVectorBadgeView.ICON_SYSTEM_ACCESS, Color.rgb(124, 58, 237), darkMode);
        agIcon.setActiveState(agentOnline, agentOnline ? Color.rgb(124, 58, 237) : MUTED);
        agentHeader.addView(agIcon, new LinearLayout.LayoutParams(dp(38), dp(38)));
        LinearLayout agCopy = column(0);
        TextView agTitle = label(RuntimeMode.agentLabel(this), 14, TEXT, Gravity.START);
        agTitle.setTypeface(uiTypeface(true));
        agCopy.addView(agTitle);
        agCopy.addView(label(standaloneRuntime
                ? AppLocalization.t("Agent runs in this app's foreground service.")
                : (fa ? "پیکربندی و اجرای سرویس عامل" : "Configure and start the agent service"),
                11, MUTED, Gravity.START), matchWithTop(2));
        LinearLayout.LayoutParams agLp = weighted();
        agLp.setMarginStart(dp(11));
        agentHeader.addView(agCopy, agLp);
        agentCard.addView(agentHeader);

        if (!standaloneRuntime) {
            endpoint = input(AppLocalization.t("Address of Agent"), InputType.TYPE_CLASS_TEXT);
            endpoint.setText(AppConfig.endpoint(this));
            agentCard.addView(endpoint, matchWithTop(12));
            token = input(AppLocalization.t("Control Token"), InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_PASSWORD);
            token.setText(AppConfig.token(this));
            agentCard.addView(token, matchWithTop(10));
        }
        selectedMode = AppConfig.mode(this);

        // Clean 2-button balanced action row
        LinearLayout agentBtns = row();
        TextView save = primaryButton(fa ? "ذخیره و اجرای عامل" : "Start Agent", BLUE);
        save.setMinHeight(dp(44));
        save.setTextSize(13);
        save.setOnClickListener(ignored -> saveConfiguration());

        TextView checkAgent = tintedButton(fa ? "↻ بررسی وضعیت عامل" : "↻ Refresh Agent", PRIMARY);
        checkAgent.setMinHeight(dp(44));
        checkAgent.setTextSize(13);
        checkAgent.setOnClickListener(ignored -> refreshAgent(true));

        agentBtns.addView(save, weightedWithEnd(5));
        agentBtns.addView(checkAgent, weightedWithStart(5));
        agentCard.addView(agentBtns, matchWithTop(14));
        root.addView(agentCard, matchWithTop(10));
    }

    private static final String[] SETTINGS_TITLES = {"Connections", "Calls and Audio", "Messages", "Agent and Permissions", "App and Support", "System health", "Diagnostics", "Setup guide", "App updates", "Donate", "Support", "About"};
    private static final String[] SETTINGS_SUMMARIES = {"Pairing and network", "Calling and sound",
            "SMS and notifications", "Access and services", "Appearance and language",
            "Service status", "Logs and tools", "Step-by-step Android and iPhone pairing", "Check and download app releases", "Voluntary support & donations", "Official Telegram channel", "Repository, website & app info"};

    private void changeAppearance(boolean dark) {
        if (darkMode == dark) return;
        EditText[] fields = {endpoint, token, number, feedbackDescription, feedbackRemark};
        String[] drafts = new String[fields.length];
        for (int i = 0; i < fields.length; i++) {
            if (fields[i] != null) drafts[i] = fields[i].getText().toString();
        }
        getSharedPreferences(THEME_PREFS, MODE_PRIVATE).edit().putBoolean("dark", dark).apply();
        applyAppearance(dark);
        BridgeNotification.refreshPinnedWidgetForced(this);
        configureWindow();
        setContentView(buildShell());
        showPage(currentPage);
        EditText[] rebuilt = {endpoint, token, number, feedbackDescription, feedbackRemark};
        for (int i = 0; i < rebuilt.length; i++) {
            if (rebuilt[i] != null && drafts[i] != null) rebuilt[i].setText(drafts[i]);
        }
    }

    private void changeLanguage(boolean persian) {
        if (AppLocalization.isPersian() == persian) return;
        EditText[] fields = {endpoint, token, number, feedbackDescription, feedbackRemark};
        String[] drafts = new String[fields.length];
        for (int i = 0; i < fields.length; i++)
            if (fields[i] != null) drafts[i] = fields[i].getText().toString();
        AppLocalization.setLanguage(this, persian ? "fa" : "en");
        BridgeNotification.refreshPinnedWidgetForced(this);
        getWindow().getDecorView().setLayoutDirection(persian ? View.LAYOUT_DIRECTION_RTL : View.LAYOUT_DIRECTION_LTR);
        setContentView(buildShell());
        showPage(currentPage);
        EditText[] rebuilt = {endpoint, token, number, feedbackDescription, feedbackRemark};
        for (int i = 0; i < rebuilt.length; i++)
            if (rebuilt[i] != null && drafts[i] != null) rebuilt[i].setText(drafts[i]);
    }

    private String audioRouteLabel(int id) {
        if (id == 0) return AppLocalization.isPersian() ? "خودکار" : "Automatic";
        if (id == 7) return "Direct Telephony";
        int base = AudioCalibration.base(id);
        int rx = AudioCalibration.rx(id);
        int tx = AudioCalibration.tx(id);
        int[] rates = {8, 16, 48};
        return ((base >= 4 && base <= 6) || base >= 14 ? "Screening" : "Redirect")
                + (id >= 20 ? " + RX" : "") + " · " + rates[rx] + "/" + rates[tx] + " kHz";
    }

    private void showRootAudio() {
        boolean fa = AppLocalization.isPersian();
        ItamasBridgeManager manager = ItamasBridgeManager.get(this);
        boolean enabled = manager.useSu();
        android.app.AlertDialog dialog = new android.app.AlertDialog.Builder(this)
                .setTitle(fa ? "پل صوتی با دسترسی روت" : "Root audio bridge")
                .setMessage(fa ? "روی گوشی روت‌شده، درخواست مدیر روت را تأیید کنید تا سرویس محلی تماس، پیامک و کنترل گوشی با سطح دسترسی Shell اجرا شود. نیازی به اشکال‌زدایی بی‌سیم نیست. خارج از تماس فعال کنید."
                        : "Approve the superuser request to start the local calls, SMS and device control service as Shell without wireless debugging. Switch outside a call.")
                .setPositiveButton(enabled ? (fa ? "بازگشت به ADB" : "Use ADB") : (fa ? "فعال‌سازی روت" : "Enable Root"), null)
                .setNegativeButton(fa ? "بستن" : "Close", null).show();
        android.widget.Button action = dialog.getButton(-1);
        action.setOnClickListener(v -> {
            if (manager.isDirectConnecting() || !CallRepository.callIDs().isEmpty()) {
                dialog.setMessage(fa ? "تا پایان تماس یا اتصال صبر کنید." : "Wait for the call or connection attempt to finish.");
                return;
            }
            action.setEnabled(false);
            manager.selectSu(!enabled);
            action.postDelayed(new Runnable() {
                int checks;
                public void run() {
                    if (!dialog.isShowing() || isDestroyed()) return;
                    boolean ready = manager.privilegeConnected() && manager.bridgeRunning();
                    if (manager.isDirectConnecting() || (++checks < 8 && !ready && !manager.status().startsWith("Root unavailable"))) {
                        dialog.setMessage(fa ? "در انتظار اتصال پل صوتی…" : "Connecting the audio bridge…");
                        action.postDelayed(this, 500);
                        return;
                    }
                    dialog.setMessage(ready ? manager.activePrivilegeLabel() + (fa ? " · پل صوتی فعال است" : " · Audio bridge active")
                            : (fa && !enabled ? "اتصال برقرار نشد. مجوز روت و پشتیبانی از Shell را بررسی کنید." : manager.status()));
                    action.setVisibility(View.GONE);
                }
            }, 500);
        });
    }

    private void showAudioFinder() {
        boolean fa = AppLocalization.isPersian();
        int[] order = AudioCalibration.candidates(AutomaticCallRoute.prefersOutgoingScreening());
        AudioCalibration pending = AudioCalibration.session();
        if (pending != null) {
            showAudioProgress(pending);
            return;
        }
        EditText number = new EditText(this);
        number.setInputType(android.text.InputType.TYPE_CLASS_PHONE);
        number.setHint(fa ? "شماره مخاطب آزمایش" : "Test contact number");

        number.setSingleLine();
        number.setTextDirection(View.TEXT_DIRECTION_LTR);
        int profile = order[0];
        String saved = audioRouteLabel(AudioCalibration.saved(this));
        android.app.AlertDialog dialog = new android.app.AlertDialog.Builder(this)
                .setTitle(fa ? "پیدا کردن بهترین مسیر صدا" : "Find a working audio route")
                .setMessage((fa ? "مسیر فعلی " : "Current route · ") + saved
                        + "\n" + "1 / " + order.length + "   " + audioRouteLabel(profile) + "\n\n"
                        + (fa ? "شماره یک نفر مورداعتماد را وارد کنید. پس از آماده‌سازی، از داخل iTamas آیفون با همان شماره تماس بگیرید. در همان تماس با تعرفه معمول، ابتدا صدای مخاطب و بعد میکروفون آیفون را تأیید کنید. به مخاطب بگویید دو بوق کوتاه می‌شنود. گوشی‌ها را از هم دور نگه دارید."
                        : "Enter a trusted contact’s number. After arming, call that exact number from iTamas on iPhone. Check incoming speech first, then the iPhone microphone in the same call. Normal charges may apply. Tell them to expect two short tones. Keep the phones apart."))
                .setView(number)
                .setPositiveButton(fa ? "آماده‌سازی تست" : "Arm test", null)
                .setNegativeButton(android.R.string.cancel, null)
                .setNeutralButton(fa ? "بازگشت به خودکار" : "Use automatic", (d,w) -> {
                    AudioCalibration.reset(this);
                    showPage(Page.SETTINGS);
                }).show();
        dialog.getButton(-1).setOnClickListener(v -> {
            String phone = android.telephony.PhoneNumberUtils.normalizeNumber(number.getText().toString());
            if (!phone.matches("[+]?[0-9]{7,15}") || android.telephony.PhoneNumberUtils.isEmergencyNumber(phone)) {
                number.setError(fa ? "شماره عادی مخاطب را وارد کنید" : "Enter a regular phone number");
                return;
            }
            if (!CallRepository.callIDs().isEmpty()) {
                number.setError(fa ? "اول تماس قبلی را پایان دهید" : "End the previous call first");
                return;
            }
            if (!pcmBridgeRunning() || !com.itamas.voble.VoBLEGatewayService.isPeerReady()) {
                number.setError(fa ? "پل صوتی و اتصال بلوتوث آیفون را بررسی کنید" : "Check the audio bridge and iPhone Bluetooth link");
                return;
            }
            dialog.dismiss();
            AudioCalibration armed = AudioCalibration.arm(order, phone);
            showAudioProgress(armed);
        });
    }

    private void showAudioProgress(AudioCalibration test) {
        boolean fa = AppLocalization.isPersian();
        android.app.AlertDialog dialog = new android.app.AlertDialog.Builder(this)
                .setTitle((test.step + 1) + " / " + test.order.length + "   " + audioRouteLabel(test.profile))
                .setMessage("…")
                .setPositiveButton(fa ? "تأیید" : "Confirm", null)
                .setNeutralButton(fa ? "مسیر بعدی" : "Next route", null)
                .setNegativeButton(fa ? "لغو تست" : "Cancel test", (d,w) -> AudioCalibration.cancel())
                .setCancelable(false).show();
        android.widget.Button confirm = dialog.getButton(-1);
        android.widget.Button next = dialog.getButton(-3);
        next.setOnClickListener(v -> {
            if (!test.exhaustedTx) { test.reject(); return; }
            new android.app.AlertDialog.Builder(this)
                    .setMessage(fa ? "برای ادامه، مسیر دریافت تأییدشده تغییر کند؟" : "Release the confirmed receive route and continue?")
                    .setPositiveButton(fa ? "تغییر دریافت" : "Change RX", (d,w) -> {
                        if (test.exhaustedTx) test.reject();
                    }).setNegativeButton(android.R.string.cancel, null).show();
        });
        confirm.setOnClickListener(v -> {
            if (test.switching || test.failed || AudioCalibration.session() != test) return;
            if (!test.heard && test.downFrames >= 5 && test.live()) {
                test.beginReverse();
            } else if (test.heard && test.upFrames >= 5 && (test.live() || test.ended)) {
                test.reverse = true;
                if (test.save(this)) {
                    dialog.dismiss();
                    showPage(Page.SETTINGS);
                    android.widget.Toast.makeText(this, (fa ? "برای تماس‌های ورودی و خروجی ذخیره شد · " : "Saved for incoming and outgoing calls · ")
                            + audioRouteLabel(test.profile), android.widget.Toast.LENGTH_LONG).show();
                }
            }
        });
        Runnable refresh = new Runnable() {
            @Override public void run() {
                if (!dialog.isShowing() || isDestroyed() || isFinishing()) return;
                boolean expired = AudioCalibration.session() != test;
                dialog.setTitle((test.step + 1) + " / " + test.order.length + "   " + audioRouteLabel(test.profile));
                boolean live = test.live();
                next.setEnabled(live && !test.switching);
                next.setText(test.exhaustedTx ? (fa ? "تغییر دریافت" : "Change RX")
                        : test.heard ? (fa ? "ارسال بعدی" : "Next TX") : (fa ? "مسیر بعدی" : "Next route"));
                boolean canSave = test.heard && test.upFrames >= 5 && (live || test.ended);
                confirm.setEnabled(!test.switching && !expired && !test.failed && (canSave || (!test.heard && live && test.downFrames >= 5)));
                confirm.setText(test.heard ? (fa ? "مخاطب شنید؛ ذخیره" : "Heard · Save")
                        : (fa ? "روی آیفون شنیدم" : "Heard on iPhone"));
                String message;
                if (expired) message = fa ? "زمان تست تمام شد." : "Test expired.";
                else if (test.failed) message = fa ? "مسیر دوطرفه‌ای تأیید نشد. تنظیم قبلی حفظ شد." : "No working route confirmed. Previous settings kept.";
                else if (test.ended && !canSave) message = fa ? "تماس بدون تأیید دوطرفه پایان یافت." : "Call ended before both directions were tested.";
                else if (!live && !test.ended) message = (fa ? "از iTamas آیفون با این شماره تماس بگیرید و به این صفحه برگردید.\n" : "Call from iTamas on iPhone, then return here.\n") + test.number;
                else if (test.exhaustedTx) message = fa ? "دریافت حفظ شد. حالت ارسال دیگری برای این مسیر وجود ندارد." : "Receive route held. No more transmit options on this route.";
                else if (test.switching && test.heard) message = fa ? "در حال تغییر ارسال با حفظ دریافت…" : "Changing transmit format while keeping receive audio…";
                else if (test.switching) message = fa ? "در حال آزمایش مسیر بعدی…" : "Opening audio route…";
                else if (!test.heard) message = fa ? "از مخاطب بخواهید چند ثانیه صحبت کند. اگر بوق و صدای واضح او را فقط در آیفون شنیدید، تأیید کنید." : "Ask your contact to speak for several seconds. Confirm only if you hear the tones and their voice clearly on iPhone alone.";
                else message = (fa ? "این عدد را نزدیک میکروفون آیفون بخوانید و از مخاطب بخواهید تکرار کند. فقط اگر عدد درست بود و صدای اندروید منتقل نشد، ذخیره کنید.\n" : "Read this number into the iPhone mic. Save only if the contact repeats it correctly and cannot hear the Android mic.\n") + test.challenge;
                if (live) {
                    boolean detected = test.heard ? test.upFrames >= 5 : test.downFrames >= 5;
                    message += detected ? (fa ? "\n✓ سیگنال تشخیص داده شد" : "\n✓ Signal detected")
                            : (fa ? "\nدر انتظار صدا…" : "\nWaiting for speech…");
                }
                dialog.setMessage(test.exhaustedTx || test.heard ? message : message + "\n\n" + (fa ? "اگر صدا نامناسب است، مسیر بعدی را بزنید. در صورت نبود سیگنال مسیر خودکار عوض می‌شود." : "Tap Next for poor audio. Silent routes advance automatically."));
                if (!expired && !test.failed && !test.ended) confirm.postDelayed(this, 500);
            }
        };
        confirm.post(refresh);
        dialog.setOnDismissListener(d -> confirm.removeCallbacks(refresh));
    }

    private View settingsPage() {
        LinearLayout root = pageRoot();
        int[] sectionColors = {
                Color.rgb(37, 99, 235),   // 0: Connections
                Color.rgb(16, 185, 129),  // 1: Calls & Audio
                Color.rgb(225, 29, 72),   // 2: Messages
                Color.rgb(124, 58, 237),  // 3: Agent & Permissions
                Color.rgb(6, 182, 212),   // 4: App & Support
                Color.rgb(234, 88, 12),   // 5: System Health
                Color.rgb(79, 70, 229),   // 6: Diagnostics
                Color.rgb(13, 148, 136),  // 7: Setup Guide
                Color.rgb(59, 130, 246),  // 8: App Updates
                Color.rgb(244, 63, 94),   // 9: Donate
                Color.rgb(14, 165, 233),  // 10: Support
                Color.rgb(99, 102, 241)   // 11: About
        };
        boolean fa = AppLocalization.isPersian();
        if (settingsSection == 0) settingsSection = -1;
        if (settingsSection == 2) settingsSection = 1;
        if (settingsSection < 0) {
            LinearLayout settingsHeaderRow = row();
            settingsHeaderRow.setGravity(Gravity.CENTER_VERTICAL);

            TextView settingsTitleView = label(AppLocalization.t("Settings"), 26, TEXT, Gravity.START);
            settingsTitleView.setTypeface(uiTypeface(true));
            settingsHeaderRow.addView(settingsTitleView, weighted());

            LinearLayout donateHeaderPill = new LinearLayout(this);
            donateHeaderPill.setOrientation(LinearLayout.HORIZONTAL);
            donateHeaderPill.setGravity(Gravity.CENTER_VERTICAL);
            donateHeaderPill.setPadding(dp(12), dp(7), dp(12), dp(7));
            int roseClr = Color.rgb(244, 63, 94);
            donateHeaderPill.setBackground(rounded(
                    darkMode ? Color.argb(52, 244, 63, 94) : Color.argb(24, 244, 63, 94),
                    999,
                    Color.argb(darkMode ? 130 : 100, 244, 63, 94),
                    1));
            donateHeaderPill.setClickable(true);
            donateHeaderPill.setFocusable(true);
            animateButton(donateHeaderPill);

            TextView heartIco = label("❤️", 12, roseClr, Gravity.CENTER);
            LinearLayout.LayoutParams hiLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
            hiLp.setMarginEnd(dp(6));
            donateHeaderPill.addView(heartIco, hiLp);

            TextView donatePillTxt = label(fa ? "حمایت مالی" : "Donate", 12, darkMode ? TEXT : roseClr, Gravity.CENTER);
            donatePillTxt.setTypeface(uiTypeface(true));
            donateHeaderPill.addView(donatePillTxt);

            TextView pillArrow = label(fa ? "‹" : "›", 15, roseClr, Gravity.CENTER);
            pillArrow.setTypeface(uiTypeface(true));
            LinearLayout.LayoutParams paLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
            paLp.setMarginStart(dp(5));
            donateHeaderPill.addView(pillArrow, paLp);

            donateHeaderPill.setOnClickListener(v -> {
                settingsSection = 9;
                showPage(Page.SETTINGS);
            });
            LinearLayout.LayoutParams pillLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
            pillLp.setMarginStart(dp(8));
            settingsHeaderRow.addView(donateHeaderPill, pillLp);

            root.addView(settingsHeaderRow, matchWithTop(2));

            // Live Aurora Overview Hero Card inside Settings (matches Home screen aesthetic)
            boolean settingsWlan = BridgeConnectionState.wlanConnected();
            boolean settingsBle = com.itamas.voble.VoBLEGatewayService.isAuthenticated();
            RemoteRelayClient settingsRelay = RemoteRelayClient.get(this);
            boolean settingsRemote = settingsRelay.isEnabled() && settingsRelay.isPartnerOnline();
            boolean settingsBridgeOk = settingsWlan || settingsBle || settingsRemote;
            boolean settingsPcmOk = pcmBridgeRunning();
            boolean settingsPrivOk = privilegeReady();

            int ovPrimary = settingsBridgeOk ? Color.rgb(16, 185, 129) : Color.rgb(59, 130, 246);
            int ovSecondary = settingsBridgeOk ? Color.rgb(14, 165, 233) : Color.rgb(124, 58, 237);
            HomeVisuals.AuroraAccentBanner settingsOverview = new HomeVisuals.AuroraAccentBanner(
                    this, darkMode, ovPrimary, ovSecondary);
            settingsOverview.setCornerDp(24f);
            settingsOverview.setElevation(dp(4));

            LinearLayout ovBody = new LinearLayout(this);
            ovBody.setOrientation(LinearLayout.VERTICAL);
            ovBody.setPadding(dp(15), dp(14), dp(15), dp(14));

            LinearLayout ovTopRow = row();
            ovTopRow.setGravity(Gravity.CENTER_VERTICAL);
            HomeVisuals.HomeVectorBadgeView ovIcon = new HomeVisuals.HomeVectorBadgeView(
                    this,
                    settingsBridgeOk ? HomeVisuals.HomeVectorBadgeView.ICON_CALL
                            : HomeVisuals.HomeVectorBadgeView.ICON_SYSTEM_ACCESS,
                    ovPrimary, darkMode);
            ovIcon.setActiveState(settingsBridgeOk || settingsPrivOk, ovPrimary);
            ovTopRow.addView(ovIcon, new LinearLayout.LayoutParams(dp(42), dp(42)));

            LinearLayout ovCopy = column(0);
            TextView ovTitle = label(settingsBridgeOk
                    ? (fa ? "سیستم متصل و آماده" : "System Connected & Ready")
                    : (fa ? "کنترل‌سنتر آی‌تماس" : "iTamas Control Center"), 15, TEXT, Gravity.START);
            ovTitle.setTypeface(uiTypeface(true));
            ovCopy.addView(ovTitle);

            String ovSubText;
            if (settingsBle && settingsRemote) {
                ovSubText = fa ? "اتصال دوگانه: بلوتوث + سرور ریموت" : "Dual link: Bluetooth + Remote";
            } else if (settingsRemote) {
                int rPing = settingsRelay.lastPingMs();
                ovSubText = fa
                        ? ("متصل از طریق سرور ریموت" + (rPing > 0 ? " · " + rPing + " ms" : ""))
                        : ("Connected via Remote" + (rPing > 0 ? " · " + rPing + " ms" : ""));
            } else if (settingsBle) {
                ovSubText = fa ? "متصل از طریق بلوتوث (VoBLE)" : "Connected via Bluetooth (VoBLE)";
            } else if (settingsWlan) {
                ovSubText = fa ? "متصل از طریق Wi-Fi محلی" : "Connected via Local Wi-Fi";
            } else {
                ovSubText = fa ? "مدیریت تماس، پیامک، پل صوتی و سرور ریموت" : "Manage calls, SMS, audio bridge & relay";
            }
            ovCopy.addView(label(ovSubText, 12, MUTED, Gravity.START), matchWithTop(2));
            LinearLayout.LayoutParams ovCopyLp = weighted();
            ovCopyLp.setMarginStart(dp(12));
            ovTopRow.addView(ovCopy, ovCopyLp);

            TextView verBadge = label("v" + AppInformation.version(this), 11, ovPrimary, Gravity.CENTER);
            verBadge.setTypeface(Typeface.MONOSPACE, Typeface.BOLD);
            verBadge.setTextDirection(View.TEXT_DIRECTION_LTR);
            verBadge.setPadding(dp(9), dp(4), dp(9), dp(4));
            verBadge.setBackground(rounded(
                    Color.argb(darkMode ? 44 : 24, Color.red(ovPrimary), Color.green(ovPrimary), Color.blue(ovPrimary)),
                    12,
                    Color.argb(darkMode ? 95 : 65, Color.red(ovPrimary), Color.green(ovPrimary), Color.blue(ovPrimary)),
                    1));
            ovTopRow.addView(verBadge, new LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT));
            ovBody.addView(ovTopRow);

            // 3 Live Quick-Status Pills (iPhone Link, Audio Bridge, System Access)
            LinearLayout quickPillsRow = row();
            quickPillsRow.setGravity(Gravity.CENTER_VERTICAL);
            quickPillsRow.addView(
                    settingsQuickStatusPill(fa ? "آیفون" : "iPhone", settingsBridgeOk, v -> openConnectionPage(true)),
                    weightedWithEnd(4));
            quickPillsRow.addView(
                    settingsQuickStatusPill(fa ? "پل صوتی" : "Audio", settingsPcmOk, v -> {
                        if (pcmBridgeRunning()) { settingsSection = 5; showPage(Page.SETTINGS); }
                        else DirectSetupDialog.show(this);
                    }),
                    weightedWithBoth(4));
            quickPillsRow.addView(
                    settingsQuickStatusPill(fa ? "دسترسی" : "ADB", settingsPrivOk, v -> {
                        if (privilegeReady()) { settingsSection = 5; showPage(Page.SETTINGS); }
                        else DirectSetupDialog.show(this);
                    }),
                    weightedWithStart(4));
            ovBody.addView(quickPillsRow, matchWithTop(12));

            settingsOverview.addView(ovBody, new FrameLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));
            root.addView(settingsOverview, matchWithTop(12));
            if (android.animation.ValueAnimator.areAnimatorsEnabled()) {
                settingsOverview.setAlpha(0f);
                settingsOverview.setTranslationY(dp(12));
                settingsOverview.animate().alpha(1f).translationY(0f).setDuration(280)
                        .setInterpolator(new android.view.animation.DecelerateInterpolator(1.6f)).start();
            }

            if (android.os.Build.VERSION.SDK_INT >= 33 && RuntimeMode.isStandalone(this)) {
                TextView rootAudio = tintedButton(fa ? "پل صوتی با دسترسی روت" : "Root audio bridge", sectionColors[1]);
                rootAudio.setOnClickListener(v -> showRootAudio());
                root.addView(rootAudio, matchWithTop(12));
                TextView finder = tintedButton(fa ? "پیدا کردن بهترین مسیر صدای تماس" : "Find a working call audio route", sectionColors[1]);
                finder.setOnClickListener(v -> showAudioFinder());
                root.addView(finder, matchWithTop(12));
            }
            // Pinned Notification-Bar Connection Widget Toggle + Compact Mode Card
            LinearLayout notifWidgetCard = new LinearLayout(this);
            notifWidgetCard.setOrientation(LinearLayout.VERTICAL);
            notifWidgetCard.setPadding(dp(14), dp(10), dp(14), dp(10));
            android.graphics.drawable.GradientDrawable nwBg = new android.graphics.drawable.GradientDrawable(
                    android.graphics.drawable.GradientDrawable.Orientation.TL_BR,
                    darkMode ? new int[]{Color.rgb(24, 31, 46), Color.rgb(18, 24, 36)}
                             : new int[]{Color.WHITE, Color.rgb(246, 249, 254)});
            nwBg.setCornerRadius(dp(22));
            nwBg.setStroke(dp(1), darkMode ? Color.argb(55, 148, 163, 184) : Color.argb(145, 203, 213, 225));
            notifWidgetCard.setBackground(nwBg);
            notifWidgetCard.setElevation(dp(3));

            boolean pinnedOnNow = AppConfig.pinnedWidgetEnabled(this);

            LinearLayout pinnedRow = row();
            pinnedRow.setGravity(Gravity.CENTER_VERTICAL);
            pinnedRow.setPadding(dp(2), dp(4), dp(2), dp(4));
            HomeVisuals.HomeVectorBadgeView pinnedIcon = new HomeVisuals.HomeVectorBadgeView(
                    this, HomeVisuals.HomeVectorBadgeView.ICON_AUDIO_BRIDGE, CYAN, darkMode);
            pinnedIcon.setActiveState(pinnedOnNow, pinnedOnNow ? CYAN : MUTED);
            pinnedRow.addView(pinnedIcon, new LinearLayout.LayoutParams(dp(38), dp(38)));

            LinearLayout pinnedCopy = column(0);
            TextView pinnedTitle = label(fa ? "ویجت ثابت نوتیفیکیشن‌بار" : "Pinned Notification Widget", 14, TEXT, Gravity.START);
            pinnedTitle.setTypeface(uiTypeface(true));
            pinnedCopy.addView(pinnedTitle);
            TextView pinnedSub = label(fa
                    ? "نمایش جمع‌وجور وضعیت اتصال در نوار اعلان"
                    : "Show compact connection status in the notification bar", 11, MUTED, Gravity.START);
            pinnedCopy.addView(pinnedSub, matchWithTop(2));
            LinearLayout.LayoutParams pcLp = weighted();
            pcLp.setMarginStart(dp(11));
            pcLp.setMarginEnd(dp(8));
            pinnedRow.addView(pinnedCopy, pcLp);

            Switch pinnedSwitch = new Switch(this);
            pinnedSwitch.setChecked(pinnedOnNow);
            pinnedSwitch.setThumbTintList(ColorStateList.valueOf(PRIMARY));
            pinnedRow.addView(pinnedSwitch);
            notifWidgetCard.addView(pinnedRow);

            pinnedSwitch.setOnCheckedChangeListener((btn, checked) -> {
                AppConfig.setPinnedWidgetEnabled(this, checked);
                pinnedIcon.setActiveState(checked, checked ? CYAN : MUTED);
                BridgeNotification.refreshPinnedWidgetForced(this);
                toast(checked
                        ? (fa ? "ویجت ثابت نوتیفیکیشن‌بار فعال شد" : "Pinned status widget enabled")
                        : (fa ? "ویجت نوتیفیکیشن‌بار به حالت ساده و بی‌صدا تغییر کرد" : "Switched to minimal silent notification"));
            });

            root.addView(notifWidgetCard, matchWithTop(10));
            if (android.animation.ValueAnimator.areAnimatorsEnabled()) {
                notifWidgetCard.setAlpha(0f);
                notifWidgetCard.setTranslationY(dp(12));
                notifWidgetCard.animate().alpha(1f).translationY(0f).setStartDelay(45L).setDuration(260)
                        .setInterpolator(new android.view.animation.DecelerateInterpolator(1.6f)).start();
            }

            String[] groupHeaders = fa
                    ? new String[]{"اتصالات", "بیشتر"}
                    : new String[]{"Connections", "More"};
            int[][] groupItems = {
                    {1, 4},
                    {5, 7, 6, 8, 10, 11}
            };
            int animOrder = 0;
            for (int g = 0; g < groupItems.length; g++) {
                TextView header = sectionTitle(groupHeaders[g]);
                root.addView(header, matchWithTop(g == 0 ? 12 : 18));

                LinearLayout groupCard = new LinearLayout(this);
                groupCard.setOrientation(LinearLayout.VERTICAL);
                groupCard.setPadding(dp(12), dp(6), dp(12), dp(6));
                android.graphics.drawable.GradientDrawable gBg = new android.graphics.drawable.GradientDrawable(
                        android.graphics.drawable.GradientDrawable.Orientation.TL_BR,
                        darkMode ? new int[]{Color.rgb(24, 31, 46), Color.rgb(18, 24, 36)}
                                 : new int[]{Color.WHITE, Color.rgb(246, 249, 254)});
                gBg.setCornerRadius(dp(22));
                gBg.setStroke(dp(1), darkMode ? Color.argb(50, 148, 163, 184) : Color.argb(145, 203, 213, 225));
                groupCard.setBackground(gBg);
                groupCard.setElevation(dp(3));

                int[] items = groupItems[g];
                for (int k = 0; k < items.length; k++) {
                    final int section = items[k];
                    int accent = sectionColors[section];
                    LinearLayout entry = row();
                    entry.setGravity(Gravity.CENTER_VERTICAL);
                    entry.setPadding(dp(4), dp(10), dp(4), dp(10));

                    entry.addView(new SettingsCategoryIcon(this, section, accent),
                            new LinearLayout.LayoutParams(dp(44), dp(44)));

                    LinearLayout copy = column(0);
                    TextView name = label(section == 4 ? (fa ? "سرور از راه دور" : "Remote Server")
                            : section == 7 && fa ? "راهنمای راه‌اندازی"
                            : section == 8 && fa ? "بروزرسانی برنامه"
                            : section == 9 && fa ? "حمایت مالی"
                            : section == 10 && fa ? "پشتیبانی"
                            : section == 11 && fa ? "درباره برنامه"
                            : AppLocalization.t(SETTINGS_TITLES[section]), 15, TEXT, Gravity.START);
                    name.setTypeface(uiTypeface(true));
                    copy.addView(name);
                    boolean updAvail = (section == 8 && appUpdates != null && appUpdates.hasUpdate());
                    TextView sub = label(section == 1 ? (fa ? "تماس، صدا، پل صوتی و پیامک" : "Calling, audio bridge & SMS")
                            : section == 4 ? (RemoteRelayClient.get(this).isEnabled()
                                ? (RemoteRelayClient.get(this).isPartnerOnline() ? (fa ? "متصل · آیفون آنلاین" : "Connected · iPhone online")
                                    : (RemoteRelayClient.get(this).isConnected() ? (fa ? "متصل به سرور" : "Connected to server") : (fa ? "در حال اتصال…" : "Connecting…")))
                                : (fa ? "اتصال اینترنتی جایگزین یا مکمل بلوتوث (VoBLE)" : "Internet relay instead of or alongside Bluetooth"))
                            : section == 7 && fa ? "مراحل راه‌اندازی اندروید و اتصال آیفون"
                            : section == 8 ? (appUpdates != null ? appUpdates.status() : AppLocalization.t(SETTINGS_SUMMARIES[section]))
                            : section == 9 && fa ? "حمایت داوطلبانه با هر مبلغ دلخواه"
                            : section == 10 && fa ? "کانال رسمی تلگرام و اطلاع‌رسانی iTamas"
                            : section == 11 && fa ? "معرفی گیت‌هاب پروژه، وب‌سایت رسمی و اطلاعات برنامه"
                            : AppLocalization.t(SETTINGS_SUMMARIES[section]), 12, updAvail ? PRIMARY : MUTED, Gravity.START);
                    if (updAvail) sub.setTypeface(uiTypeface(true));
                    copy.addView(sub, matchWithTop(2));

                    LinearLayout.LayoutParams nameParams = weighted();
                    nameParams.setMarginStart(dp(12));
                    entry.addView(copy, nameParams);

                    if (section == 4) {
                        RemoteRelayClient rClient = RemoteRelayClient.get(this);
                        if (rClient.isEnabled()) {
                            boolean rOnline = rClient.isPartnerOnline();
                            boolean rConn = rClient.isConnected();
                            int rPing = rClient.lastPingMs();
                            int rClr = rOnline ? PRIMARY : (rConn ? WARNING : DANGER);
                            String rTxt = rOnline
                                    ? (rPing > 0 ? rPing + " ms" : (fa ? "متصل" : "Live"))
                                    : (rConn ? (fa ? "آماده" : "Ready") : (fa ? "قطع" : "Off"));
                            LinearLayout rPill = settingsRowStatusPill(rTxt, rOnline || rConn, rClr);
                            LinearLayout.LayoutParams rpLp = new LinearLayout.LayoutParams(
                                    ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
                            rpLp.setMarginEnd(dp(4));
                            entry.addView(rPill, rpLp);
                        }
                    } else if (section == 5) {
                        boolean healthAllOk = pcmBridgeRunning() && privilegeReady();
                        LinearLayout hPill = settingsRowStatusPill(
                                unifiedHealthLabel(healthAllOk), healthAllOk, healthAllOk ? PRIMARY : DANGER);
                        LinearLayout.LayoutParams hpLp = new LinearLayout.LayoutParams(
                                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
                        hpLp.setMarginEnd(dp(4));
                        entry.addView(hPill, hpLp);
                    } else if (updAvail) {
                        TextView newTag = label(fa ? "جدید" : "NEW", 10, Color.WHITE, Gravity.CENTER);
                        newTag.setTypeface(uiTypeface(true));
                        newTag.setPadding(dp(8), dp(3), dp(8), dp(3));
                        newTag.setBackground(rounded(PRIMARY, 999, 0, 0));
                        LinearLayout.LayoutParams ntLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
                        ntLp.setMarginEnd(dp(4));
                        entry.addView(newTag, ntLp);
                    }

                    TextView chevron = label(fa ? "‹" : "›", 22, accent, Gravity.CENTER);
                    chevron.setTypeface(uiTypeface(true));
                    entry.addView(chevron, new LinearLayout.LayoutParams(dp(24), dp(40)));

                    entry.setClickable(true);
                    entry.setFocusable(true);
                    animateButton(entry);
                    entry.setOnClickListener(v -> {
                        if (section == 6) {
                            settingsSection = -1;
                            showPage(Page.DEBUG);
                        } else {
                            settingsSection = section;
                            showPage(Page.SETTINGS);
                            if (section == 8 && appUpdates != null && appUpdates.latestRelease() == null && !appUpdates.isChecking()) {
                                appUpdates.check(false);
                            }
                        }
                    });
                    groupCard.addView(entry);
                    if (k < items.length - 1) {
                        View div = new View(this);
                        div.setBackgroundColor(BORDER);
                        LinearLayout.LayoutParams divLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(1));
                        divLp.setMarginStart(dp(56));
                        groupCard.addView(div, divLp);
                    }
                }
                root.addView(groupCard, matchWithTop(8));
                if (android.animation.ValueAnimator.areAnimatorsEnabled()) {
                    groupCard.setAlpha(0f);
                    groupCard.setTranslationY(dp(12));
                    groupCard.animate().alpha(1f).translationY(0f).setDuration(250)
                            .setStartDelay(animOrder * 65L).start();
                }
                animOrder++;
            }
            TextView copyrightFooter = label(
                    "iTamas * All rights reserved by ReZa Kh (RKh)",
                    12, MUTED, Gravity.CENTER);
            copyrightFooter.setTextDirection(View.TEXT_DIRECTION_LTR);
            copyrightFooter.setLayoutDirection(View.LAYOUT_DIRECTION_LTR);
            copyrightFooter.setTypeface(Typeface.DEFAULT);
            copyrightFooter.setPadding(dp(8), dp(14), dp(8), dp(2));
            root.addView(copyrightFooter, matchWithTop(14));
            TextView versionFooter = label(
                    "v" + AppInformation.version(this),
                    11, MUTED, Gravity.CENTER);
            versionFooter.setTextDirection(View.TEXT_DIRECTION_LTR);
            versionFooter.setLayoutDirection(View.LAYOUT_DIRECTION_LTR);
            versionFooter.setTypeface(Typeface.DEFAULT);
            versionFooter.setPadding(dp(8), dp(4), dp(8), dp(6));
            root.addView(versionFooter, matchWithTop(2));

            // Official Telegram Channel & GitHub links under version number
            LinearLayout footerSocialRow = row();
            footerSocialRow.setGravity(Gravity.CENTER);
            footerSocialRow.setLayoutDirection(View.LAYOUT_DIRECTION_LTR);
            footerSocialRow.setPadding(dp(4), dp(2), dp(4), dp(12));

            int tgBlue = Color.rgb(14, 165, 233);
            LinearLayout tgChip = new LinearLayout(this);
            tgChip.setOrientation(LinearLayout.HORIZONTAL);
            tgChip.setGravity(Gravity.CENTER_VERTICAL);
            tgChip.setLayoutDirection(View.LAYOUT_DIRECTION_LTR);
            tgChip.setPadding(dp(10), dp(6), dp(12), dp(6));
            tgChip.setBackground(rounded(
                    darkMode ? Color.argb(38, 14, 165, 233) : Color.argb(18, 14, 165, 233),
                    999, Color.argb(darkMode ? 95 : 80, 56, 189, 248), 1));
            tgChip.setClickable(true);
            tgChip.setFocusable(true);
            animateButton(tgChip);
            tgChip.addView(new MiniSocialIconView(this, MiniSocialIconView.ICON_TELEGRAM, tgBlue),
                    new LinearLayout.LayoutParams(dp(16), dp(16)));
            String tgFooterLabel = DonationManager.TELEGRAM_CHANNEL_ID.startsWith("@")
                    ? DonationManager.TELEGRAM_CHANNEL_ID.substring(1)
                    : DonationManager.TELEGRAM_CHANNEL_ID;
            TextView tgChipTxt = label(tgFooterLabel, 11, darkMode ? Color.rgb(125, 211, 252) : Color.rgb(2, 132, 199), Gravity.CENTER);
            tgChipTxt.setTypeface(Typeface.MONOSPACE, Typeface.BOLD);
            tgChipTxt.setSingleLine(true);
            LinearLayout.LayoutParams tgTxtLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
            tgTxtLp.leftMargin = dp(6);
            tgChip.addView(tgChipTxt, tgTxtLp);
            tgChip.setOnClickListener(v -> openProjectURL(DonationManager.TELEGRAM_CHANNEL_URL));

            int ghTint = darkMode ? Color.rgb(226, 232, 240) : Color.rgb(30, 41, 59);
            LinearLayout ghChip = new LinearLayout(this);
            ghChip.setOrientation(LinearLayout.HORIZONTAL);
            ghChip.setGravity(Gravity.CENTER_VERTICAL);
            ghChip.setLayoutDirection(View.LAYOUT_DIRECTION_LTR);
            ghChip.setPadding(dp(10), dp(6), dp(12), dp(6));
            ghChip.setBackground(rounded(
                    darkMode ? Color.argb(36, 148, 163, 184) : Color.argb(16, 15, 23, 42),
                    999, Color.argb(darkMode ? 85 : 70, 148, 163, 184), 1));
            ghChip.setClickable(true);
            ghChip.setFocusable(true);
            animateButton(ghChip);
            ghChip.addView(new MiniSocialIconView(this, MiniSocialIconView.ICON_GITHUB, ghTint),
                    new LinearLayout.LayoutParams(dp(16), dp(16)));
            TextView ghChipTxt = label("rezakhosh78/iTamas", 11, ghTint, Gravity.CENTER);
            ghChipTxt.setTypeface(Typeface.MONOSPACE, Typeface.BOLD);
            ghChipTxt.setSingleLine(true);
            LinearLayout.LayoutParams ghTxtLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
            ghTxtLp.leftMargin = dp(6);
            ghChip.addView(ghChipTxt, ghTxtLp);
            ghChip.setOnClickListener(v -> openProjectURL(DonationManager.GITHUB_URL));

            LinearLayout.LayoutParams chipLp1 = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
            chipLp1.rightMargin = dp(8);
            footerSocialRow.addView(tgChip, chipLp1);
            footerSocialRow.addView(ghChip, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT));
            root.addView(footerSocialRow, matchWithTop(4));
            return scroll(root);
        }
        String currentSecTitle = settingsSection == 4 ? (fa ? "سرور از راه دور" : "Remote Server")
                : fa && settingsSection == 7
                ? "راهنمای راه‌اندازی" : fa && settingsSection == 8
                ? "بروزرسانی برنامه" : fa && settingsSection == 9
                ? "حمایت مالی" : fa && settingsSection == 10
                ? "پشتیبانی" : fa && settingsSection == 11
                ? "درباره برنامه" : AppLocalization.t(SETTINGS_TITLES[settingsSection]);
        root.addView(settingsSubpageHeader(currentSecTitle));
        // Modern Aurora hero banner for subsections without their own custom Aurora hero card
        if (settingsSection != 5 && settingsSection != 7 && settingsSection != 8
                && settingsSection != 9 && settingsSection != 10 && settingsSection != 11) {
            int secAccent = sectionColors[settingsSection % sectionColors.length];
            int secSecondary = sectionColors[(settingsSection + 2) % sectionColors.length];
            HomeVisuals.AuroraAccentBanner auroraBanner = new HomeVisuals.AuroraAccentBanner(
                    this, darkMode, secAccent, secSecondary);
            auroraBanner.setCornerDp(24f);
            auroraBanner.setElevation(dp(4));

            LinearLayout banner = new LinearLayout(this);
            banner.setOrientation(LinearLayout.HORIZONTAL);
            banner.setGravity(Gravity.CENTER_VERTICAL);
            banner.setPadding(dp(15), dp(15), dp(15), dp(15));
            banner.addView(new SettingsCategoryIcon(this, settingsSection, secAccent),
                    new LinearLayout.LayoutParams(dp(50), dp(50)));
            LinearLayout bCopy = column(0);
            TextView bTitle = label(currentSecTitle, 16, TEXT, Gravity.START);
            bTitle.setTypeface(uiTypeface(true));
            bCopy.addView(bTitle);
            String secSub = settingsSection == 1 ? (fa ? "تنظیمات تماس، پل صوتی و پیامک" : "Calling, audio bridge & SMS settings")
                    : settingsSection == 4 ? (fa ? "ارتباط امن اینترنتی بین اندروید و آیفون (AES-256-GCM)" : "Encrypted internet bridge between Android and iPhone")
                    : settingsSection == 9 && fa ? "حمایت داوطلبانه با هر مبلغ دلخواه"
                    : settingsSection == 10 && fa ? "کانال رسمی تلگرام iTamas"
                    : settingsSection == 11 && fa ? "معرفی پروژه، گیت‌هاب و وب‌سایت رسمی"
                    : AppLocalization.t(SETTINGS_SUMMARIES[settingsSection]);
            bCopy.addView(label(secSub, 12, MUTED, Gravity.START), matchWithTop(2));
            LinearLayout.LayoutParams bLp = new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1);
            bLp.setMarginStart(dp(12));
            banner.addView(bCopy, bLp);
            auroraBanner.addView(banner, new FrameLayout.LayoutParams(
                    ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));
            root.addView(auroraBanner, matchWithTop(10));
            if (android.animation.ValueAnimator.areAnimatorsEnabled()) {
                auroraBanner.setAlpha(0f);
                auroraBanner.setTranslationY(dp(10));
                auroraBanner.animate().alpha(1f).translationY(0f).setDuration(260)
                        .setInterpolator(new android.view.animation.DecelerateInterpolator(1.6f)).start();
            }
        }
        boolean standaloneRuntime = RuntimeMode.isStandalone(this);
        if (settingsSection == 5) systemHealthSection(root);
        if (settingsSection == 7) setupGuide(root, standaloneRuntime);
        if (settingsSection == 1) {
        // Card 1: Calling SIM & Default Phone App
        root.addView(sectionTitle(AppLocalization.t("Default Calling SIM")), matchWithTop(16));
        LinearLayout callAccountCard = card(SURFACE, 22);
        callAccountCard.setOrientation(LinearLayout.VERTICAL);
        callAccountCard.setPadding(dp(16), dp(16), dp(16), dp(16));
        DefaultCallAccount.Snapshot accounts = DefaultCallAccount.snapshot(this);
        String accountKey = DefaultCallAccount.selectedKey(this);
        boolean available = accountKey.isEmpty() || accounts.accounts().stream()
                .anyMatch(account -> account.key().equals(accountKey));

        LinearLayout simHead = row();
        simHead.setGravity(Gravity.CENTER_VERTICAL);
        HomeVisuals.HomeVectorBadgeView simBadgeIcon = new HomeVisuals.HomeVectorBadgeView(
                this, HomeVisuals.HomeVectorBadgeView.ICON_SIM, available ? PRIMARY : WARNING, darkMode);
        simBadgeIcon.setActiveState(available, available ? PRIMARY : WARNING);
        simHead.addView(simBadgeIcon, new LinearLayout.LayoutParams(dp(38), dp(38)));
        LinearLayout simHeadCopy = column(0);
        TextView simSelTitle = label(DefaultCallAccount.selectedLabel(this)
                + (available ? "" : AppLocalization.t(" · Not currently available")), 14, available ? TEXT : WARNING, Gravity.START);
        simSelTitle.setTypeface(uiTypeface(true));
        simHeadCopy.addView(simSelTitle);
        simHeadCopy.addView(label(AppLocalization.t("Choose a SIM for iTamas calls. "), 11, MUTED, Gravity.START), matchWithTop(2));
        LinearLayout.LayoutParams shLp = weighted();
        shLp.setMarginStart(dp(11));
        simHead.addView(simHeadCopy, shLp);
        callAccountCard.addView(simHead);

        if (!accounts.error().isEmpty()) {
            callAccountCard.addView(description(accounts.error()), matchWithTop(8));
        } else if (accounts.accounts().isEmpty()) {
            callAccountCard.addView(description(AppLocalization.t("No cellular calling card enabled")), matchWithTop(8));
        }

        // Balanced 2-button row for SIM selection & Default Phone app
        LinearLayout simBtns = row();
        TextView chooseAccount = tintedButton(fa ? "انتخاب سیم‌کارت" : "Select SIM", PRIMARY);
        chooseAccount.setOnClickListener(ignored -> chooseDefaultCallAccount());
        TextView systemPhone = tintedButton(fa ? "اپ تلفن پیش‌فرض" : "Default Phone App", BLUE);
        systemPhone.setOnClickListener(ignored -> openDefaultAppsSettings());
        simBtns.addView(chooseAccount, weightedWithEnd(5));
        simBtns.addView(systemPhone, weightedWithStart(5));
        callAccountCard.addView(simBtns, matchWithTop(12));

        if (checkSelfPermission(Manifest.permission.READ_PHONE_STATE) != PackageManager.PERMISSION_GRANTED) {
            TextView grantAccountPermission = tintedButton(AppLocalization.t("Authorize Reading Call Card"), WARNING);
            grantAccountPermission.setOnClickListener(ignored -> requestPermissions(
                    new String[] {Manifest.permission.READ_PHONE_STATE}, CALL_ACCOUNT_PERMISSION_REQUEST));
            callAccountCard.addView(grantAccountPermission, matchWithTop(8));
        }
        root.addView(callAccountCard, matchWithTop(8));

        // Card 2: Call Audio Bridge Setup & Offline Port 5555
        root.addView(sectionTitle(AppLocalization.t("Call audio access")), matchWithTop(20));
        LinearLayout itamasCard = card(SURFACE, 22);
        itamasCard.setOrientation(LinearLayout.VERTICAL);
        itamasCard.setPadding(dp(16), dp(16), dp(16), dp(16));

        itamasStatus = label("", 13, MUTED, Gravity.START);
        itamasStatus.setTypeface(uiTypeface(true));
        itamasCard.addView(itamasStatus);

        HomeVisuals.ShimmerActionButton directSetup = shimmerCtaButton(
                AppLocalization.t("Audio bridge setup"), pcmBridgeRunning());
        directSetup.setOnClickListener(v -> DirectSetupDialog.show(this));
        itamasCard.addView(directSetup, matchWithTop(12));

        View audioDiv = new View(this);
        audioDiv.setBackgroundColor(BORDER);
        LinearLayout.LayoutParams adLp = matchWithTop(14);
        adLp.height = dp(1);
        itamasCard.addView(audioDiv, adLp);

        LinearLayout offlineRow = row();
        offlineRow.setGravity(Gravity.CENTER_VERTICAL);
        offlineRow.setPadding(dp(2), dp(12), dp(2), dp(2));
        LinearLayout offlineCopy = column(0);
        TextView offlineTitle = label(fa ? "راه افتادن صدای تماس حتی بدون وای‌فای"
                : "Start call audio even without Wi-Fi", 14, TEXT, Gravity.START);
        offlineTitle.setTypeface(uiTypeface(true));
        offlineCopy.addView(offlineTitle);
        offlineCopy.addView(label(fa ? "باز کردن پورت ۵۵۵۵ برای adb تا روشن و خاموش شدن بعدی"
                : "Open ADB port 5555 until the next reboot", 11, MUTED, Gravity.START), matchWithTop(2));
        offlineRow.addView(offlineCopy, weighted());
        Switch offlineSwitch = new Switch(this);
        boolean offlineEnabled = getSharedPreferences("direct_adb", MODE_PRIVATE).getBoolean("offline_tcpip_5555", true);
        offlineSwitch.setChecked(offlineEnabled);
        offlineSwitch.setThumbTintList(ColorStateList.valueOf(PRIMARY));
        offlineSwitch.setOnClickListener(v -> {
            boolean wantOn = offlineSwitch.isChecked();
            if (wantOn) {
                offlineSwitch.setChecked(false);
                showOfflineAudioPortDialog(offlineSwitch);
            } else {
                getSharedPreferences("direct_adb", MODE_PRIVATE).edit()
                        .putBoolean("offline_tcpip_5555", false).apply();
                toast(fa ? "پورت ۵۵۵۵ در روشن و خاموش شدن بعدی بسته می‌شود"
                         : "Port 5555 will close on the next reboot");
            }
        });
        offlineRow.addView(offlineSwitch);
        itamasCard.addView(offlineRow);
        root.addView(itamasCard, matchWithTop(8));

        // Card 3: Call Volume & Microphone Mute Policy
        root.addView(sectionTitle(AppLocalization.t("Remote call volume and native sound")), matchWithTop(20));
        LinearLayout volumeCard = card(SURFACE, 22);
        volumeCard.setOrientation(LinearLayout.VERTICAL);
        volumeCard.setPadding(dp(16), dp(16), dp(16), dp(16));
        volumeCard.addView(description(AppLocalization.t("Controls call volume while sending audio to iPhone.")));
        RadioGroup volumeChoices = new RadioGroup(this);
        String[] volumeKeys = {"mute", "minimum"};
        String[] volumeLabels = {
                fa ? "قطع کامل صدای اندروید" : "Mute Android speaker completely",
                fa ? "حداقل صدای ممکن (در صورت قطع صدای طرف مقابل)" : "Minimum nonzero volume (if remote audio cuts out)"
        };
        java.util.Map<Integer, String> volumeIDs = new java.util.HashMap<>();
        String currentVolumeSelection = AppConfig.callAudioVolumeSelection(this);
        for (int index = 0; index < volumeKeys.length; index++) {
            RadioButton option = new RadioButton(this);
            option.setId(View.generateViewId());
            option.setText(volumeLabels[index]);
            option.setTextColor(TEXT);
            option.setTextSize(13);
            option.setTypeface(uiTypeface(false));
            option.setPadding(dp(6), dp(8), dp(6), dp(8));
            option.setButtonTintList(ColorStateList.valueOf(PRIMARY));
            volumeIDs.put(option.getId(), volumeKeys[index]);
            volumeChoices.addView(option);
            if (volumeKeys[index].equals(currentVolumeSelection)) option.setChecked(true);
        }
        TextView volumeExplanation = description(callAudioVolumeExplanation());
        volumeChoices.setOnCheckedChangeListener((group, id) -> {
            String choice = volumeIDs.get(id);
            if (choice == null) return;
            AppConfig.setCallAudioVolumeSelection(this, choice);
            ItamasBridgeManager.get(this).refreshCallAudioVolumePolicy();
            volumeExplanation.setText(callAudioVolumeExplanation());
            toast(AppLocalization.t("Volume preferences saved and are being applied"));
        });
        volumeCard.addView(volumeChoices, matchWithTop(8));
        volumeCard.addView(volumeExplanation, matchWithTop(6));

        View micDiv = new View(this);
        micDiv.setBackgroundColor(BORDER);
        LinearLayout.LayoutParams mdvLp = matchWithTop(14);
        mdvLp.bottomMargin = dp(12);
        mdvLp.height = dp(1);
        volumeCard.addView(micDiv, mdvLp);

        LinearLayout micMuteRow = row();
        micMuteRow.setGravity(Gravity.CENTER_VERTICAL);
        HomeVisuals.HomeVectorBadgeView micIcon = new HomeVisuals.HomeVectorBadgeView(
                this, HomeVisuals.HomeVectorBadgeView.ICON_CALL, Color.rgb(99, 102, 241), darkMode);
        micIcon.setActiveState(true, Color.rgb(99, 102, 241));
        micMuteRow.addView(micIcon, new LinearLayout.LayoutParams(dp(40), dp(40)));
        TextView micDesc = label(fa
                ? "هنگام اتصال صدای آیفون، میکروفون اندروید را بی‌صدا کن. در اندروید ۱۳ به بالا پس از اتصال، جداسازی صدا به پشتیبانی گوشی بستگی دارد."
                : "Mute the Android microphone while iPhone audio connects. On Android 13 and later, isolation after connection depends on device support.",
                12, TEXT, Gravity.START);
        micDesc.setLineSpacing(dp(3), 1f);
        LinearLayout.LayoutParams mdLp = new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1);
        mdLp.setMarginStart(dp(11));
        mdLp.setMarginEnd(dp(10));
        micMuteRow.addView(micDesc, mdLp);
        Switch micSwitch = new Switch(this);
        micSwitch.setChecked(getSharedPreferences("call_audio_prefs", MODE_PRIVATE)
                .getBoolean("mute_android_mic_on_remote_call", true));
        micSwitch.setThumbTintList(ColorStateList.valueOf(PRIMARY));
        micSwitch.setOnCheckedChangeListener((ignored, enabled) -> {
            getSharedPreferences("call_audio_prefs", MODE_PRIVATE).edit()
                    .putBoolean("mute_android_mic_on_remote_call", enabled).apply();
            iTamasInCallService.refreshAudioPolicy();
        });
        micMuteRow.addView(micSwitch);
        volumeCard.addView(micMuteRow);
        if (Build.VERSION.SDK_INT >= 33 && RuntimeMode.isStandalone(this)) {
            volumeCard.addView(description(fa
                    ? "انتخاب خودکار مسیر صدا فعال است. برنامه مسیر مناسب تماس‌های ورودی و خروجی را برای این گوشی و نسخهٔ سیستم‌عامل جداگانه به خاطر می‌سپارد. در صورت نیاز و پشتیبانی گوشی، مسیر جایگزین را امتحان می‌کند."
                    : "Automatic audio routing is on. The app remembers working routes separately for incoming and outgoing calls on this system build and tries the alternate route when supported."), matchWithTop(12));
        }
        root.addView(volumeCard, matchWithTop(8));

        // Card 4: Incoming Call Full-Screen Display Mode on Android
        root.addView(sectionTitle(fa
                ? "نمایش صفحه ورودی تماس در اندروید"
                : "Incoming call screen on Android"), matchWithTop(20));
        LinearLayout incomingScreenCard = card(SURFACE, 22);
        incomingScreenCard.setOrientation(LinearLayout.VERTICAL);
        incomingScreenCard.setPadding(dp(16), dp(16), dp(16), dp(16));
        incomingScreenCard.addView(description(fa
                ? "مشخص کنید هنگام دریافت تماس ورودی، صفحه کامل پاسخ و رد تماس روی گوشی اندروید چه زمانی نمایش داده شود:"
                : "Choose when the full-screen answer/reject call screen appears on this Android phone for incoming calls:"));
        RadioGroup incomingScreenChoices = new RadioGroup(this);
        String[] incomingScreenKeys = {
                AppConfig.INCOMING_SCREEN_ALWAYS,
                AppConfig.INCOMING_SCREEN_LOCKSCREEN_ONLY,
                AppConfig.INCOMING_SCREEN_OFF
        };
        String[] incomingScreenLabels = {
                fa ? "روشن کامل (همیشه نمایش داده شود)" : "Always (show full-screen)",
                fa ? "فقط در صفحه قفل (وقتی صفحه خاموش یا قفل است)" : "Lock screen / screen off only",
                fa ? "خاموش (صفحه ورودی تماس نمایش داده نشود)" : "Off (do not show incoming screen)"
        };
        java.util.Map<Integer, String> incomingScreenIDs = new java.util.HashMap<>();
        String currentIncomingScreenMode = AppConfig.incomingCallScreenMode(this);
        for (int index = 0; index < incomingScreenKeys.length; index++) {
            RadioButton option = new RadioButton(this);
            option.setId(View.generateViewId());
            option.setText(incomingScreenLabels[index]);
            option.setTextColor(TEXT);
            option.setTextSize(13);
            option.setTypeface(uiTypeface(false));
            option.setPadding(dp(6), dp(8), dp(6), dp(8));
            option.setButtonTintList(ColorStateList.valueOf(PRIMARY));
            incomingScreenIDs.put(option.getId(), incomingScreenKeys[index]);
            incomingScreenChoices.addView(option);
            if (incomingScreenKeys[index].equals(currentIncomingScreenMode)) option.setChecked(true);
        }
        incomingScreenChoices.setOnCheckedChangeListener((group, id) -> {
            String choice = incomingScreenIDs.get(id);
            if (choice == null) return;
            AppConfig.setIncomingCallScreenMode(this, choice);
            toast(fa ? "تنظیم نمایش صفحه ورودی تماس ذخیره شد" : "Incoming call screen preference saved");
        });
        incomingScreenCard.addView(incomingScreenChoices, matchWithTop(8));
        root.addView(incomingScreenCard, matchWithTop(8));

        // Card 4b: Keep Screen Off in Calls
        LinearLayout keepScreenOffCard = card(SURFACE, 22);
        keepScreenOffCard.setOrientation(LinearLayout.VERTICAL);
        keepScreenOffCard.setPadding(dp(16), dp(14), dp(16), dp(14));
        LinearLayout keepScreenOffRow = row();
        keepScreenOffRow.setGravity(Gravity.CENTER_VERTICAL);
        LinearLayout keepScreenOffCopy = column(0);
        TextView keepScreenOffTitle = label(fa
                ? "خاموش نگه داشتن صفحه هنگام تماس"
                : "Keep Screen Off in Calls", 14, TEXT, Gravity.START);
        keepScreenOffTitle.setTypeface(uiTypeface(true));
        keepScreenOffCopy.addView(keepScreenOffTitle);
        TextView keepScreenOffDesc = description(fa
                ? "وقتی تماسی صفحه گوشی اندروید را در کیف یا جیب روشن می‌کند، iTamas دوباره صفحه را خاموش می‌کند تا چیزی به‌اشتباه لمس نشود. در حالت خاموش: صفحه روشن می‌ماند."
                : "When a call wakes the Android phone in your bag or pocket, iTamas turns its screen off again so nothing is tapped by mistake. Off: its screen stays on.");
        keepScreenOffCopy.addView(keepScreenOffDesc, matchWithTop(4));
        LinearLayout.LayoutParams ksoCopyLp = weighted();
        ksoCopyLp.setMarginEnd(dp(10));
        keepScreenOffRow.addView(keepScreenOffCopy, ksoCopyLp);

        Switch keepScreenOffSwitch = new Switch(this);
        keepScreenOffSwitch.setChecked(AppConfig.keepScreenOffInCalls(this));
        keepScreenOffSwitch.setOnCheckedChangeListener((btn, isChecked) -> {
            AppConfig.setKeepScreenOffInCalls(this, isChecked);
            toast(fa
                    ? (isChecked ? "خاموش نگه داشتن صفحه هنگام تماس فعال شد" : "خاموش نگه داشتن صفحه هنگام تماس غیرفعال شد")
                    : (isChecked ? "Keep Screen Off in Calls enabled" : "Keep Screen Off in Calls disabled"));
        });
        keepScreenOffRow.addView(keepScreenOffSwitch);
        keepScreenOffCard.addView(keepScreenOffRow);
        root.addView(keepScreenOffCard, matchWithTop(8));

        // A Doze exemption and the per-UID background restriction are independent.
        if (!backgroundReady() || powerFamily() != BackgroundAccessPolicy.Family.OTHER) {
            LinearLayout batteryWarnCard = card(SURFACE, 22);
            batteryWarnCard.setOrientation(LinearLayout.VERTICAL);
            batteryWarnCard.setPadding(dp(16), dp(16), dp(16), dp(16));
            int warnAccent = backgroundReady() ? PRIMARY : Color.rgb(239, 68, 68);
            TextView warnTitle = label(fa
                    ? "وضعیت فعالیت پس‌زمینه"
                    : "Background activity status",
                    14, warnAccent, Gravity.START);
            warnTitle.setTypeface(uiTypeface(true));
            batteryWarnCard.addView(warnTitle);
            batteryWarnCard.addView(description(backgroundSummary()), matchWithTop(6));
            TextView allowBackground = primaryButton(fa ? "رفع محدودیت با ADB" : "Allow via ADB", PRIMARY);
            allowBackground.setOnClickListener(v -> offerBackgroundAccess());
            if (!backgroundReady() || powerFamily() == BackgroundAccessPolicy.Family.XIAOMI)
                batteryWarnCard.addView(allowBackground, matchWithTop(10));
            if (powerFamily() != BackgroundAccessPolicy.Family.OTHER) {
                batteryWarnCard.addView(description(vendorGuide(fa)), matchWithTop(8));
                TextView vendor = primaryButton(fa ? "تنظیمات اختصاصی گوشی" : "Device-specific settings", PRIMARY);
                vendor.setOnClickListener(v -> openDevicePowerSettings());
                batteryWarnCard.addView(vendor, matchWithTop(10));
            }
            TextView openBatteryBtn = primaryButton(
                    fa ? "باز کردن تنظیمات باتری" : "Open Battery Settings",
                    warnAccent);
            openBatteryBtn.setOnClickListener(v -> {
                Intent intent = new Intent(android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                        Uri.parse("package:" + getPackageName()));
                intent.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
                try {
                    startActivity(intent);
                } catch (Exception ignored) {
                    try {
                        Intent fallback = new Intent(android.provider.Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS);
                        fallback.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK);
                        startActivity(fallback);
                    } catch (Exception ignored2) { }
                }
            });
            batteryWarnCard.addView(openBatteryBtn, matchWithTop(10));
            root.addView(batteryWarnCard, matchWithTop(14));
        }

        // Card 4: Unified SMS & Fallback Card (merged cleanly into Calls & Audio!)
        root.addView(sectionTitle(AppLocalization.t("SMS Inbox Fallback")), matchWithTop(20));
        LinearLayout smsCard = card(SURFACE, 22);
        smsCard.setOrientation(LinearLayout.VERTICAL);
        smsCard.setPadding(dp(16), dp(16), dp(16), dp(16));
        boolean inboxGranted = checkSelfPermission(Manifest.permission.READ_SMS)
                == PackageManager.PERMISSION_GRANTED;

        LinearLayout smsHead = row();
        smsHead.setGravity(Gravity.CENTER_VERTICAL);
        HomeVisuals.HomeVectorBadgeView smsBadgeIcon = new HomeVisuals.HomeVectorBadgeView(
                this, HomeVisuals.HomeVectorBadgeView.ICON_SMS, inboxGranted ? PRIMARY : WARNING, darkMode);
        smsBadgeIcon.setActiveState(inboxGranted, inboxGranted ? PRIMARY : WARNING);
        smsHead.addView(smsBadgeIcon, new LinearLayout.LayoutParams(dp(38), dp(38)));
        LinearLayout smsHeadCopy = column(0);
        TextView smsStatusTitle = label(inboxGranted
                ? AppLocalization.t("Permission granted · Only scans newly received messages")
                : AppLocalization.t("Permission not granted · Continues receiving SMS broadcasts"),
                13, TEXT, Gravity.START);
        smsStatusTitle.setTypeface(uiTypeface(true));
        smsHeadCopy.addView(smsStatusTitle);
        smsHeadCopy.addView(label(AppLocalization.t("Optional permissions; used to refill new text messages when broadcast is not delivered."),
                11, MUTED, Gravity.START), matchWithTop(2));
        LinearLayout.LayoutParams smsHp = weighted();
        smsHp.setMarginStart(dp(11));
        smsHead.addView(smsHeadCopy, smsHp);
        smsCard.addView(smsHead);

        LinearLayout smsBtns = row();
        if (!inboxGranted) {
            TextView permissionAction = tintedButton(AppLocalization.t("Allow SMS access"), PRIMARY);
            permissionAction.setOnClickListener(ignored -> requestPermissions(
                    new String[]{Manifest.permission.READ_SMS, Manifest.permission.RECEIVE_SMS, Manifest.permission.SEND_SMS},
                    OPTIONAL_SMS_REQUEST));
            smsBtns.addView(permissionAction, weightedWithEnd(5));
        }
        TextView smsLogsBtn = tintedButton(AppLocalization.t("SMS logs"), BLUE);
        smsLogsBtn.setOnClickListener(ignored -> {
            activeDebugFilter = "SMS";
            showPage(Page.DEBUG);
        });
        smsBtns.addView(smsLogsBtn, inboxGranted ? weighted() : weightedWithStart(5));
        smsCard.addView(smsBtns, matchWithTop(12));
        root.addView(smsCard, matchWithTop(8));
        }
        if (settingsSection == 3) {
            appendAgentAndPermissionsSection(root);
        }
        if (settingsSection == 4) {
            RemoteRelayClient relay = RemoteRelayClient.get(this);
            boolean relayOn = relay.isEnabled();
            boolean relayConnected = relay.isConnected();
            boolean iphoneOnline = relay.isPartnerOnline();

            // Live Status Card with LiveStatusOrbView
            LinearLayout statusCard = card(SURFACE, 22);
            statusCard.setOrientation(LinearLayout.VERTICAL);
            statusCard.setPadding(dp(16), dp(16), dp(16), dp(16));
            LinearLayout stHead = row();
            stHead.setGravity(Gravity.CENTER_VERTICAL);
            HomeVisuals.LiveStatusOrbView stOrb = new HomeVisuals.LiveStatusOrbView(this);
            LinearLayout.LayoutParams stOrbLp = new LinearLayout.LayoutParams(dp(14), dp(14));
            stOrbLp.setMarginEnd(dp(8));
            stHead.addView(stOrb, stOrbLp);
            TextView stTitle = label("", 15, MUTED, Gravity.START);
            stTitle.setTypeface(uiTypeface(true));
            stHead.addView(stTitle, weighted());
            statusCard.addView(stHead);

            TextView stRoute = label("", 12, MUTED, Gravity.START);
            statusCard.addView(stRoute, matchWithTop(6));

            TextView stErr = label("", 12, DANGER, Gravity.START);
            statusCard.addView(stErr, matchWithTop(4));

            statusCard.addView(description(fa
                    ? "با فعال‌سازی سرور از راه دور (سرور مجازی VPS یا ورکر کلادفلر)، می‌توانید تماس صوتی، پیامک، آنتن و کنترل شبکه را از هر فاصله‌ای روی اینترنت بین اندروید و آیفون منتقل کنید (رمزنگاری سرتاسری AES-256-GCM)."
                    : "Enable Remote Server (VPS or Cloudflare Worker) to bridge voice calls, SMS, live metrics, and network controls over the internet with AES-256-GCM end-to-end encryption."), matchWithTop(6));

            TextView disconnectBtn = tintedButton(fa ? "قطع اتصال از سرور" : "Disconnect", DANGER);
            disconnectBtn.setOnClickListener(v -> {
                relay.disconnect();
                Toast.makeText(this, fa ? "اتصال سرور از راه دور قطع شد" : "Remote server disconnected", Toast.LENGTH_SHORT).show();
                showPage(Page.SETTINGS);
            });
            statusCard.addView(disconnectBtn, matchWithTop(12));
            root.addView(statusCard, matchWithTop(12));

            Runnable refreshRelayStatusUi = () -> {
                boolean on = relay.isEnabled();
                boolean conn = relay.isConnected();
                boolean peer = relay.isPartnerOnline();
                String err = relay.lastError();
                boolean keyErr = err != null && (err.contains("mismatch") || err.contains("E2EE"));
                String txt = !on
                        ? (fa ? "غیرفعال — اتصال روی بلوتوث محلی" : "Disabled — using local Bluetooth")
                        : keyErr
                        ? (fa ? "خطای کلید مشترک · QR را دوباره اسکن کنید" : "Key mismatch · Re-scan QR")
                        : peer
                        ? (fa ? "متصل · آیفون آنلاین است" : "Connected · iPhone online")
                        : conn
                        ? (fa ? "متصل به سرور · در انتظار آیفون" : "Connected to server · waiting for iPhone")
                        : (fa ? "در حال اتصال به سرور…" : relay.statusText());
                int clr = !on ? MUTED : (keyErr ? DANGER : (peer ? SUCCESS : (conn ? PRIMARY : WARNING)));
                stOrb.setState(on && (peer || conn) && !keyErr, clr);
                stTitle.setText(txt);
                stTitle.setTextColor(clr);
                String rt = relay.activeRouteLabel();
                if (conn && rt != null && !rt.isEmpty()) {
                    stRoute.setText((fa ? "مسیر شبکه: " : "Route: ") + rt);
                    stRoute.setVisibility(View.VISIBLE);
                } else {
                    stRoute.setVisibility(View.GONE);
                }
                if (on && err != null && !err.isEmpty()) {
                    stErr.setText((fa ? "آخرین خطا: " : "Last error: ") + err);
                    stErr.setVisibility(View.VISIBLE);
                } else {
                    stErr.setVisibility(View.GONE);
                }
                disconnectBtn.setVisibility((on || conn) ? View.VISIBLE : View.GONE);
            };
            refreshRelayStatusUi.run();
            relay.setStatusListener(() -> handler.post(() -> {
                if (currentPage == Page.SETTINGS && settingsSection == 4 && stTitle.isAttachedToWindow()) {
                    refreshRelayStatusUi.run();
                }
            }));

            // QR Code Card for Instant iPhone Scan
            String savedServerUrl = relay.serverUrl();
            if (!savedServerUrl.isEmpty()) {
                root.addView(sectionTitle(fa ? "بارکد QR اتصال سریع آیفون" : "Quick Pair QR Code for iPhone"), matchWithTop(18));
                LinearLayout qrCard = card(SURFACE, 22);
                qrCard.setOrientation(LinearLayout.VERTICAL);
                qrCard.setGravity(Gravity.CENTER_HORIZONTAL);
                qrCard.setPadding(dp(16), dp(16), dp(16), dp(16));

                String shareUri = relay.buildShareURI();
                android.graphics.Bitmap qrBmp = QRCodeGenerator.generate(shareUri, dp(220));
                if (qrBmp != null) {
                    LinearLayout qrFrame = new LinearLayout(this);
                    qrFrame.setGravity(Gravity.CENTER);
                    qrFrame.setPadding(dp(10), dp(10), dp(10), dp(10));
                    qrFrame.setBackground(rounded(Color.WHITE, 18, BORDER, 1));
                    ImageView qrView = new ImageView(this);
                    qrView.setImageBitmap(qrBmp);
                    qrView.setScaleType(ImageView.ScaleType.FIT_CENTER);
                    qrView.setAdjustViewBounds(true);
                    qrFrame.addView(qrView, new LinearLayout.LayoutParams(dp(210), dp(210)));
                    qrFrame.setOnClickListener(v -> {
                        android.graphics.Bitmap bigBmp = QRCodeGenerator.generate(shareUri, dp(300));
                        if (bigBmp == null) return;
                        ImageView bigView = new ImageView(this);
                        bigView.setImageBitmap(bigBmp);
                        bigView.setPadding(dp(20), dp(20), dp(20), dp(20));
                        bigView.setBackgroundColor(Color.WHITE);
                        new AlertDialog.Builder(this)
                                .setTitle(fa ? "اسکن با آیفون (بخش سرور از راه دور)" : "Scan with iPhone (Remote Server)")
                                .setView(bigView)
                                .setPositiveButton(android.R.string.ok, null)
                                .show();
                    });
                    qrCard.addView(qrFrame);
                }
                TextView qrHint = label(fa
                        ? "در آیفون وارد تنظیمات ← سرور از راه دور ← «اسکن بارکد QR» شوید و این کد را اسکن کنید (برای بزرگ‌نمایی روی بارکد بزنید)."
                        : "On iPhone, open Settings → Remote Server → Scan QR Code (tap QR to enlarge).", 12, MUTED, Gravity.CENTER);
                qrCard.addView(qrHint, matchWithTop(10));
                root.addView(qrCard, matchWithTop(10));
            }

            // Configuration Card
            root.addView(sectionTitle(fa ? "تنظیمات سرور ارتباط از راه دور" : "Remote Server Configuration"), matchWithTop(18));
            LinearLayout cfgCard = card(SURFACE, 22);
            cfgCard.setOrientation(LinearLayout.VERTICAL);
            cfgCard.setPadding(dp(16), dp(16), dp(16), dp(16));

            LinearLayout toggleRow = row();
            toggleRow.setGravity(Gravity.CENTER_VERTICAL);
            TextView toggleLbl = label(fa ? "فعال‌سازی ارتباط از راه دور" : "Enable Remote Server Relay", 14, TEXT, Gravity.START);
            toggleLbl.setTypeface(uiTypeface(true));
            toggleRow.addView(toggleLbl, weighted());
            android.widget.Switch relaySwitch = new android.widget.Switch(this);
            relaySwitch.setChecked(relayOn);
            relaySwitch.setThumbTintList(ColorStateList.valueOf(PRIMARY));
            toggleRow.addView(relaySwitch);
            cfgCard.addView(toggleRow);

            View cfgDiv1 = new View(this);
            cfgDiv1.setBackgroundColor(BORDER);
            LinearLayout.LayoutParams cd1Lp = matchWithTop(10);
            cd1Lp.bottomMargin = dp(10);
            cd1Lp.height = dp(1);
            cfgCard.addView(cfgDiv1, cd1Lp);

            LinearLayout vpnRow = row();
            vpnRow.setGravity(Gravity.CENTER_VERTICAL);
            TextView vpnLbl = label(fa ? "عبور مستقیم بدون VPN (Bypass VPN)" : "Bypass VPN (direct connection)", 13, TEXT, Gravity.START);
            vpnLbl.setTypeface(uiTypeface(true));
            vpnRow.addView(vpnLbl, weighted());
            android.widget.Switch bypassVpnSwitch = new android.widget.Switch(this);
            bypassVpnSwitch.setChecked(relay.isBypassVpn());
            bypassVpnSwitch.setThumbTintList(ColorStateList.valueOf(PRIMARY));
            vpnRow.addView(bypassVpnSwitch);
            cfgCard.addView(vpnRow);

            boolean initialCfWorker = relay.serverUrl().toLowerCase(java.util.Locale.US).contains(".workers.dev");
            final boolean[] cfWorkerMode = new boolean[]{initialCfWorker};

            TextView modeLbl = label(fa ? "نوع سرور ریموت:" : "Remote Server Type:", 12, MUTED, Gravity.START);
            cfgCard.addView(modeLbl, matchWithTop(14));
            LinearLayout modeRow = row();
            TextView vpsModeBtn = tintedButton(fa ? "سرور مجازی (VPS)" : "VPS Server", initialCfWorker ? MUTED : PRIMARY);
            TextView cfModeBtn = tintedButton(fa ? "ورکر کلادفلر (CF Worker)" : "Cloudflare Worker", initialCfWorker ? PRIMARY : MUTED);
            modeRow.addView(vpsModeBtn, weightedWithEnd(5));
            modeRow.addView(cfModeBtn, weightedWithStart(5));
            cfgCard.addView(modeRow, matchWithTop(6));

            TextView urlLbl = label(initialCfWorker
                    ? (fa ? "آدرس ورکر کلادفلر (https:// یا wss://):" : "Cloudflare Worker URL (https:// or wss://):")
                    : (fa ? "آدرس سرور (wss:// یا ws://):" : "Server URL (wss:// or ws://):"), 12, MUTED, Gravity.START);
            cfgCard.addView(urlLbl, matchWithTop(12));
            EditText urlInput = input(initialCfWorker
                    ? "https://itamas-relay.yourname.workers.dev"
                    : "wss://relay.yourdomain.com", InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_VARIATION_URI);
            urlInput.setTextDirection(View.TEXT_DIRECTION_LTR);
            urlInput.setText(relay.serverUrl());
            cfgCard.addView(urlInput, matchWithTop(6));

            TextView modeHint = label(fa
                    ? "بدون نیاز به ترمینال: از دکمه نصب ۱-کلیک در README استفاده کنید یا فایل worker.js را همراه با یک KV (ITAMAS_KV) در داشبورد کلادفلر کپی‌پیست کرده و آدرس workers.dev یا دامنه شخصی را بالا وارد کنید."
                    : "No terminal needed: use the 1-Click Deploy button in README or paste worker.js + KV (ITAMAS_KV) in the Cloudflare Dashboard, then enter your workers.dev or Custom Domain URL above.", 11, MUTED, Gravity.START);
            modeHint.setVisibility(initialCfWorker ? View.VISIBLE : View.GONE);
            cfgCard.addView(modeHint, matchWithTop(6));

            Runnable applyServerModeUi = () -> {
                boolean cf = cfWorkerMode[0];
                vpsModeBtn.setTextColor(cf ? MUTED : PRIMARY);
                vpsModeBtn.setBackground(rounded(Color.argb(cf ? 14 : 32, Color.red(cf ? MUTED : PRIMARY), Color.green(cf ? MUTED : PRIMARY), Color.blue(cf ? MUTED : PRIMARY)), 14, Color.TRANSPARENT, 0));
                cfModeBtn.setTextColor(cf ? PRIMARY : MUTED);
                cfModeBtn.setBackground(rounded(Color.argb(cf ? 32 : 14, Color.red(cf ? PRIMARY : MUTED), Color.green(cf ? PRIMARY : MUTED), Color.blue(cf ? PRIMARY : MUTED)), 14, Color.TRANSPARENT, 0));
                urlLbl.setText(cf
                        ? (fa ? "آدرس ورکر کلادفلر (https:// یا wss://):" : "Cloudflare Worker URL (https:// or wss://):")
                        : (fa ? "آدرس سرور (wss:// یا ws://):" : "Server URL (wss:// or ws://):"));
                urlInput.setHint(cf ? "https://itamas-relay.yourname.workers.dev" : "wss://relay.yourdomain.com");
                modeHint.setVisibility(cf ? View.VISIBLE : View.GONE);
            };
            vpsModeBtn.setOnClickListener(v -> { cfWorkerMode[0] = false; applyServerModeUi.run(); });
            cfModeBtn.setOnClickListener(v -> { cfWorkerMode[0] = true; applyServerModeUi.run(); });

            TextView roomLbl = label(fa ? "شناسه اتاق (Room ID):" : "Room ID:", 12, MUTED, Gravity.START);
            cfgCard.addView(roomLbl, matchWithTop(12));
            EditText roomInput = input("ROOM1234", InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS);
            roomInput.setTextDirection(View.TEXT_DIRECTION_LTR);
            roomInput.setText(relay.roomId());
            cfgCard.addView(roomInput, matchWithTop(6));

            TextView secLbl = label(fa ? "کلید رمزنگاری مشترک (Secret Key):" : "Shared Encryption Secret:", 12, MUTED, Gravity.START);
            cfgCard.addView(secLbl, matchWithTop(12));
            EditText secInput = input("Shared secret key", InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS);
            secInput.setTextDirection(View.TEXT_DIRECTION_LTR);
            secInput.setText(relay.secret());
            cfgCard.addView(secInput, matchWithTop(6));

            TextView tokLbl = label(fa ? "توکن سرور (اختیاری — در صورت تنظیم AUTH_TOKEN):" : "Server Auth Token (optional):", 12, MUTED, Gravity.START);
            cfgCard.addView(tokLbl, matchWithTop(12));
            EditText tokInput = input(fa ? "اختیاری" : "Optional", InputType.TYPE_CLASS_TEXT | InputType.TYPE_TEXT_FLAG_NO_SUGGESTIONS);
            tokInput.setTextDirection(View.TEXT_DIRECTION_LTR);
            tokInput.setText(relay.authToken());
            cfgCard.addView(tokInput, matchWithTop(6));

            bypassVpnSwitch.setOnCheckedChangeListener((btn, checked) -> {
                String u = urlInput.getText() == null ? relay.serverUrl() : urlInput.getText().toString().trim();
                String r = roomInput.getText() == null ? relay.roomId() : roomInput.getText().toString().trim();
                String s = secInput.getText() == null ? relay.secret() : secInput.getText().toString().trim();
                String tok = tokInput.getText() == null ? relay.authToken() : tokInput.getText().toString().trim();
                relay.saveConfig(relaySwitch.isChecked(), u, r, s, tok, checked);
                Toast.makeText(this, checked
                        ? (fa ? "عبور مستقیم بدون VPN فعال شد" : "Bypass VPN enabled")
                        : (fa ? "اتصال از مسیر پیش‌فرض سیستم (VPN)" : "Using system network (VPN)"), Toast.LENGTH_SHORT).show();
            });

            HomeVisuals.ShimmerActionButton saveRelayBtn = shimmerCtaButton(
                    fa ? "ذخیره و اتصال به سرور" : "Save & Connect", relayConnected);
            saveRelayBtn.setOnClickListener(v -> {
                String u = urlInput.getText() == null ? "" : urlInput.getText().toString().trim();
                String r = roomInput.getText() == null ? "" : roomInput.getText().toString().trim();
                String s = secInput.getText() == null ? "" : secInput.getText().toString().trim();
                String tok = tokInput.getText() == null ? "" : tokInput.getText().toString().trim();
                boolean en = relaySwitch.isChecked();
                boolean bypass = bypassVpnSwitch.isChecked();
                if (en && u.isEmpty()) {
                    Toast.makeText(this, fa ? "لطفاً آدرس سرور را وارد کنید" : "Please enter server URL", Toast.LENGTH_SHORT).show();
                    return;
                }
                relay.saveConfig(en, u, r, s, tok, bypass);
                Toast.makeText(this, fa ? "تنظیمات سرور ذخیره شد" : "Remote server settings saved", Toast.LENGTH_SHORT).show();
                showPage(Page.SETTINGS);
            });
            cfgCard.addView(saveRelayBtn, matchWithTop(16));

            // Balanced 2-button secondary row (Copy Link | New Room & Key)
            LinearLayout relaySecBtns = row();
            TextView copyPairBtn = tintedButton(fa ? "کپی لینک سریع" : "Copy Link", BLUE);
            copyPairBtn.setOnClickListener(v -> {
                String u = urlInput.getText() == null ? "" : urlInput.getText().toString().trim();
                String r = roomInput.getText() == null ? "" : roomInput.getText().toString().trim();
                String s = secInput.getText() == null ? "" : secInput.getText().toString().trim();
                String tok = tokInput.getText() == null ? "" : tokInput.getText().toString().trim();
                relay.saveConfig(relaySwitch.isChecked(), u, r, s, tok, bypassVpnSwitch.isChecked());
                String shareUri = relay.buildShareURI();
                ClipboardManager cm = getSystemService(ClipboardManager.class);
                if (cm != null) {
                    cm.setPrimaryClip(android.content.ClipData.newPlainText("iTamas Remote Relay", shareUri));
                    Toast.makeText(this, fa ? "لینک اتصال کپی شد — در آیفون Paste کنید" : "Setup link copied — paste in iPhone", Toast.LENGTH_LONG).show();
                }
            });

            TextView regenBtn = tintedButton(fa ? "اتاق و کلید جدید" : "New Room & Key", WARNING);
            regenBtn.setOnClickListener(v -> {
                relay.regenerateCredentials();
                showPage(Page.SETTINGS);
            });

            relaySecBtns.addView(copyPairBtn, weightedWithEnd(5));
            relaySecBtns.addView(regenBtn, weightedWithStart(5));
            cfgCard.addView(relaySecBtns, matchWithTop(10));

            root.addView(cfgCard, matchWithTop(10));
        }
        if (settingsSection == 8) {
            AppUpdatePresenter.ReleaseInfo info = appUpdates != null ? appUpdates.latestRelease() : null;
            boolean isCheckingNow = appUpdates != null && appUpdates.isChecking();
            boolean hasNew = info != null && info.updateAvailable;
            String errMsg = appUpdates != null ? appUpdates.lastError() : "";
            String installedVer = AppUpdatePresenter.currentVersionName(this);
            long installedCode = AppUpdatePresenter.currentVersionCode(this);

            int heroAccent = hasNew ? PRIMARY
                    : (!errMsg.isEmpty() ? WARNING : Color.rgb(59, 130, 246));

            // 1. Live Aurora Hero Status Card
            HomeVisuals.AuroraAccentBanner updAurora = new HomeVisuals.AuroraAccentBanner(
                    this, darkMode, heroAccent, hasNew ? Color.rgb(14, 165, 233) : Color.rgb(99, 102, 241));
            updAurora.setCornerDp(26f);
            updAurora.setElevation(dp(5));
            LinearLayout updHero = new LinearLayout(this);
            updHero.setOrientation(LinearLayout.VERTICAL);
            updHero.setGravity(Gravity.CENTER_HORIZONTAL);
            updHero.setPadding(dp(20), dp(22), dp(20), dp(20));

            // Glowing Cloud Icon Halo
            FrameLayout cloudHalo = new FrameLayout(this);
            GradientDrawable haloBg = new GradientDrawable();
            haloBg.setShape(GradientDrawable.OVAL);
            haloBg.setColor(Color.argb(darkMode ? 48 : 30, Color.red(heroAccent), Color.green(heroAccent), Color.blue(heroAccent)));
            cloudHalo.setBackground(haloBg);
            cloudHalo.setPadding(dp(10), dp(10), dp(10), dp(10));
            cloudHalo.addView(new SettingsCategoryIcon(this, 8, heroAccent),
                    new FrameLayout.LayoutParams(dp(58), dp(58), Gravity.CENTER));
            updHero.addView(cloudHalo, new LinearLayout.LayoutParams(dp(78), dp(78)));

            // Status Badge Pill
            String statusPillText = isCheckingNow
                    ? (fa ? "در حال بررسی گیت‌هاب…" : "CHECKING GITHUB…")
                    : hasNew
                    ? (fa ? "نسخه جدید منتشر شد!" : "NEW UPDATE AVAILABLE")
                    : (!errMsg.isEmpty()
                    ? (fa ? "خطا در اتصال" : "CONNECTION ERROR")
                    : (info != null
                    ? (fa ? "برنامه به‌روز است" : "UP TO DATE")
                    : (fa ? "آماده بررسی" : "READY TO CHECK")));
            TextView statusPill = label(statusPillText, 10, heroAccent, Gravity.CENTER);
            statusPill.setTypeface(uiTypeface(true));
            statusPill.setPadding(dp(12), dp(4), dp(12), dp(4));
            statusPill.setBackground(rounded(
                    Color.argb(darkMode ? 52 : 26, Color.red(heroAccent), Color.green(heroAccent), Color.blue(heroAccent)),
                    999, Color.argb(100, Color.red(heroAccent), Color.green(heroAccent), Color.blue(heroAccent)), 1));
            LinearLayout.LayoutParams spLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
            spLp.topMargin = dp(14);
            updHero.addView(statusPill, spLp);

            // Hero Headline
            String heroTitleTxt = isCheckingNow
                    ? (fa ? "در حال بررسی آخرین نسخه…" : "Checking for updates…")
                    : hasNew
                    ? (fa ? ("نسخه " + info.tagName + " آماده دریافت است") : ("Version " + info.tagName + " is ready"))
                    : (!errMsg.isEmpty()
                    ? (fa ? "بررسی بروزرسانی ناموفق بود" : "Update check failed")
                    : (fa ? "شما از آخرین نسخه استفاده می‌کنید" : "You're on the latest version"));
            TextView hTitle = label(heroTitleTxt, 18, TEXT, Gravity.CENTER);
            hTitle.setTypeface(uiTypeface(true));
            updHero.addView(hTitle, matchWithTop(10));

            String heroSubTxt = isCheckingNow
                    ? (fa ? "در حال دریافت اطلاعات آخرین ریلیز از مخزن رسمی گیت‌هاب…" : "Fetching latest release metadata from GitHub…")
                    : hasNew
                    ? (fa ? "برای دریافت بهبودها، امکانات جدید و رفع اشکالات، آخرین نسخه را دانلود و نصب کنید." : "Download and install the latest release for new features and fixes.")
                    : (!errMsg.isEmpty()
                    ? errMsg
                    : (fa ? "به‌محض انتشار نسخه جدید در گیت‌هاب، به‌صورت خودکار به شما اطلاع داده می‌شود." : "You will be notified automatically as soon as a new release is published."));
            TextView hSub = label(heroSubTxt, 12, MUTED, Gravity.CENTER);
            hSub.setLineSpacing(dp(3), 1f);
            updHero.addView(hSub, matchWithTop(6));

            // Version Comparison Chips Row
            LinearLayout verStrip = row();
            verStrip.setGravity(Gravity.CENTER);
            verStrip.setLayoutDirection(View.LAYOUT_DIRECTION_LTR);

            TextView curPill = label("v" + installedVer + " (" + installedCode + ")", 11, TEXT, Gravity.CENTER);
            curPill.setTypeface(Typeface.MONOSPACE, Typeface.BOLD);
            curPill.setPadding(dp(11), dp(6), dp(11), dp(6));
            curPill.setBackground(rounded(
                    darkMode ? Color.argb(70, 15, 23, 42) : Color.WHITE,
                    12, BORDER, 1));
            verStrip.addView(curPill, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT));

            if (hasNew && info != null) {
                TextView arrow = label("→", 15, PRIMARY, Gravity.CENTER);
                arrow.setTypeface(uiTypeface(true));
                arrow.setPadding(dp(8), 0, dp(8), 0);
                verStrip.addView(arrow, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT));

                TextView newPill = label(info.tagName, 11, PRIMARY, Gravity.CENTER);
                newPill.setTypeface(Typeface.MONOSPACE, Typeface.BOLD);
                newPill.setPadding(dp(11), dp(6), dp(11), dp(6));
                newPill.setBackground(rounded(
                        darkMode ? Color.argb(58, 16, 185, 129) : Color.argb(28, 16, 185, 129),
                        12, Color.argb(120, 52, 211, 153), 1));
                verStrip.addView(newPill, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT));
            }
            updHero.addView(verStrip, matchWithTop(14));

            // Meta details (APK Size + Release Date) when update info is available
            if (info != null && (!info.formattedSize().isEmpty() || !info.publishedDate.isEmpty())) {
                StringBuilder metaSb = new StringBuilder();
                if (!info.formattedSize().isEmpty()) {
                    metaSb.append(fa ? "حجم فایل: " : "Size: ").append(info.formattedSize());
                }
                if (!info.publishedDate.isEmpty()) {
                    if (metaSb.length() > 0) metaSb.append("  ·  ");
                    metaSb.append(fa ? "تاریخ انتشار: " : "Published: ").append(info.publishedDate);
                }
                TextView metaTxt = label(metaSb.toString(), 11, MUTED, Gravity.CENTER);
                updHero.addView(metaTxt, matchWithTop(8));
            }

            // Primary Shimmer CTA Button
            if (hasNew && info != null) {
                HomeVisuals.ShimmerActionButton dlBtn = shimmerCtaButton(
                        fa ? ("دانلود نسخه جدید (" + info.tagName + ")") : ("Download " + info.tagName), true);
                dlBtn.setOnClickListener(v -> openProjectURL(info.bestDownloadUrl()));
                updHero.addView(dlBtn, matchWithTop(16));

                TextView relPageBtn = tintedButton(fa ? "مشاهده در گیت‌هاب" : "View Release on GitHub", BLUE);
                relPageBtn.setOnClickListener(v -> openProjectURL(info.htmlUrl));
                updHero.addView(relPageBtn, matchWithTop(8));
            } else {
                HomeVisuals.ShimmerActionButton chkBtn = shimmerCtaButton(
                        isCheckingNow
                                ? (fa ? "در حال بررسی…" : "Checking…")
                                : (fa ? "بررسی بروزرسانی جدید" : "Check for Updates"), false);
                chkBtn.setEnabled(!isCheckingNow);
                chkBtn.setAlpha(isCheckingNow ? 0.65f : 1f);
                chkBtn.setOnClickListener(v -> {
                    if (appUpdates != null) appUpdates.check(true);
                });
                updHero.addView(chkBtn, matchWithTop(16));
            }
            updAurora.addView(updHero, new FrameLayout.LayoutParams(-1, -2));
            root.addView(updAurora, matchWithTop(10));

            // 2. Release Notes / Changelog Card (if notes exist)
            if (info != null && info.notes != null && !info.notes.isEmpty()) {
                LinearLayout notesCard = card(SURFACE, 22);
                notesCard.setOrientation(LinearLayout.VERTICAL);
                notesCard.setPadding(dp(16), dp(16), dp(16), dp(16));

                LinearLayout nHead = row();
                nHead.setGravity(Gravity.CENTER_VERTICAL);
                TextView nTitle = label(
                        fa ? ("تغییرات نسخه " + info.tagName) : ("What's New in " + info.tagName),
                        15, TEXT, Gravity.START);
                nTitle.setTypeface(uiTypeface(true));
                nHead.addView(nTitle, weighted());
                if (!info.publishedDate.isEmpty()) {
                    TextView dChip = label(info.publishedDate, 10, MUTED, Gravity.CENTER);
                    dChip.setTextDirection(View.TEXT_DIRECTION_LTR);
                    dChip.setTypeface(Typeface.MONOSPACE);
                    dChip.setPadding(dp(8), dp(3), dp(8), dp(3));
                    dChip.setBackground(rounded(SURFACE_HIGH, 999, BORDER, 1));
                    nHead.addView(dChip);
                }
                notesCard.addView(nHead);

                if (info.title != null && !info.title.isEmpty() && !info.title.equalsIgnoreCase(info.tagName)) {
                    TextView rTitle = label(info.title, 13, PRIMARY, Gravity.START);
                    rTitle.setTypeface(uiTypeface(true));
                    notesCard.addView(rTitle, matchWithTop(6));
                }

                TextView notesBody = label(info.notes, 12, MUTED, Gravity.START);
                notesBody.setLineSpacing(dp(4), 1f);
                notesBody.setPadding(dp(12), dp(12), dp(12), dp(12));
                notesBody.setBackground(rounded(SURFACE_HIGH, 14, BORDER, 1));
                notesCard.addView(notesBody, matchWithTop(10));
                root.addView(notesCard, matchWithTop(12));
            }

            // 3. Auto-Check Settings & GitHub Source Card
            LinearLayout optsCard = card(SURFACE, 22);
            optsCard.setOrientation(LinearLayout.VERTICAL);
            optsCard.setPadding(dp(16), dp(14), dp(16), dp(14));

            LinearLayout autoRow = row();
            autoRow.setGravity(Gravity.CENTER_VERTICAL);
            LinearLayout autoCopy = column(0);
            TextView autoLbl = label(fa ? "بررسی خودکار هنگام باز کردن برنامه" : "Auto-check on app launch", 14, TEXT, Gravity.START);
            autoLbl.setTypeface(uiTypeface(true));
            autoCopy.addView(autoLbl);
            autoCopy.addView(label(fa ? "نمایش پاپ‌آپ به‌محض انتشار نسخه جدید در گیت‌هاب" : "Show popup automatically when a new GitHub release appears",
                    11, MUTED, Gravity.START), matchWithTop(2));
            autoRow.addView(autoCopy, weighted());

            Switch autoSw = new Switch(this);
            autoSw.setChecked(appUpdates == null || appUpdates.isAutoCheckEnabled());
            autoSw.setThumbTintList(ColorStateList.valueOf(PRIMARY));
            autoSw.setOnCheckedChangeListener((b, isChecked) -> {
                if (appUpdates != null) appUpdates.setAutoCheckEnabled(isChecked);
            });
            autoRow.addView(autoSw);
            optsCard.addView(autoRow);

            View div1 = new View(this);
            div1.setBackgroundColor(BORDER);
            LinearLayout.LayoutParams d1Lp = matchWithTop(12);
            d1Lp.height = dp(1);
            optsCard.addView(div1, d1Lp);

            LinearLayout srcRow = row();
            srcRow.setGravity(Gravity.CENTER_VERTICAL);
            srcRow.setPadding(0, dp(10), 0, dp(4));
            srcRow.addView(new MiniSocialIconView(this, MiniSocialIconView.ICON_GITHUB, darkMode ? Color.rgb(203, 213, 225) : Color.rgb(30, 41, 59)),
                    new LinearLayout.LayoutParams(dp(20), dp(20)));
            LinearLayout srcCopy = column(0);
            TextView srcName = label(fa ? "منبع رسمی انتشارها" : "Official Release Source", 13, TEXT, Gravity.START);
            srcName.setTypeface(uiTypeface(true));
            srcCopy.addView(srcName);
            srcCopy.addView(label("github.com/rezakhosh78/iTamas/releases", 11, Color.rgb(56, 189, 248), Gravity.START), matchWithTop(2));
            srcRow.addView(srcCopy, weightedWithStart(10));
            optsCard.addView(srcRow);

            LinearLayout bottomBtns = row();
            TextView recheckBtn = tintedButton(fa ? "↻ بررسی مجدد" : "↻ Re-check", BLUE);
            recheckBtn.setEnabled(!isCheckingNow);
            recheckBtn.setOnClickListener(v -> {
                if (appUpdates != null) appUpdates.check(true);
            });
            TextView allRelBtn = tintedButton(fa ? "همه نسخه‌ها" : "All Releases", PRIMARY);
            allRelBtn.setOnClickListener(v -> openProjectURL(AppUpdatePresenter.RELEASES_WEB_URL));
            bottomBtns.addView(recheckBtn, weightedWithEnd(5));
            bottomBtns.addView(allRelBtn, weightedWithStart(5));
            optsCard.addView(bottomBtns, matchWithTop(10));

            root.addView(optsCard, matchWithTop(12));
        }
        if (settingsSection == 9) {
            int roseClr = Color.rgb(244, 63, 94);
            HomeVisuals.AuroraAccentBanner donAurora = new HomeVisuals.AuroraAccentBanner(
                    this, darkMode, roseClr, Color.rgb(139, 92, 246));
            donAurora.setCornerDp(26f);
            donAurora.setElevation(dp(5));

            LinearLayout heroDon = new LinearLayout(this);
            heroDon.setOrientation(LinearLayout.VERTICAL);
            heroDon.setGravity(Gravity.CENTER_HORIZONTAL);
            heroDon.setPadding(dp(20), dp(24), dp(20), dp(22));

            FrameLayout donHalo = new FrameLayout(this);
            GradientDrawable donHaloBg = new GradientDrawable();
            donHaloBg.setShape(GradientDrawable.OVAL);
            donHaloBg.setColor(Color.argb(darkMode ? 48 : 28, 244, 63, 94));
            donHalo.setBackground(donHaloBg);
            donHalo.setPadding(dp(10), dp(10), dp(10), dp(10));
            donHalo.addView(new SettingsCategoryIcon(this, 9, roseClr),
                    new FrameLayout.LayoutParams(dp(58), dp(58), Gravity.CENTER));
            heroDon.addView(donHalo, new LinearLayout.LayoutParams(dp(78), dp(78)));

            TextView donBadge = label(fa ? "حمایت مالی · کافیته" : "VOLUNTARY SUPPORT · COFFEETE",
                    10, roseClr, Gravity.CENTER);
            donBadge.setTypeface(uiTypeface(true));
            donBadge.setPadding(dp(12), dp(4), dp(12), dp(4));
            donBadge.setBackground(rounded(
                    darkMode ? Color.argb(48, 244, 63, 94) : Color.argb(24, 244, 63, 94),
                    999, Color.argb(95, 244, 63, 94), 1));
            LinearLayout.LayoutParams dBdgLp = new LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
            dBdgLp.topMargin = dp(14);
            heroDon.addView(donBadge, dBdgLp);

            TextView donTitle = label(fa ? "حمایت مالی از توسعه رایگان iTamas" : "Support Free iTamas Development",
                    17, TEXT, Gravity.CENTER);
            donTitle.setTypeface(uiTypeface(true));
            heroDon.addView(donTitle, matchWithTop(10));

            TextView donDesc = label(fa
                    ? "این نسخه از iTamas کاملاً رایگان و بدون نیاز به اشتراک است. اگر این برنامه برایتان مفید بوده، می‌توانید با هر مبلغ دلخواه از طریق صفحه کافیته از ادامه توسعه آن حمایت کنید."
                    : "This edition of iTamas is completely free with no subscription. If you find it useful, you can support ongoing development with any voluntary amount via Coffeete.",
                    12, MUTED, Gravity.CENTER);
            donDesc.setLineSpacing(dp(3), 1f);
            heroDon.addView(donDesc, matchWithTop(8));

            LinearLayout linkPill = new LinearLayout(this);
            linkPill.setOrientation(LinearLayout.HORIZONTAL);
            linkPill.setGravity(Gravity.CENTER);
            linkPill.setLayoutDirection(View.LAYOUT_DIRECTION_LTR);
            linkPill.setPadding(dp(16), dp(10), dp(16), dp(10));
            linkPill.setBackground(rounded(
                    darkMode ? Color.argb(65, 15, 23, 42) : Color.WHITE,
                    16, Color.argb(darkMode ? 120 : 100, 244, 63, 94), 1));
            TextView urlText = label(DonationManager.DONATE_DISPLAY_URL, 14, roseClr, Gravity.CENTER);
            urlText.setTypeface(Typeface.MONOSPACE, Typeface.BOLD);
            linkPill.addView(urlText);
            linkPill.setClickable(true);
            linkPill.setFocusable(true);
            animateButton(linkPill);
            linkPill.setOnClickListener(v -> {
                if (donationManager != null) {
                    donationManager.openDonationPage(MainActivity.this,
                            err -> Toast.makeText(MainActivity.this, err, Toast.LENGTH_LONG).show());
                } else {
                    openProjectURL(DonationManager.DONATE_PAGE_URL);
                }
            });
            heroDon.addView(linkPill, matchWithTop(16));

            HomeVisuals.ShimmerActionButton payDonateBtn = shimmerCtaButton(
                    fa ? "حمایت مالی از طریق کافیته" : "Support via Coffeete", true);
            payDonateBtn.setOnClickListener(v -> {
                if (donationManager != null) {
                    donationManager.openDonationPage(MainActivity.this,
                            err -> Toast.makeText(MainActivity.this, err, Toast.LENGTH_LONG).show());
                } else {
                    openProjectURL(DonationManager.DONATE_PAGE_URL);
                }
            });
            heroDon.addView(payDonateBtn, matchWithTop(14));

            donAurora.addView(heroDon, new FrameLayout.LayoutParams(-1, -2));
            root.addView(donAurora, matchWithTop(10));

            LinearLayout donInfoCard = card(SURFACE, 22);
            donInfoCard.setOrientation(LinearLayout.VERTICAL);
            donInfoCard.setPadding(dp(16), dp(16), dp(16), dp(16));

            String[] donPoints = fa ? new String[]{
                    "انتخاب آزادانه مبلغ یا تعداد قهوه در صفحه اختصاصی کافیته",
                    "پرداخت امن با کلیه کارت‌های بانکی عضو شتاب بدون نیاز به ثبت‌نام",
                    "بدون نیاز به سرور واسط و تماماً در جهت تداوم توسعه رایگان iTamas"
            } : new String[]{
                    "Choose any voluntary amount directly on the official Coffeete page",
                    "Fast and secure checkout with Iranian bank cards (no account needed)",
                    "Direct support for ongoing free updates and maintenance of iTamas"
            };
            for (int di = 0; di < donPoints.length; di++) {
                LinearLayout ptRow = row();
                ptRow.setGravity(Gravity.CENTER_VERTICAL);
                TextView dot = label("•", 16, roseClr, Gravity.CENTER);
                dot.setTypeface(uiTypeface(true));
                ptRow.addView(dot, new LinearLayout.LayoutParams(dp(18), ViewGroup.LayoutParams.WRAP_CONTENT));
                TextView ptTxt = label(donPoints[di], 12, MUTED, Gravity.START);
                ptTxt.setLineSpacing(dp(2), 1f);
                ptRow.addView(ptTxt, weightedWithStart(4));
                donInfoCard.addView(ptRow, di == 0 ? matchWithTop(0) : matchWithTop(8));
            }

            TextView copyDonateLinkBtn = tintedButton(
                    fa ? "کپی لینک حمایت مالی" : "Copy Donation Link", BLUE);
            copyDonateLinkBtn.setOnClickListener(v -> {
                try {
                    ClipboardManager cm = getSystemService(ClipboardManager.class);
                    if (cm != null) {
                        cm.setPrimaryClip(android.content.ClipData.newPlainText(
                                "iTamas Coffeete", DonationManager.DONATE_PAGE_URL));
                        Toast.makeText(MainActivity.this,
                                fa ? "لینک کافیته کپی شد" : "Coffeete link copied",
                                Toast.LENGTH_SHORT).show();
                    }
                } catch (Exception ignored) { }
            });
            donInfoCard.addView(copyDonateLinkBtn, matchWithTop(14));

            root.addView(donInfoCard, matchWithTop(12));
        }
        if (settingsSection == 10) {
            // Live Aurora Official Telegram Channel Support Hero
            HomeVisuals.AuroraAccentBanner tgAurora = new HomeVisuals.AuroraAccentBanner(
                    this, darkMode, Color.rgb(14, 165, 233), Color.rgb(99, 102, 241));
            tgAurora.setCornerDp(26f);
            tgAurora.setElevation(dp(5));
            LinearLayout tgHero = new LinearLayout(this);
            tgHero.setOrientation(LinearLayout.VERTICAL);
            tgHero.setGravity(Gravity.CENTER_HORIZONTAL);
            tgHero.setPadding(dp(20), dp(24), dp(20), dp(22));

            FrameLayout tgHalo = new FrameLayout(this);
            GradientDrawable haloBg = new GradientDrawable();
            haloBg.setShape(GradientDrawable.OVAL);
            haloBg.setColor(Color.argb(darkMode ? 45 : 32, 14, 165, 233));
            tgHalo.setBackground(haloBg);
            tgHalo.setPadding(dp(10), dp(10), dp(10), dp(10));
            tgHalo.addView(new SettingsCategoryIcon(this, 10, Color.rgb(14, 165, 233)),
                    new FrameLayout.LayoutParams(dp(58), dp(58), Gravity.CENTER));
            tgHero.addView(tgHalo, new LinearLayout.LayoutParams(dp(78), dp(78)));

            TextView tgBadge = label(fa ? "کانال رسمی تلگرام" : "OFFICIAL TELEGRAM CHANNEL",
                    10, Color.rgb(56, 189, 248), Gravity.CENTER);
            tgBadge.setTypeface(uiTypeface(true));
            tgBadge.setPadding(dp(12), dp(4), dp(12), dp(4));
            tgBadge.setBackground(rounded(
                    darkMode ? Color.argb(48, 14, 165, 233) : Color.argb(24, 14, 165, 233),
                    999, Color.argb(95, 56, 189, 248), 1));
            LinearLayout.LayoutParams bdgLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
            bdgLp.topMargin = dp(14);
            tgHero.addView(tgBadge, bdgLp);

            TextView tgTitle = label(fa ? "پشتیبانی و اطلاع‌رسانی iTamas" : "iTamas Support & Updates",
                    18, TEXT, Gravity.CENTER);
            tgTitle.setTypeface(uiTypeface(true));
            tgHero.addView(tgTitle, matchWithTop(10));

            TextView tgDesc = label(fa
                    ? "برای دریافت آخرین نسخه‌ها، آموزش‌های کاربردی، رفع اشکال و ارتباط با ما به کانال رسمی تلگرام بپیوندید."
                    : "Join our official Telegram channel for the latest releases, setup tips, troubleshooting, and updates.",
                    13, MUTED, Gravity.CENTER);
            tgDesc.setLineSpacing(dp(3), 1f);
            tgHero.addView(tgDesc, matchWithTop(8));

            LinearLayout handlePill = new LinearLayout(this);
            handlePill.setOrientation(LinearLayout.HORIZONTAL);
            handlePill.setGravity(Gravity.CENTER);
            handlePill.setLayoutDirection(View.LAYOUT_DIRECTION_LTR);
            handlePill.setPadding(dp(16), dp(10), dp(16), dp(10));
            handlePill.setBackground(rounded(
                    darkMode ? Color.argb(65, 15, 23, 42) : Color.WHITE,
                    16, Color.argb(darkMode ? 120 : 100, 56, 189, 248), 1));
            handlePill.addView(new MiniSocialIconView(this, MiniSocialIconView.ICON_TELEGRAM, Color.rgb(56, 189, 248)),
                    new LinearLayout.LayoutParams(dp(18), dp(18)));
            TextView idText = label(DonationManager.TELEGRAM_CHANNEL_ID, 15, Color.rgb(56, 189, 248), Gravity.CENTER);
            idText.setTypeface(Typeface.MONOSPACE, Typeface.BOLD);
            LinearLayout.LayoutParams idLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
            idLp.leftMargin = dp(8);
            handlePill.addView(idText, idLp);
            handlePill.setClickable(true);
            animateButton(handlePill);
            handlePill.setOnClickListener(v -> openProjectURL(DonationManager.TELEGRAM_CHANNEL_URL));
            tgHero.addView(handlePill, matchWithTop(16));

            HomeVisuals.ShimmerActionButton openTgBtn = shimmerCtaButton(
                    fa ? "ارتباط در تلگرام" : "Open Telegram", false);
            openTgBtn.setOnClickListener(v -> openProjectURL(DonationManager.TELEGRAM_CHANNEL_URL));
            tgHero.addView(openTgBtn, matchWithTop(14));
            tgAurora.addView(tgHero, new FrameLayout.LayoutParams(-1, -2));
            root.addView(tgAurora, matchWithTop(10));

            LinearLayout supInfoCard = card(SURFACE, 22);
            supInfoCard.setOrientation(LinearLayout.VERTICAL);
            supInfoCard.setPadding(dp(16), dp(16), dp(16), dp(16));
            String[] supPoints = fa ? new String[]{
                    "اطلاع‌رسانی آنی انتشار نسخه‌های جدید اندروید و آیفون",
                    "نکات رفع مشکل اتصال بلوتوث و فعال‌سازی Direct ADB",
                    "پاسخگویی به پرسش‌های کاربران و ثبت پیشنهادها"
            } : new String[]{
                    "Instant announcements for new Android & iOS releases",
                    "Troubleshooting tips for Bluetooth & Direct ADB setup",
                    "Community Q&A and feature feedback"
            };
            int[] dotClrs = {Color.rgb(14, 165, 233), PRIMARY, Color.rgb(124, 58, 237)};
            for (int si = 0; si < supPoints.length; si++) {
                LinearLayout pRow = row();
                pRow.setGravity(Gravity.CENTER_VERTICAL);
                pRow.setPadding(dp(2), dp(6), dp(2), dp(6));
                HomeVisuals.LiveStatusOrbView dot = new HomeVisuals.LiveStatusOrbView(this);
                dot.setState(true, dotClrs[si]);
                LinearLayout.LayoutParams dLp = new LinearLayout.LayoutParams(dp(12), dp(12));
                dLp.setMarginEnd(dp(10));
                pRow.addView(dot, dLp);
                pRow.addView(label(supPoints[si], 12, TEXT, Gravity.START), weighted());
                supInfoCard.addView(pRow);
                if (si < supPoints.length - 1) {
                    View div = new View(this);
                    div.setBackgroundColor(BORDER);
                    LinearLayout.LayoutParams dvLp = matchWithTop(4);
                    dvLp.height = dp(1);
                    supInfoCard.addView(div, dvLp);
                }
            }
            root.addView(supInfoCard, matchWithTop(14));
        }
        if (settingsSection == 11) {
            // Live Aurora Modern About Hero Card with Borderless App Icon
            HomeVisuals.AuroraAccentBanner aboutAurora = new HomeVisuals.AuroraAccentBanner(
                    this, darkMode, Color.rgb(99, 102, 241), Color.rgb(14, 165, 233));
            aboutAurora.setCornerDp(26f);
            aboutAurora.setElevation(dp(5));
            LinearLayout aboutHero = new LinearLayout(this);
            aboutHero.setOrientation(LinearLayout.VERTICAL);
            aboutHero.setGravity(Gravity.CENTER_HORIZONTAL);
            aboutHero.setPadding(dp(20), dp(24), dp(20), dp(22));

            ImageView appIconImg = new ImageView(this);
            int cleanIconRes = getResources().getIdentifier("itamas_icon_clean", "drawable", getPackageName());
            if (cleanIconRes == 0) cleanIconRes = getResources().getIdentifier("itamas_icon", "drawable", getPackageName());
            if (cleanIconRes != 0) appIconImg.setImageResource(cleanIconRes);
            appIconImg.setScaleType(ImageView.ScaleType.FIT_CENTER);
            aboutHero.addView(appIconImg, new LinearLayout.LayoutParams(dp(86), dp(86)));

            TextView abName = label("iTamas", 22, TEXT, Gravity.CENTER);
            abName.setTypeface(uiTypeface(true));
            aboutHero.addView(abName, matchWithTop(12));

            LinearLayout metaPills = row();
            metaPills.setGravity(Gravity.CENTER);
            TextView verPill = label("v" + AppInformation.version(this), 11, PRIMARY, Gravity.CENTER);
            verPill.setTextDirection(View.TEXT_DIRECTION_LTR);
            verPill.setTypeface(Typeface.MONOSPACE, Typeface.BOLD);
            verPill.setPadding(dp(10), dp(4), dp(10), dp(4));
            verPill.setBackground(rounded(
                    darkMode ? Color.argb(46, 16, 185, 129) : Color.argb(22, 16, 185, 129),
                    999, Color.argb(95, 52, 211, 153), 1));

            TextView devPill = label("ReZa Kh (RKh)", 11, Color.rgb(129, 140, 248), Gravity.CENTER);
            devPill.setTextDirection(View.TEXT_DIRECTION_LTR);
            devPill.setTypeface(uiTypeface(true));
            devPill.setPadding(dp(10), dp(4), dp(10), dp(4));
            devPill.setBackground(rounded(
                    darkMode ? Color.argb(48, 99, 102, 241) : Color.argb(22, 99, 102, 241),
                    999, Color.argb(95, 129, 140, 248), 1));

            LinearLayout.LayoutParams vpLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
            vpLp.setMarginEnd(dp(8));
            metaPills.addView(verPill, vpLp);
            metaPills.addView(devPill, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT));
            aboutHero.addView(metaPills, matchWithTop(8));

            TextView abBio = label(fa
                    ? "پل هوشمند و امن بلوتوثی برای انتقال دوطرفه تماس صوتی CallKit، پیامک، رمز پویا، وضعیت آنتن و کنترل شبکه بین گوشی اندروید و آیفون."
                    : "Secure local Bluetooth bridge for two-way CallKit voice, SMS, OTP sync, live signal telemetry, and remote network controls between Android and iPhone.",
                    12, MUTED, Gravity.CENTER);
            abBio.setLineSpacing(dp(3), 1f);
            aboutHero.addView(abBio, matchWithTop(12));
            aboutAurora.addView(aboutHero, new FrameLayout.LayoutParams(-1, -2));
            root.addView(aboutAurora, matchWithTop(10));

            // GitHub Repository Card
            LinearLayout ghCard = card(SURFACE, 22);
            ghCard.setOrientation(LinearLayout.VERTICAL);
            ghCard.setPadding(dp(16), dp(16), dp(16), dp(16));

            LinearLayout ghHead = row();
            ghHead.setGravity(Gravity.CENTER_VERTICAL);
            ghHead.addView(new SettingsCategoryIcon(this, 12, Color.rgb(71, 85, 105)),
                    new LinearLayout.LayoutParams(dp(42), dp(42)));
            LinearLayout ghCopy = column(0);
            TextView ghTitle = label(fa ? "صفحه رسمی گیت‌هاب پروژه" : "Official Project Repository", 15, TEXT, Gravity.START);
            ghTitle.setTypeface(uiTypeface(true));
            ghCopy.addView(ghTitle);
            ghCopy.addView(label("github.com/rezakhosh78/iTamas", 11, Color.rgb(56, 189, 248), Gravity.START), matchWithTop(2));
            ghHead.addView(ghCopy, weightedWithStart(12));
            ghCard.addView(ghHead);

            TextView ghDesc = label(fa
                    ? "دریافت آخرین نسخه‌های رایگان، یادداشت تغییرات و انتشارهای رسمی پروژه در گیت‌هاب."
                    : "Get the latest free releases, changelogs, and official updates.",
                    12, MUTED, Gravity.START);
            ghDesc.setLineSpacing(dp(2), 1f);
            ghCard.addView(ghDesc, matchWithTop(10));

            TextView openGhBtn = tintedButton(fa ? "مشاهده در گیت‌هاب ‹" : "View on GitHub ›", BLUE);
            openGhBtn.setOnClickListener(v -> openProjectURL(DonationManager.GITHUB_URL));
            ghCard.addView(openGhBtn, matchWithTop(12));
            root.addView(ghCard, matchWithTop(12));

            // Official Website Card
            LinearLayout siteCard = card(SURFACE, 22);
            siteCard.setOrientation(LinearLayout.VERTICAL);
            siteCard.setPadding(dp(16), dp(16), dp(16), dp(16));

            LinearLayout siteHead = row();
            siteHead.setGravity(Gravity.CENTER_VERTICAL);
            siteHead.addView(new SettingsCategoryIcon(this, 13, PRIMARY),
                    new LinearLayout.LayoutParams(dp(42), dp(42)));
            LinearLayout siteCopy = column(0);
            TextView siteTitle = label(fa ? "وب‌سایت رسمی iTamas" : "Official Website", 15, TEXT, Gravity.START);
            siteTitle.setTypeface(uiTypeface(true));
            siteCopy.addView(siteTitle);
            siteCopy.addView(label("https://itamas.ir", 11, PRIMARY, Gravity.START), matchWithTop(2));
            siteHead.addView(siteCopy, weightedWithStart(12));
            siteCard.addView(siteHead);

            TextView siteDesc = label(fa
                    ? "آموزش ویدیویی و گام‌به‌گام نصب روی اندروید و آیفون، دانلود مستقیم نسخه‌ها و راهنمای کامل."
                    : "Video tutorials, step-by-step Android & iPhone guides, and direct downloads.",
                    12, MUTED, Gravity.START);
            siteDesc.setLineSpacing(dp(2), 1f);
            siteCard.addView(siteDesc, matchWithTop(10));

            TextView openSiteBtn = tintedButton(fa ? "ورود به سایت ‹" : "Visit Website ›", PRIMARY);
            openSiteBtn.setOnClickListener(v -> openProjectURL(DonationManager.WEBSITE_URL));
            siteCard.addView(openSiteBtn, matchWithTop(12));
            root.addView(siteCard, matchWithTop(12));

            // Voluntary Support Card
            LinearLayout donLinkCard = card(SURFACE, 22);
            donLinkCard.setOrientation(LinearLayout.HORIZONTAL);
            donLinkCard.setGravity(Gravity.CENTER_VERTICAL);
            donLinkCard.setPadding(dp(14), dp(14), dp(14), dp(14));
            donLinkCard.setClickable(true);
            donLinkCard.setFocusable(true);
            animateButton(donLinkCard);
            donLinkCard.addView(new SettingsCategoryIcon(this, 9, Color.rgb(244, 63, 94)),
                    new LinearLayout.LayoutParams(dp(42), dp(42)));
            LinearLayout dlCopy = column(0);
            TextView dlTitle = label(fa ? "حمایت مالی از توسعه iTamas" : "Support iTamas Development", 14, TEXT, Gravity.START);
            dlTitle.setTypeface(uiTypeface(true));
            dlCopy.addView(dlTitle);
            dlCopy.addView(label(fa ? "کمک داوطلبانه با هر مبلغ دلخواه" : "Voluntary donation with any amount", 11, MUTED, Gravity.START), matchWithTop(2));
            donLinkCard.addView(dlCopy, weightedWithStart(12));
            TextView dlArrow = label(fa ? "‹" : "›", 22, Color.rgb(244, 63, 94), Gravity.CENTER);
            dlArrow.setTypeface(uiTypeface(true));
            donLinkCard.addView(dlArrow, new LinearLayout.LayoutParams(dp(24), dp(32)));
            donLinkCard.setOnClickListener(v -> {
                settingsSection = 9;
                showPage(Page.SETTINGS);
            });
            root.addView(donLinkCard, matchWithTop(12));

            TextView rightsNote = label("© 2026 ReZa Kh (RKh) · All Rights Reserved", 11, MUTED, Gravity.CENTER);
            rightsNote.setTextDirection(View.TEXT_DIRECTION_LTR);
            root.addView(rightsNote, matchWithTop(14));
        }
        refreshItamasStatus();
        if (settingsSection != 5 && settingsSection != 7 && android.animation.ValueAnimator.areAnimatorsEnabled()) {
            for (int c = 1; c < root.getChildCount(); c++) {
                View child = root.getChildAt(c);
                child.setAlpha(0f);
                child.setTranslationY(dp(10));
                child.animate().alpha(1f).translationY(0f).setDuration(230)
                        .setStartDelay(Math.min(c, 8) * 35L).start();
            }
        }
        return scroll(root);
    }

    private void showSetupWizard(boolean startInSteps) {
        if (shellRoot == null) return;
        if (wizardOverlay != null) {
            shellRoot.removeView(wizardOverlay);
            wizardOverlay = null;
        }
        if (bottomBar != null) bottomBar.setVisibility(View.GONE);
        wizardOverlay = new SetupWizardOverlay(this, new SetupWizardOverlay.Host() {
            @Override public boolean isDarkMode() { return darkMode; }
            @Override public Typeface regularFont() { return uiTypeface(false); }
            @Override public Typeface boldFont() { return uiTypeface(true); }
            @Override public boolean hasVendorSettings() {
                return powerFamily() != BackgroundAccessPolicy.Family.OTHER;
            }
            @Override public void openVendorSettings() { openDevicePowerSettings(); }
            @Override public String batteryGuide(boolean fa) {
                String general = fa
                        ? "برای دریافت تماس و پیامک با صفحهٔ خاموش، در اطلاعات iTamas روی «باتری» بزنید. «اجازهٔ فعالیت در پس‌زمینه» را روشن کنید و در صورت وجود «بدون محدودیت» را انتخاب کنید. سپس به برنامه برگردید. مصرف باتری ممکن است بیشتر شود."
                        : "For calls and texts while the screen is off, open Battery in App info. Enable Allow background usage and select Unrestricted if available. Then return here. Battery use may increase.";
                String vendor = vendorGuide(fa);
                return general + (vendor.isEmpty() ? "" : "\n\n" + vendor) + "\n\n" + backgroundSummary();
            }
            @Override public boolean isStepDone(int stepIndex) {
                switch (stepIndex) {
                    case 0:
                        try {
                            return android.provider.Settings.Global.getInt(
                                    getContentResolver(),
                                    android.provider.Settings.Global.DEVELOPMENT_SETTINGS_ENABLED, 0) == 1;
                        } catch (Exception ignored) { return false; }
                    case 1:
                        return checkSelfPermission(Manifest.permission.CALL_PHONE) == PackageManager.PERMISSION_GRANTED
                                && checkSelfPermission(Manifest.permission.READ_PHONE_STATE) == PackageManager.PERMISSION_GRANTED
                                && (Build.VERSION.SDK_INT < 33 || checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED)
                                && (Build.VERSION.SDK_INT < 31 || hasVoBLEPermissions());
                    case 2:
                        return ItamasBridgeManager.get(MainActivity.this).bridgeRunning();
                    case 3:
                        return dialerRoleHeld();
                    case 4:
                        return checkSelfPermission(Manifest.permission.SEND_SMS) == PackageManager.PERMISSION_GRANTED
                                && checkSelfPermission(Manifest.permission.RECEIVE_SMS) == PackageManager.PERMISSION_GRANTED
                                && checkSelfPermission(Manifest.permission.READ_SMS) == PackageManager.PERMISSION_GRANTED;
                    case SetupWizardOverlay.BATTERY_STEP:
                        return backgroundReady() && standbyBucket() >= 0;
                    default:
                        return false;
                }
            }
            @Override public void performStepAction(int stepIndex) {
                switch (stepIndex) {
                    case 0: {
                        try {
                            startActivity(new android.content.Intent(
                                    android.provider.Settings.ACTION_DEVICE_INFO_SETTINGS));
                        } catch (Exception fallback) {
                            try {
                                startActivity(new android.content.Intent(android.provider.Settings.ACTION_SETTINGS));
                            } catch (Exception ignored) { }
                        }
                        break;
                    }
                    case 1: {
                        java.util.ArrayList<String> req = new java.util.ArrayList<>();
                        String[] core = {
                                Manifest.permission.CALL_PHONE,
                                Manifest.permission.READ_PHONE_STATE,
                                Manifest.permission.READ_PHONE_NUMBERS,
                                Manifest.permission.READ_CONTACTS
                        };
                        for (String p : core) {
                            if (checkSelfPermission(p) != PackageManager.PERMISSION_GRANTED) req.add(p);
                        }
                        if (Build.VERSION.SDK_INT >= 33
                                && checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED) {
                            req.add(Manifest.permission.POST_NOTIFICATIONS);
                        }
                        if (Build.VERSION.SDK_INT >= 31) {
                            if (checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) != PackageManager.PERMISSION_GRANTED)
                                req.add(Manifest.permission.BLUETOOTH_CONNECT);
                            if (checkSelfPermission(Manifest.permission.BLUETOOTH_ADVERTISE) != PackageManager.PERMISSION_GRANTED)
                                req.add(Manifest.permission.BLUETOOTH_ADVERTISE);
                        }
                        if (!req.isEmpty()) {
                            requestPermissions(req.toArray(new String[0]), 101);
                        } else if (wizardOverlay != null) {
                            wizardOverlay.refreshLiveState();
                        }
                        break;
                    }
                    case 2: {
                        // Start Wireless Debugging pairing + pairing-code notification immediately
                        // and open Developer Options / Wireless Debugging cleanly.
                        DirectSetupDialog.startWirelessPairingNow(MainActivity.this);
                        break;
                    }
                    case 3:
                        requestDialerRole();
                        break;
                    case 4: {
                        java.util.ArrayList<String> smsReq = new java.util.ArrayList<>();
                        for (String p : new String[]{
                                Manifest.permission.SEND_SMS,
                                Manifest.permission.RECEIVE_SMS,
                                Manifest.permission.READ_SMS
                        }) {
                            if (checkSelfPermission(p) != PackageManager.PERMISSION_GRANTED) smsReq.add(p);
                        }
                        if (!smsReq.isEmpty()) {
                            requestPermissions(smsReq.toArray(new String[0]), 101);
                        } else if (wizardOverlay != null) {
                            wizardOverlay.refreshLiveState();
                        }
                        break;
                    }
                    case SetupWizardOverlay.BATTERY_STEP:
                        if (!tryPowerPage(new Intent(android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                                Uri.parse("package:" + getPackageName())))) {
                            tryPowerPage(new Intent(android.provider.Settings.ACTION_IGNORE_BATTERY_OPTIMIZATION_SETTINGS));
                        }
                        break;
                }
            }
            @Override public void onLanguageToggled() {
                String nextLang = AppLocalization.isPersian() ? "en" : "fa";
                AppLocalization.setLanguage(MainActivity.this, nextLang);
                recreate();
            }
            @Override public void onLanguageSelected(String lang) {
                if ((AppLocalization.isPersian() && "fa".equals(lang))
                        || (!AppLocalization.isPersian() && "en".equals(lang))) return;
                AppLocalization.setLanguage(MainActivity.this, lang);
                recreate();
            }
            @Override public void onWizardFinished() {
                getSharedPreferences("setup_guide", MODE_PRIVATE).edit()
                        .putBoolean("onboarding_v35_done", true).apply();
                dismissSetupWizard();
            }
        }, startInSteps);
        wizardOverlay.setElevation(dp(24));
        shellRoot.addView(wizardOverlay, new ViewGroup.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.MATCH_PARENT));
        getWindow().setStatusBarColor(darkMode ? Color.BLACK : Color.rgb(250, 251, 255));
        getWindow().setNavigationBarColor(darkMode ? Color.BLACK : Color.rgb(241, 245, 249));
        getWindow().getDecorView().setSystemUiVisibility(darkMode ? 0
                : View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR | View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR);
    }

    private void dismissSetupWizard() {
        if (shellRoot != null && wizardOverlay != null) {
            shellRoot.removeView(wizardOverlay);
            wizardOverlay = null;
        }
        if (bottomBar != null) bottomBar.setVisibility(View.VISIBLE);
        configureWindow();
    }

    private void setupGuide(LinearLayout root, boolean standalone) {
        boolean fa = AppLocalization.isPersian();
        HomeVisuals.AuroraAccentBanner guideAurora = new HomeVisuals.AuroraAccentBanner(
                this, darkMode, Color.rgb(20, 184, 166), Color.rgb(14, 165, 233));
        guideAurora.setCornerDp(24f);
        guideAurora.setElevation(dp(4));

        LinearLayout guideHero = new LinearLayout(this);
        guideHero.setOrientation(LinearLayout.VERTICAL);
        guideHero.setPadding(dp(16), dp(16), dp(16), dp(16));

        LinearLayout ghTop = row();
        ghTop.setGravity(Gravity.CENTER_VERTICAL);
        ghTop.addView(new SettingsCategoryIcon(this, 7, Color.rgb(13, 148, 136)),
                new LinearLayout.LayoutParams(dp(48), dp(48)));
        LinearLayout ghCopy = column(0);
        TextView ghTitle = label(fa ? "راه‌اندازی سریع اندروید و آیفون" : "Quick Android & iPhone Setup", 15, TEXT, Gravity.START);
        ghTitle.setTypeface(uiTypeface(true));
        ghCopy.addView(ghTitle);
        ghCopy.addView(label(fa ? "مراحل زیر را به ترتیب تکمیل کنید تا تماس و پیامک فعال شود."
                : "Complete the steps below to enable calls & SMS bridge.", 12, MUTED, Gravity.START), matchWithTop(2));
        LinearLayout.LayoutParams ghLp = weighted();
        ghLp.setMarginStart(dp(12));
        ghTop.addView(ghCopy, ghLp);
        guideHero.addView(ghTop);

        HomeVisuals.ShimmerActionButton wizardLaunch = shimmerCtaButton(
                fa ? "اجرای راهنمای گام‌به‌گام" : "Start Setup Guide", true);
        wizardLaunch.setOnClickListener(v -> showSetupWizard(true));
        guideHero.addView(wizardLaunch, matchWithTop(14));

        guideAurora.addView(guideHero, new FrameLayout.LayoutParams(-1, -2));
        root.addView(guideAurora, matchWithTop(10));
        String[] titles = fa ? new String[]{"۱. مجوزهای اندروید", "۲. برنامه پیش‌فرض تماس و سیم‌کارت",
                "۳. راه‌اندازی سرویس صدا", "۴. سرویس برنامه و پیامک", "۵. آماده‌سازی آیفون", "۶. اتصال و بررسی"}
                : new String[]{"1. Android permissions", "2. Default dialer and calling SIM",
                "3. Start the audio service", "4. App service and SMS", "5. Prepare iPhone", "6. Pair and verify"};
        String[] details = fa ? new String[]{
                "مجوز تلفن و تماس، خواندن وضعیت سیم‌کارت، پیامک و اعلان‌ها را در درخواست‌های برنامه تأیید کنید. برای نمایش مخاطبین، دسترسی مخاطبین را از صفحه مخاطبین فعال کنید. بلوتوث را روشن بگذارید و مجوز دستگاه‌های نزدیک را بدهید.",
                "در تنظیمات اندروید، iTamas را به‌عنوان برنامه پیش‌فرض تلفن انتخاب کنید. سپس در بخش تماس‌ها یا «تماس و صدا»، سیم‌کارت موردنظر برای تماس را انتخاب کنید.",
                "در «تماس و صدا» وارد «راه‌اندازی پل صوتی» شوید و اتصال مستقیم (Wireless Debugging) را طبق راهنما فعال کنید. سپس وضعیت آن را در «سلامت سیستم» بررسی کنید.",
                "در بخش «عیب‌یابی» (قسمت عامل و دسترسی‌ها)، عامل را بررسی و اجرا کنید. برای همگام‌سازی پیامک، مجوز پیامک را در «تماس و صدا» فعال کنید. برنامه را هنگام جفت‌سازی باز نگه دارید.",
                "روی آیفون برنامه iTamas را باز کنید. برای اتصال نزدیک، بلوتوث و مجوزهای درخواستی برنامه را فعال کنید. برای اتصال از طریق شبکه، هر دو دستگاه را به یک شبکه قابل‌دسترسی مشترک یا شبکه خصوصی تنظیم‌شده وصل کنید.",
                "در اندروید روی «اتصال به آیفون» بزنید. در آیفون دستگاه اندرویدی را از بخش بلوتوث انتخاب کنید. درخواست‌های تأیید دو دستگاه را بپذیرید. پس از اتصال، وضعیت داشبورد و «سلامت سیستم» را بررسی کنید و یک تماس آزمایشی بگیرید."
        } : new String[]{
                "Grant phone, calling, SIM status, SMS and notification permissions when prompted. Allow contacts from the Contacts page. Turn on Bluetooth and allow nearby devices.",
                "Set iTamas as the default phone app in Android settings. Select your calling SIM in Calls or Calls and Audio.",
                "Open Audio Bridge setup under Calls and Audio. Enable Direct Connection (Wireless Debugging) and start the service. Check System health.",
                "Save the Agent configuration and start its service. Allow SMS permissions under Messages to sync texts. Keep the app open while pairing.",
                "Open iTamas on iPhone. For nearby pairing, enable Bluetooth and requested permissions. For network pairing, connect both devices to a reachable shared or configured private network.",
                "Tap Connect To iPhone on Android to start pairing. On iPhone open the add/connect Android screen and select the Android device. Confirm pairing on both devices. Check the dashboard and System health, then place a test call."
        };
        int[] stepIcons = {
                android.R.drawable.ic_lock_idle_lock,
                getResources().getIdentifier("line_sym_action_call", "drawable", getPackageName()),
                getResources().getIdentifier("line_ic_btn_speak_now", "drawable", getPackageName()),
                getResources().getIdentifier("line_sym_action_email", "drawable", getPackageName()),
                android.R.drawable.stat_sys_data_bluetooth,
                android.R.drawable.ic_menu_share
        };
        int[] stepColors = {BLUE, PRIMARY, CYAN, Color.rgb(139, 92, 246), Color.rgb(14, 165, 233), SUCCESS};
        for (int i = 0; i < titles.length; i++) {
            int accent = stepColors[i % stepColors.length];
            LinearLayout card = card(SURFACE, 22);
            card.setOrientation(LinearLayout.VERTICAL);
            card.setPadding(dp(16), dp(15), dp(16), dp(15));
            LinearLayout header = row();
            header.setGravity(Gravity.CENTER_VERTICAL);
            ImageView badgeIcon = icon(stepIcons[i], accent, 38);
            badgeIcon.setPadding(dp(8), dp(8), dp(8), dp(8));
            badgeIcon.setBackground(rounded(Color.argb(darkMode ? 48 : 26, Color.red(accent), Color.green(accent), Color.blue(accent)), 12, 0, 0));
            header.addView(badgeIcon, new LinearLayout.LayoutParams(dp(38), dp(38)));
            TextView title = label(titles[i], 15, TEXT, Gravity.START | Gravity.CENTER_VERTICAL);
            title.setTypeface(uiTypeface(true));
            LinearLayout.LayoutParams tp = new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1);
            tp.setMarginStart(dp(12));
            header.addView(title, tp);
            guideChecks[i] = new GuideCheckBadgeView(this, SUCCESS, MUTED, darkMode);
            header.addView(guideChecks[i], new LinearLayout.LayoutParams(dp(30), dp(30)));
            card.addView(header);
            TextView body = label(details[i], 13, MUTED, Gravity.START);
            body.setLineSpacing(dp(3), 1f);
            card.addView(body, matchWithTop(10));
            int step = i;
            TextView action = tintedButton(fa ? "انجام این مرحله  ‹" : "Open this step  ›", accent);
            action.setOnClickListener(v -> openGuideStep(step));
            guideActions[i] = action;
            card.addView(action, matchWithTop(12));
            if (android.animation.ValueAnimator.areAnimatorsEnabled()) {
                card.setAlpha(0f);
                card.setTranslationY(dp(12));
                card.animate().alpha(1f).translationY(0f).setStartDelay(i * 45L).setDuration(240).start();
            }
            root.addView(card, matchWithTop(10));
        }
        refreshGuideChecks();
    }

    private void refreshGuideChecks() {
        if (guideChecks[0] == null) return;
        boolean permissions = checkSelfPermission(Manifest.permission.CALL_PHONE) == PackageManager.PERMISSION_GRANTED
                && checkSelfPermission(Manifest.permission.READ_PHONE_STATE) == PackageManager.PERMISSION_GRANTED
                && checkSelfPermission(Manifest.permission.READ_CONTACTS) == PackageManager.PERMISSION_GRANTED
                && (Build.VERSION.SDK_INT < 31 || hasVoBLEPermissions());
        boolean messagesReady = checkSelfPermission(Manifest.permission.SEND_SMS) == PackageManager.PERMISSION_GRANTED
                && checkSelfPermission(Manifest.permission.RECEIVE_SMS) == PackageManager.PERMISSION_GRANTED;
        boolean[] ready = {permissions, dialerRoleHeld(), pcmBridgeRunning(), agentOnline && messagesReady,
                getSharedPreferences("setup_guide", MODE_PRIVATE).getBoolean("iphone_ready", false),
                BridgeConnectionState.wlanConnected() || com.itamas.voble.VoBLEGatewayService.isAuthenticated()};
        for (int i = 0; i < guideChecks.length; i++) {
            guideChecks[i].setChecked(ready[i], true);
            if (guideActions[i] != null) guideActions[i].setVisibility(ready[i] ? View.GONE : View.VISIBLE);
        }
    }

    private void openGuideStep(int step) {
        switch (step) {
            case 0 -> {
                String[] missing = RuntimePermissionPolicy.missingPermissions(Build.VERSION.SDK_INT,
                        checkSelfPermission(Manifest.permission.CALL_PHONE) == PackageManager.PERMISSION_GRANTED,
                        checkSelfPermission(Manifest.permission.SEND_SMS) == PackageManager.PERMISSION_GRANTED,
                        checkSelfPermission(Manifest.permission.RECEIVE_SMS) == PackageManager.PERMISSION_GRANTED,
                        checkSelfPermission(Manifest.permission.READ_PHONE_STATE) == PackageManager.PERMISSION_GRANTED,
                        checkSelfPermission(Manifest.permission.READ_PHONE_NUMBERS) == PackageManager.PERMISSION_GRANTED,
                        Build.VERSION.SDK_INT < 33 || checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) == PackageManager.PERMISSION_GRANTED,
                        Build.VERSION.SDK_INT < 31 || checkSelfPermission(Manifest.permission.BLUETOOTH_CONNECT) == PackageManager.PERMISSION_GRANTED,
                        Build.VERSION.SDK_INT < 31 || checkSelfPermission(Manifest.permission.BLUETOOTH_ADVERTISE) == PackageManager.PERMISSION_GRANTED);
                if (missing.length > 0) requestPermissions(missing, 101);
                else if (checkSelfPermission(Manifest.permission.READ_CONTACTS) != PackageManager.PERMISSION_GRANTED)
                    showPage(Page.CONTACTS);
                else { settingsSection = 1; showPage(Page.SETTINGS); }
            }
            case 1 -> {
                settingsSection = 1;
                showPage(Page.SETTINGS);
                if (!dialerRoleHeld()) requestDialerRole();
                else chooseDefaultCallAccount();
            }
            case 2 -> { settingsSection = 1; showPage(Page.SETTINGS); }
            case 3 -> {
                if (agentOnline) {
                    settingsSection = 1;
                    showPage(Page.SETTINGS);
                } else {
                    settingsSection = -1;
                    showPage(Page.DEBUG);
                }
            }
            case 4 -> {
                new AlertDialog.Builder(this).setMessage(AppLocalization.isPersian()
                        ? "پس از روشن‌کردن بلوتوث و آماده‌کردن iTamas در آیفون، این مرحله را علامت بزنید."
                        : "After enabling Bluetooth and preparing iTamas on iPhone, mark this step complete.")
                        .setPositiveButton(AppLocalization.isPersian() ? "آیفون آماده است" : "iPhone is ready", (d, which) -> {
                            getSharedPreferences("setup_guide", MODE_PRIVATE).edit().putBoolean("iphone_ready", true).apply();
                            refreshGuideChecks();
                        }).setNegativeButton(AppLocalization.t("Cancel"), null).show();
            }
            case 5 -> openConnectionPage(true);
        }
    }

    private TextView feedbackPasteButton(EditText input, String title) {
        input.setLongClickable(true);
        input.setSelectAllOnFocus(false);
        input.setGravity(Gravity.TOP | Gravity.START);
        TextView button = secondaryButton(title);
        button.setOnClickListener(ignored -> {
            ClipboardManager clipboard = getSystemService(ClipboardManager.class);
            android.content.ClipData clip = clipboard == null ? null : clipboard.getPrimaryClip();
            if (clip == null || clip.getItemCount() == 0 || clip.getItemAt(0).getText() == null) {
                toast(AppLocalization.t("Clipboard has no pastable text")); return;
            }
            int start = Math.max(0, input.getSelectionStart());
            int end = Math.max(0, input.getSelectionEnd());
            input.getText().replace(Math.min(start, end), Math.max(start, end), clip.getItemAt(0).getText());
            input.requestFocus();
        });
        return button;
    }

    private void openProjectURL(String url) {
        try {
            startActivity(new Intent(Intent.ACTION_VIEW, Uri.parse(url)));
        } catch (android.content.ActivityNotFoundException ignored) {
            toast(AppLocalization.t("No browser to open web pages"));
        }
    }

    private void openPairingPage() { openConnectionPage(false); }

    private void openVoBLEAuthenticationPage() { openConnectionPage(true); }

    private LinearLayout.LayoutParams weightedWithBoth(int marginDp) {
        LinearLayout.LayoutParams p = new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1);
        p.setMarginStart(dp(marginDp));
        p.setMarginEnd(dp(marginDp));
        return p;
    }

    private LinearLayout settingsQuickStatusPill(String title, boolean active, View.OnClickListener onClick) {
        int clr = active ? PRIMARY : DANGER;
        LinearLayout pill = row();
        pill.setGravity(Gravity.CENTER);
        pill.setPadding(dp(8), dp(7), dp(8), dp(7));
        pill.setBackground(rounded(
                Color.argb(darkMode ? 36 : 20, Color.red(clr), Color.green(clr), Color.blue(clr)),
                14,
                Color.argb(darkMode ? 90 : 58, Color.red(clr), Color.green(clr), Color.blue(clr)),
                1));
        HomeVisuals.LiveStatusOrbView orb = new HomeVisuals.LiveStatusOrbView(this);
        orb.setState(active, clr);
        LinearLayout.LayoutParams oLp = new LinearLayout.LayoutParams(dp(12), dp(12));
        oLp.setMarginEnd(dp(5));
        pill.addView(orb, oLp);
        TextView lbl = label(title, 11, clr, Gravity.CENTER);
        lbl.setTypeface(uiTypeface(true));
        lbl.setSingleLine(true);
        pill.addView(lbl, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        if (onClick != null) {
            pill.setOnClickListener(onClick);
            animateButton(pill);
        }
        return pill;
    }

    private LinearLayout settingsRowStatusPill(String text, boolean pulseActive, int color) {
        LinearLayout pill = row();
        pill.setGravity(Gravity.CENTER_VERTICAL);
        pill.setPadding(dp(8), dp(4), dp(9), dp(4));
        pill.setBackground(rounded(
                Color.argb(darkMode ? 40 : 22, Color.red(color), Color.green(color), Color.blue(color)),
                12,
                Color.argb(darkMode ? 90 : 60, Color.red(color), Color.green(color), Color.blue(color)),
                1));
        HomeVisuals.LiveStatusOrbView orb = new HomeVisuals.LiveStatusOrbView(this);
        orb.setState(pulseActive, color);
        LinearLayout.LayoutParams oLp = new LinearLayout.LayoutParams(dp(11), dp(11));
        oLp.setMarginEnd(dp(4));
        pill.addView(orb, oLp);
        TextView lbl = label(text, 10, color, Gravity.CENTER);
        lbl.setTypeface(uiTypeface(true));
        lbl.setSingleLine(true);
        pill.addView(lbl, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        return pill;
    }

    private View voBLEAuthenticationPage() {
        LinearLayout root = pageRoot();
        boolean fa = AppLocalization.isPersian();
        boolean paired = com.itamas.voble.VoBLEGatewayService.hasStoredCredential(this);
        boolean authenticated = com.itamas.voble.VoBLEGatewayService.isAuthenticated();

        TextView title = label(fa ? "جفت‌سازی با آیفون" : "Pair with iPhone", 30, TEXT, Gravity.START);
        title.setTag("airsim-page-header");
        title.setTypeface(headerTypeface());
        root.addView(title, matchWithTop(8));

        blePairingSubtitle = description(fa
                ? "برنامه آی‌تماس را روی آیفون باز کنید و روی Pair Android Device بزنید."
                : "Open iTamas on your iPhone and tap Pair Android Device.");
        root.addView(blePairingSubtitle, matchWithTop(8));

        addPairingAnimation(root);

        // Modern Aurora Glass security-code pairing card
        int initPrimary = authenticated ? Color.rgb(16, 185, 129) : Color.rgb(14, 165, 233);
        int initSecondary = authenticated ? Color.rgb(6, 182, 212) : Color.rgb(99, 102, 241);
        pairingCodeAuroraCard = new HomeVisuals.AuroraAccentBanner(this, darkMode, initPrimary, initSecondary);
        pairingCodeAuroraCard.setCornerDp(26f);
        pairingCodeAuroraCard.setElevation(dp(5));

        LinearLayout statusCard = new LinearLayout(this);
        statusCard.setOrientation(LinearLayout.VERTICAL);
        statusCard.setGravity(Gravity.CENTER_HORIZONTAL);
        statusCard.setPadding(dp(20), dp(20), dp(20), dp(20));

        // Live pulsing status badge pill with LiveStatusOrbView
        pairingBadgePill = row();
        pairingBadgePill.setGravity(Gravity.CENTER_VERTICAL);
        pairingBadgePill.setPadding(dp(12), dp(6), dp(14), dp(6));

        pairingBadgeOrb = new HomeVisuals.LiveStatusOrbView(this);
        LinearLayout.LayoutParams pbOrbLp = new LinearLayout.LayoutParams(dp(14), dp(14));
        pbOrbLp.setMarginEnd(dp(6));
        pairingBadgePill.addView(pairingBadgeOrb, pbOrbLp);

        int badgeColor = authenticated ? SUCCESS : PRIMARY;
        pairingBadgeText = label(fa
                ? (authenticated ? "متصل به آیفون" : (paired ? "در انتظار اتصال آیفون" : "آماده جفت‌سازی بلوتوث"))
                : (authenticated ? "CONNECTED TO IPHONE" : (paired ? "WAITING FOR IPHONE" : "READY TO PAIR")),
                12, badgeColor, Gravity.CENTER);
        pairingBadgeText.setTypeface(uiTypeface(true));
        pairingBadgePill.addView(pairingBadgeText, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        statusCard.addView(pairingBadgePill, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT));

        voBLEPairingCodeView = label(
                authenticated
                    ? (fa ? "اتصال امن برقرار است" : "Connected Securely")
                    : MainScreenPresentation.formatLocalizedPairingCode(
                        com.itamas.voble.VoBLEGatewayService.pendingPairingCode()),
                authenticated ? 20 : 34, authenticated ? SUCCESS : PRIMARY, Gravity.CENTER);
        voBLEPairingCodeView.setTypeface(uiTypeface(true));
        voBLEPairingCodeView.setTextDirection(View.TEXT_DIRECTION_LTR);
        voBLEPairingCodeView.setLayoutDirection(View.LAYOUT_DIRECTION_LTR);
        voBLEPairingCodeView.setLetterSpacing(authenticated ? 0f : 0.12f);
        voBLEPairingCodeView.setPadding(dp(20), dp(15), dp(20), dp(15));
        voBLEPairingCodeView.setBackground(rounded(
                darkMode ? Color.argb(115, 11, 17, 30) : Color.argb(195, 240, 247, 255),
                18, Color.argb(darkMode ? 95 : 70, Color.red(badgeColor), Color.green(badgeColor), Color.blue(badgeColor)), 1));
        statusCard.addView(voBLEPairingCodeView, matchWithTop(14));

        blePairingInstruction = label("", 13, MUTED, Gravity.CENTER);
        statusCard.addView(blePairingInstruction, matchWithTop(12));

        pairingCodeAuroraCard.addView(statusCard, new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        root.addView(pairingCodeAuroraCard, matchWithTop(14));

        renderVoBLEAuthenticationStatus();

        pairingPrimaryAction = new HomeVisuals.ShimmerActionButton(this);
        pairingPrimaryAction.setConnectedStyle(authenticated);
        pairingPrimaryAction.setText(fa
                ? (authenticated ? "بررسی مجدد اتصال بلوتوث" : "آماده‌سازی برای جفت‌سازی")
                : (authenticated ? "Refresh Bluetooth Link" : "Ready for iPhone"));
        pairingPrimaryAction.setTextSize(15);
        pairingPrimaryAction.setTextColor(Color.WHITE);
        pairingPrimaryAction.setTypeface(uiTypeface(true));
        pairingPrimaryAction.setGravity(Gravity.CENTER);
        pairingPrimaryAction.setMaxLines(1);
        pairingPrimaryAction.setEllipsize(TextUtils.TruncateAt.END);
        pairingPrimaryAction.setShowActionBadge(true);
        pairingPrimaryAction.setMinHeight(dp(50));
        pairingPrimaryAction.setPaddingRelative(dp(22), dp(12), dp(42), dp(12));
        pairingPrimaryAction.setElevation(0f);
        pairingPrimaryAction.setOnClickListener(ignored -> {
            com.itamas.voble.VoBLEGatewayService.start(this);
            toast(fa ? "سرویس بلوتوث آماده جفت‌سازی است" : "Bluetooth gateway ready for pairing");
            openVoBLEAuthenticationPage();
        });
        animateButton(pairingPrimaryAction);
        root.addView(pairingPrimaryAction, matchWithTop(16));

        TextView disconnect = secondaryButton(AppLocalization.t("Disconnect"));
        disconnect.setMinHeight(dp(46));
        disconnect.setTextColor(DANGER);
        disconnect.setBackground(rounded(
                darkMode ? Color.argb(38, 244, 63, 94) : Color.argb(22, 244, 63, 94),
                16, Color.argb(darkMode ? 95 : 70, 244, 63, 94), 1));
        disconnect.setOnClickListener(ignored -> {
            boolean bleOrWlan = BridgeConnectionState.wlanConnected()
                    || com.itamas.voble.VoBLEGatewayService.isAuthenticated();
            RemoteRelayClient relay = RemoteRelayClient.get(this);
            if (bleOrWlan) {
                BridgeConnectionState.disconnect(this);
            }
            if (relay.isEnabled() || relay.isConnected()) {
                relay.disconnect();
            }
            connectingUntil = 0;
            renderConnectionState();
            renderVoBLEAuthenticationStatus();
            toast(AppLocalization.isPersian() ? "اتصال قطع شد" : "Disconnected");
        });
        animateButton(disconnect);
        root.addView(disconnect, matchWithTop(10));

        voBLEClearCredentialButton = secondaryButton(AppLocalization.isPersian()
                ? "حذف جفت‌سازی آیفون" : "Unpair iPhone");
        voBLEClearCredentialButton.setTextColor(paired ? DANGER : MUTED);
        voBLEClearCredentialButton.setBackground(rounded(
                darkMode ? Color.argb(34, 244, 63, 94) : Color.argb(18, 244, 63, 94),
                16, Color.argb(darkMode ? 85 : 55, 244, 63, 94), 1));
        voBLEClearCredentialButton.setEnabled(paired);
        animateButton(voBLEClearCredentialButton);
        voBLEClearCredentialButton.setOnClickListener(ignored -> showPersianDialog(new AlertDialog.Builder(this)
                .setTitle(AppLocalization.isPersian() ? "حذف جفت‌سازی آیفون؟" : "Unpair iPhone?")
                .setMessage(AppLocalization.isPersian()
                        ? "کلید اتصال بلوتوث پاک می‌شود و می‌توانید آیفون را دوباره جفت کنید."
                        : "This removes the Bluetooth pairing key so you can pair your iPhone again.")
                .setPositiveButton(AppLocalization.isPersian() ? "حذف و جفت‌سازی مجدد" : "Unpair", (dialog, which) -> {
                    com.itamas.voble.VoBLEGatewayService.clearStoredCredential(this);
                    com.itamas.voble.VoBLEGatewayService.start(this);
                    handler.postDelayed(() -> {
                        toast(AppLocalization.isPersian() ? "جفت‌سازی حذف شد و آماده اتصال جدید است" : "Unpaired and ready for a new iPhone");
                        openVoBLEAuthenticationPage();
                    }, 150);
                })
                .setNegativeButton(AppLocalization.t("Cancel"), null)
                .create()));
        root.addView(voBLEClearCredentialButton, matchWithTop(10));

        // Smooth staggered entrance animations matching Home screen
        if (android.animation.ValueAnimator.areAnimatorsEnabled()) {
            View[] animatedBlocks = {pairingAuroraHero, pairingCodeAuroraCard, pairingPrimaryAction};
            for (int i = 0; i < animatedBlocks.length; i++) {
                View block = animatedBlocks[i];
                if (block == null) continue;
                block.setAlpha(0f);
                block.setTranslationY(dp(14));
                block.animate()
                        .alpha(1f)
                        .translationY(0f)
                        .setStartDelay(i * 65L)
                        .setDuration(300L)
                        .setInterpolator(new android.view.animation.DecelerateInterpolator(1.7f))
                        .start();
            }
        }
        return scroll(root);
    }

    private void renderVoBLEAuthenticationStatus() {
        boolean fa = AppLocalization.isPersian();
        boolean stored = com.itamas.voble.VoBLEGatewayService.hasStoredCredential(this);
        boolean authenticated = com.itamas.voble.VoBLEGatewayService.isAuthenticated();
        String pairingCode = com.itamas.voble.VoBLEGatewayService.pendingPairingCode();
        String formatted = MainScreenPresentation.formatPairingCode(pairingCode);
        boolean hasCode = !"--- ---".equals(formatted);

        int badgeClr = authenticated ? SUCCESS : (hasCode ? WARNING : PRIMARY);
        if (pairingBadgeOrb != null) {
            pairingBadgeOrb.setState(authenticated || hasCode || bluetoothEnabled(), badgeClr);
        }
        if (pairingBadgeText != null) {
            pairingBadgeText.setText(fa
                    ? (authenticated ? "متصل به آیفون" : (hasCode ? "کد امنیتی آماده تأیید" : (stored ? "در انتظار اتصال آیفون" : "آماده جفت‌سازی بلوتوث")))
                    : (authenticated ? "CONNECTED TO IPHONE" : (hasCode ? "SECURITY CODE READY" : (stored ? "WAITING FOR IPHONE" : "READY TO PAIR"))));
            pairingBadgeText.setTextColor(badgeClr);
        }
        if (pairingBadgePill != null) {
            pairingBadgePill.setBackground(rounded(
                    Color.argb(darkMode ? 44 : 24, Color.red(badgeClr), Color.green(badgeClr), Color.blue(badgeClr)),
                    16,
                    Color.argb(darkMode ? 95 : 65, Color.red(badgeClr), Color.green(badgeClr), Color.blue(badgeClr)),
                    1));
        }
        if (pairingCodeAuroraCard != null) {
            if (authenticated) {
                pairingCodeAuroraCard.setAccentColors(Color.rgb(16, 185, 129), Color.rgb(6, 182, 212));
            } else if (hasCode) {
                pairingCodeAuroraCard.setAccentColors(Color.rgb(245, 158, 11), Color.rgb(99, 102, 241));
            } else {
                pairingCodeAuroraCard.setAccentColors(Color.rgb(14, 165, 233), Color.rgb(99, 102, 241));
            }
        }
        if (pairingPrimaryAction != null) {
            pairingPrimaryAction.setConnectedStyle(authenticated);
            pairingPrimaryAction.setText(fa
                    ? (authenticated ? "بررسی مجدد اتصال بلوتوث" : "آماده‌سازی برای جفت‌سازی")
                    : (authenticated ? "Refresh Bluetooth Link" : "Ready for iPhone"));
        }

        if (blePairingSubtitle != null) {
            blePairingSubtitle.setText(AppLocalization.isPersian()
                    ? (authenticated ? "آیفون متصل است و تماس و پیامک آماده استفاده هستند."
                        : hasCode ? "کد امنیتی ۶ رقمی زیر را در گوشی آیفون وارد کنید."
                        : "برنامه آی‌تماس را روی آیفون باز کنید و روی Pair Android Device بزنید.")
                    : (authenticated ? "Your iPhone is connected and ready for calls and SMS."
                        : hasCode ? "Enter the 6-digit security code below on your iPhone."
                        : "Open iTamas on your iPhone and tap Pair Android Device."));
        }
        if (blePairingInstruction != null) {
            blePairingInstruction.setVisibility(authenticated ? View.GONE : View.VISIBLE);
            blePairingInstruction.setText(AppLocalization.isPersian()
                    ? (hasCode ? "کد ۶ رقمی بالا را در گوشی آیفون وارد کنید." : "بلوتوث این گوشی روشن و قابل شناسایی است.")
                    : (hasCode ? "Enter the 6-digit code above on your iPhone." : "Bluetooth is active and discoverable for iTamas."));
        }
        if (voBLEPairingCodeView != null) {
            boolean showCode = hasCode && !authenticated;
            if (showCode) {
                String localizedCode = AppLocalization.localizedDigits(formatted);
                voBLEPairingCodeView.setText(localizedCode);
                voBLEPairingCodeView.setTypeface(fa
                        ? uiTypeface(true)
                        : Typeface.create("sans-serif", Typeface.BOLD));
                voBLEPairingCodeView.getPaint().setFakeBoldText(false);
                voBLEPairingCodeView.setFontFeatureSettings("tnum");
                // Keep LTR order for the 6-digit security code in both Persian and English
                // so digits appear in the exact left-to-right sequence required on iPhone.
                voBLEPairingCodeView.setTextDirection(View.TEXT_DIRECTION_LTR);
                voBLEPairingCodeView.setLayoutDirection(View.LAYOUT_DIRECTION_LTR);
                voBLEPairingCodeView.setTextSize(fa ? 36 : 34);
                voBLEPairingCodeView.setLetterSpacing(fa ? 0.14f : 0.16f);
                voBLEPairingCodeView.setTextColor(PRIMARY);
            } else {
                voBLEPairingCodeView.setText(authenticated
                        ? (fa ? "اتصال امن برقرار است" : "Connected Securely")
                        : (fa ? "در انتظار آیفون…" : "Waiting for iPhone…"));
                voBLEPairingCodeView.setTypeface(uiTypeface(true));
                voBLEPairingCodeView.getPaint().setFakeBoldText(false);
                voBLEPairingCodeView.setFontFeatureSettings(null);
                voBLEPairingCodeView.setTextDirection(fa ? View.TEXT_DIRECTION_RTL : View.TEXT_DIRECTION_LTR);
                voBLEPairingCodeView.setLayoutDirection(fa ? View.LAYOUT_DIRECTION_RTL : View.LAYOUT_DIRECTION_LTR);
                voBLEPairingCodeView.setTextSize(authenticated ? 22 : 16);
                voBLEPairingCodeView.setLetterSpacing(0f);
                voBLEPairingCodeView.setTextColor(authenticated ? SUCCESS : MUTED);
            }
        }
        if (voBLEClearCredentialButton != null) {
            voBLEClearCredentialButton.setEnabled(stored);
            voBLEClearCredentialButton.setTextColor(stored ? DANGER : MUTED);
        }
    }

    private void addPairingAnimation(LinearLayout root) {
        pairingAuroraHero = new HomeVisuals.AuroraHeroContainer(this, darkMode);
        pairingAuroraHero.setElevation(dp(6));

        LinearLayout animationCard = new LinearLayout(this);
        animationCard.setOrientation(LinearLayout.VERTICAL);
        animationCard.setGravity(Gravity.CENTER_HORIZONTAL);
        animationCard.setPadding(dp(12), dp(14), dp(12), dp(16));

        pairingAnimation = new BridgeAnimationView(this, darkMode);
        animationCard.addView(pairingAnimation, new LinearLayout.LayoutParams(-1, dp(162)));

        pairingConnectionHint = label("", 13, MUTED, Gravity.CENTER);
        pairingConnectionHint.setTypeface(uiTypeface(true));
        animationCard.addView(pairingConnectionHint, matchWithTop(6));

        pairingAuroraHero.addView(animationCard, new FrameLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        root.addView(pairingAuroraHero, matchWithTop(14));
        renderPairingAnimation();
    }

    private void renderPairingAnimation() {
        if (pairingAnimation == null) return;
        boolean bleAuth = com.itamas.voble.VoBLEGatewayService.isAuthenticated();
        boolean wlan = BridgeConnectionState.wlanConnected();
        boolean connected = wlan || bleAuth;
        String pendingCode = com.itamas.voble.VoBLEGatewayService.pendingPairingCode();
        boolean hasCode = pendingCode != null && !pendingCode.trim().isEmpty();
        boolean connecting = hasCode || android.os.SystemClock.elapsedRealtime() < connectingUntil;
        boolean bluetoothOff = !connected && !bluetoothEnabled();
        int pairMode = connected ? BridgeAnimationView.CONNECTED
                : bluetoothOff ? BridgeAnimationView.BLUETOOTH_OFF
                : connecting ? BridgeAnimationView.CONNECTING : BridgeAnimationView.OFFLINE;
        int pairTransport = bleAuth
                ? BridgeAnimationView.TRANSPORT_BLUETOOTH
                : (wlan ? BridgeAnimationView.TRANSPORT_WIFI : BridgeAnimationView.TRANSPORT_NONE);
        pairingAnimation.setState(pairMode, pairTransport);
        if (pairingAuroraHero != null) pairingAuroraHero.setState(pairMode, pairTransport);
        if (pairingConnectionHint != null) {
            pairingConnectionHint.setText(AppLocalization.isPersian()
                    ? connected ? "اتصال امن برقرار شد" : bluetoothOff ? "بلوتوث خاموش است" : hasCode ? "کد امنیتی آماده تأیید روی آیفون" : connecting ? "در انتظار تأیید اتصال…" : "اتصال برقرار نیست"
                    : connected ? "Secure connection established" : bluetoothOff ? "Bluetooth is off" : hasCode ? "Security code ready on iPhone" : connecting ? "Waiting for pairing…" : "Not connected");
            pairingConnectionHint.setTextColor(connected ? PRIMARY : connecting ? WARNING : (bluetoothOff ? DANGER : MUTED));
        }
    }

    private View smsAssistCard() {
        LinearLayout card = card(SURFACE, 20);
        card.setOrientation(LinearLayout.VERTICAL);
        card.setPadding(dp(16), dp(14), dp(16), dp(14));
        card.addView(sectionTitle(AppLocalization.t("SMS")));
        TextView logs = secondaryButton(AppLocalization.t("SMS logs"));
        logs.setOnClickListener(ignored -> {
            activeDebugFilter = "SMS";
            showPage(Page.DEBUG);
        });
        card.addView(logs, matchWithTop(10));
        return card;
    }

    private LinearLayout debugFilters() {
        HorizontalScrollView scroll = new HorizontalScrollView(this);
        scroll.setHorizontalScrollBarEnabled(false);
        LinearLayout filterRow = row();
        String[] filters = {"All", "Agent", "SMS", "Telecom"};
        for (String filter : filters) {
            boolean selected = filter.equals(activeDebugFilter);
            TextView chip = label(AppLocalization.t(filter), 12, selected ? Color.WHITE : TEXT, Gravity.CENTER);
            chip.setTypeface(uiTypeface(true));
            chip.setPadding(dp(15), dp(8), dp(15), dp(8));
            chip.setBackground(selected
                    ? rounded(PRIMARY, 999, PRIMARY, 1)
                    : rounded(darkMode ? Color.argb(160, 26, 34, 50) : Color.WHITE, 999,
                              darkMode ? Color.argb(65, 148, 163, 184) : Color.argb(150, 203, 213, 225), 1));
            animateButton(chip);
            LinearLayout.LayoutParams chipParams = new LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
            chipParams.setMarginEnd(dp(8));
            filterRow.addView(chip, chipParams);
            chip.setOnClickListener(ignored -> {
                activeDebugFilter = filter;
                showPage(Page.DEBUG);
            });
        }
        scroll.addView(filterRow);
        LinearLayout holder = column(0);
        holder.addView(scroll, new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        return holder;
    }

    private View modeSelector() {
        selectedMode = selectedMode == null ? AppConfig.mode(this) : selectedMode;
        LinearLayout segment = row();
        segment.setPadding(dp(3), dp(3), dp(3), dp(3));
        segment.setBackground(rounded(SURFACE_HIGH, 24, BORDER, 1));
        segment.addView(segmentItem(AppLocalization.t("Remote Silent Mode"), AppConfig.MODE_REMOTE_SILENT), weighted());
        segment.addView(segmentItem(AppLocalization.t("Show on This Phone"), AppConfig.MODE_LOCAL_AND_PUSH), weighted());
        return segment;
    }

    private TextView segmentItem(String title, String mode) {
        boolean selected = mode.equals(selectedMode);
        TextView item = label(title, 14, selected ? PRIMARY : MUTED, Gravity.CENTER);
        item.setTypeface(uiTypeface(selected));
        item.setPadding(dp(8), dp(12), dp(8), dp(12));
        item.setBackground(rounded(selected ? (darkMode ? SURFACE_HIGH : Color.rgb(215, 244, 232)) : Color.TRANSPARENT,
                20, selected ? PRIMARY : Color.TRANSPARENT, 1));
        item.setOnClickListener(ignored -> {
            selectedMode = mode;
            // Persist immediately: previously this only changed a local field and
            // only took effect if the user later found the separate Save button.
            AppConfig.setMode(this, mode);
            if (currentPage == Page.STATUS || currentPage == Page.SETTINGS) showPage(currentPage);
        });
        return item;
    }

    private static final class HealthTile {
        final LinearLayout view;
        final ImageView icon;
        final TextView state;

        HealthTile(LinearLayout view, ImageView icon, TextView state) {
            this.view = view;
            this.icon = icon;
            this.state = state;
        }
    }

    private HealthTile healthTile(String title, String value, int iconResource, boolean healthy) {
        LinearLayout tile = card(SURFACE, 18);
        tile.setOrientation(LinearLayout.HORIZONTAL);
        tile.setGravity(Gravity.CENTER_VERTICAL);
        tile.setPadding(dp(12), dp(15), dp(12), dp(15));
        ImageView icon = icon(iconResource, healthy ? PRIMARY : WARNING, 42);
        icon.setBackground(rounded(darkMode ? SURFACE_HIGH : healthy ? Color.rgb(215, 244, 232) : Color.rgb(255, 239, 207), 21,
                Color.TRANSPARENT, 0));
        icon.setPadding(dp(10), dp(10), dp(10), dp(10));
        tile.addView(icon, new LinearLayout.LayoutParams(dp(44), dp(44)));
        LinearLayout copy = column(dp(10));
        TextView heading = label(title, 13, TEXT, Gravity.START);
        heading.setSingleLine(false);
        
        copy.addView(heading);
        TextView state = label(value, 13, healthy ? PRIMARY : WARNING, Gravity.START);
        state.setTypeface(uiTypeface(true));
        state.setSingleLine(false);
        
        copy.addView(state, matchWithTop(4));
        tile.addView(copy, weighted());
        return new HealthTile(tile, icon, state);
    }

    private void renderPCMStatus(boolean running) {
        BridgeNotification.refreshPinnedWidget(this);
        if (currentPage == Page.STATUS) {
            if (homeAudioSetupButton != null) {
                homeAudioSetupButton.setVisibility(running ? View.GONE : View.VISIBLE);
            }
            if (audioFeatureRow != null) {
                renderHomeServiceRow(audioFeatureRow, running);
            }
        }
        HealthTile tile = pcmHealthTile;
        if (tile == null || currentPage != Page.SETTINGS || settingsSection != 5) return;
        styleHealthTileState(tile, running);
    }

    private View audioCompatibilityCard() {
        LinearLayout panel = card(SURFACE, 18);
        panel.setOrientation(LinearLayout.VERTICAL);
        panel.setPadding(dp(16), dp(14), dp(16), dp(14));
        panel.addView(overline(AppLocalization.t("Agent Automatic detection")));
        audioCompatibilityTitle = label(AppLocalization.t("Waiting for Audio Bridge Detection"), 17, WARNING, Gravity.START);
        audioCompatibilityTitle.setTypeface(uiTypeface(true));
        panel.addView(audioCompatibilityTitle, matchWithTop(8));
        audioCompatibilityDetails = label("", 13, MUTED, Gravity.START);
        audioCompatibilityDetails.setTextIsSelectable(true);
        panel.addView(audioCompatibilityDetails, matchWithTop(8));
        TextView retry = label(AppLocalization.t("Retest"), 15, BLUE, Gravity.START | Gravity.CENTER_VERTICAL);
        retry.setMinHeight(dp(48));
        retry.setOnClickListener(ignored -> {
            ItamasBridgeManager.get(this).refreshBridgeStatus();
            renderAudioCompatibility();
        });
        panel.addView(retry, matchWithTop(4));
        renderAudioCompatibility();
        return panel;
    }

    private void renderAudioCompatibility() {
        if (audioCompatibilityTitle == null || audioCompatibilityDetails == null) return;
        AgentAudioCompatibility.Result result = AgentAudioCompatibility.evaluate(
                ItamasBridgeManager.get(this).freshAudioHealthReport(),
                "active".equals(CallRepository.diagnosticState()));
        int color = switch (result.level()) {
            case INCOMPATIBLE -> DANGER;
            case OBSERVED -> PRIMARY;
            case ATTENTION -> WARNING;
            case PENDING -> MUTED;
        };
        audioCompatibilityTitle.setText(result.title());
        audioCompatibilityTitle.setTextColor(color);
        if (!result.details().contentEquals(audioCompatibilityDetails.getText())) {
            audioCompatibilityDetails.setText(result.details());
        }
    }

    private LinearLayout pageTitle(String title, String badge) {
        LinearLayout block = column(0);
        block.setTag("airsim-page-header");
        TextView heading = label(title, "iTamas".equals(title) ? 70 : 30, TEXT, Gravity.START);
        if ("iTamas".equals(title)) {
            heading.setLetterSpacing(0.13f);
            heading.setMinHeight(dp(86));
        }
        heading.setTypeface("iTamas".equals(title) && scenesaHeader != null
                ? scenesaHeader : headerTypeface());
        block.addView(heading);
        if (badge != null) {
            TextView chip = label(badge, 13, PRIMARY, Gravity.CENTER);
            chip.setTypeface(uiTypeface(true));
            chip.setPadding(dp(12), dp(5), dp(12), dp(5));
            chip.setBackground(rounded(darkMode ? SURFACE_HIGH : Color.rgb(15, 66, 56), 16, Color.TRANSPARENT, 0));
            LinearLayout.LayoutParams params = new LinearLayout.LayoutParams(
                    ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
            params.topMargin = dp(6);
            block.addView(chip, params);
        }
        return block;
    }

    private LinearLayout homeWordmarkHeader() {
        LinearLayout block = row();
        block.setTag("airsim-page-header");
        block.setLayoutDirection(AppLocalization.isPersian()
                ? View.LAYOUT_DIRECTION_RTL : View.LAYOUT_DIRECTION_LTR);
        block.setGravity(Gravity.START | Gravity.CENTER_VERTICAL);
        int screenDp = Math.round(getResources().getDisplayMetrics().widthPixels
                / getResources().getDisplayMetrics().density);
        int width = Math.min(132, Math.max(88, Math.round(screenDp * 0.32f)));
        int wordmarkHeight = Math.round(width * 408f / 1776f);
        int iconSize = Math.max(24, Math.min(30, Math.round(wordmarkHeight * 0.94f)));

        ImageView appIcon = new ImageView(this);
        int appIconId = getResources().getIdentifier("itamas_icon", "drawable", getPackageName());
        if (appIconId != 0) appIcon.setImageResource(appIconId);
        appIcon.setScaleType(ImageView.ScaleType.CENTER_CROP);
        appIcon.setContentDescription("iTamas");
        final int iconRadius = dp(Math.max(6, Math.round(iconSize * 0.25f)));
        appIcon.setOutlineProvider(new android.view.ViewOutlineProvider() {
            @Override public void getOutline(View view, android.graphics.Outline outline) {
                outline.setRoundRect(0, 0, view.getWidth(), view.getHeight(), iconRadius);
            }
        });
        appIcon.setClipToOutline(true);
        appIcon.setClickable(true);
        appIcon.setFocusable(true);
        appIcon.setOnClickListener(v -> v.animate().scaleX(.91f).scaleY(.91f).alpha(.75f)
                .setDuration(110).withEndAction(() -> v.animate().scaleX(1f).scaleY(1f)
                        .alpha(1f).setDuration(180).start()).start());
        animateButton(appIcon);
        ImageView logo = new ImageView(this);
        int imageId = getResources().getIdentifier(darkMode
                ? "itamas_wordmark_dark" : "itamas_wordmark_light", "drawable", getPackageName());
        logo.setImageResource(imageId);
        logo.setScaleType(ImageView.ScaleType.FIT_CENTER);
        logo.setAdjustViewBounds(true);
        logo.setContentDescription("iTAMAS");
        logo.setClickable(true);
        logo.setFocusable(true);
        logo.setOnClickListener(v -> v.animate().scaleX(.91f).scaleY(.91f).alpha(.75f)
                .setDuration(110).withEndAction(() -> v.animate().scaleX(1f).scaleY(1f)
                        .alpha(1f).setDuration(180).start()).start());
        animateButton(logo);

        // Keep the brand lockup LTR ([appIcon][iTamas]) in both Persian and English
        // so the app icon sits directly in front of the "i" of iTamas.
        LinearLayout brandGroup = new LinearLayout(this);
        brandGroup.setOrientation(LinearLayout.HORIZONTAL);
        brandGroup.setLayoutDirection(View.LAYOUT_DIRECTION_LTR);
        brandGroup.setGravity(Gravity.CENTER_VERTICAL);
        LinearLayout.LayoutParams iconParams = new LinearLayout.LayoutParams(dp(iconSize), dp(iconSize));
        iconParams.gravity = Gravity.CENTER_VERTICAL;
        brandGroup.addView(appIcon, iconParams);
        LinearLayout.LayoutParams params = new LinearLayout.LayoutParams(dp(width), dp(wordmarkHeight));
        params.gravity = Gravity.CENTER_VERTICAL;
        params.leftMargin = dp(2);
        brandGroup.addView(logo, params);
        LinearLayout.LayoutParams brandParams = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        brandParams.gravity = Gravity.CENTER_VERTICAL;
        block.addView(brandGroup, brandParams);
        block.addView(new View(this), new LinearLayout.LayoutParams(0, dp(44), 1));
        ThemeToggleView theme = new ThemeToggleView(this, darkMode);
        theme.setContentDescription(AppLocalization.isPersian() ? "تغییر تم شب و روز" : "Toggle light and dark theme");
        theme.setOnClickListener(v -> v.animate().rotationBy(100f).alpha(.25f)
                .setDuration(180).withEndAction(() -> changeAppearance(!darkMode)).start());
        animateButton(theme);
        block.addView(theme, new LinearLayout.LayoutParams(dp(38), dp(38)));
        TextView language = label(AppLocalization.isPersian() ? "FA" : "EN", 13,
                darkMode ? Color.WHITE : Color.BLACK, Gravity.CENTER);
        language.setTypeface(Typeface.DEFAULT_BOLD);
        language.setContentDescription(AppLocalization.isPersian() ? "Switch to English" : "تغییر زبان به فارسی");
        language.setOnClickListener(v -> changeLanguage(!AppLocalization.isPersian()));
        animateButton(language);
        LinearLayout.LayoutParams languageParams = new LinearLayout.LayoutParams(dp(38), dp(38));
        languageParams.setMarginStart(dp(3));
        block.addView(language, languageParams);
        TextView info = label("i", 24, darkMode ? Color.WHITE : Color.BLACK, Gravity.CENTER);
        info.setTypeface(Typeface.DEFAULT_BOLD);
        info.setContentDescription(AppLocalization.isPersian() ? "راهنمای راه‌اندازی" : "Setup guide");
        info.setOnClickListener(v -> v.animate().scaleX(.83f).scaleY(.83f).alpha(.45f)
                .setDuration(140).withEndAction(() -> { settingsSection = 7; showPage(Page.SETTINGS); }).start());
        animateButton(info);
        LinearLayout.LayoutParams infoParams = new LinearLayout.LayoutParams(dp(38), dp(38));
        infoParams.setMarginStart(dp(4));
        block.addView(info, infoParams);
        return block;
    }

    private void placeSystemCall() {
        String value = number == null ? "" : AppLocalization.asciiDigits(number.getText().toString().trim());
        if (value.isEmpty()) { toast(AppLocalization.t("Please enter number")); return; }
        try {
            Uri address = Uri.fromParts("tel", value, null);
            // The system dialer confirms MMI/USSD codes when iTamas is not the
            // default dialer. Do not claim to execute them directly.
            boolean isMmiOrUssd = value.endsWith("#") || value.startsWith("*#")
                    || value.startsWith("**") || value.startsWith("##");
            if ((value.contains("*") || value.contains("#")) && !dialerRoleHeld()) {
                startActivity(new Intent(Intent.ACTION_DIAL, address));
                return;
            }
            TelecomManager telecom = getSystemService(TelecomManager.class);
            if (telecom == null) { toast(AppLocalization.t("System Dialing Fails")); return; }
            if (isMmiOrUssd && dialerRoleHeld()) {
                android.telecom.PhoneAccountHandle handle = DefaultCallAccount.resolveDefaultDialHandle(this);
                boolean handled = false;
                try {
                    handled = handle != null ? telecom.handleMmi(value, handle) : telecom.handleMmi(value);
                } catch (RuntimeException ignored) { }
                if (handled) return;
            }
            if (!isMmiOrUssd) CallRepository.markLocalDialPending();
            telecom.placeCall(address, DefaultCallAccount.dialExtras(this));
        } catch (RuntimeException error) {
            toast(error.getMessage() == null ? AppLocalization.t("System Dialing Fails") : error.getMessage());
        }
    }

    private boolean systemCallActive() {
        try {
            TelecomManager telecom = getSystemService(TelecomManager.class);
            return telecom != null && telecom.isInCall();
        } catch (RuntimeException ignored) { return false; }
    }

    private void renderDialAction() {
        if (currentPage != Page.CALLS || dialAction == null) return;
        boolean active = systemCallActive() || !CallRepository.firstId().isEmpty();
        boolean hasDigits = number != null && number.getText() != null && number.getText().length() > 0;
        if (dialShimmerCall != null) {
            dialShimmerCall.setCallVisualState(active, hasDigits);
        } else {
            android.graphics.drawable.GradientDrawable dialCircle = new android.graphics.drawable.GradientDrawable(
                    android.graphics.drawable.GradientDrawable.Orientation.TL_BR,
                    active ? new int[]{DANGER, Color.rgb(200, 35, 55)}
                           : new int[]{Color.rgb(52, 211, 102), Color.rgb(22, 163, 74)});
            dialCircle.setShape(android.graphics.drawable.GradientDrawable.OVAL);
            dialAction.setBackground(dialCircle);
        }
        dialAction.animate().rotation(active ? 135f : 0f).setDuration(220).start();
        dialAction.setContentDescription(AppLocalization.t(active ? "End Call" : "Call"));
    }

    private void endSystemCall() {
        String callId = CallRepository.firstId();
        if (!callId.isEmpty()) {
            CallRepository.disconnect(callId);
            handler.postDelayed(() -> {
                int state = CallRepository.state(callId);
                if (state != -1 && state != android.telecom.Call.STATE_DISCONNECTING
                        && state != android.telecom.Call.STATE_DISCONNECTED) {
                    try {
                        TelecomManager telecom = getSystemService(TelecomManager.class);
                        if (telecom != null) telecom.endCall();
                    } catch (RuntimeException error) {
                        BridgeLog.error("hangup_fallback_failed", error);
                    }
                }
                renderDialAction();
            }, 900);
            return;
        }
        try {
            TelecomManager telecom = getSystemService(TelecomManager.class);
            if (telecom == null || !telecom.endCall()) {
                toast(AppLocalization.t("Open the phone app to end this call"));
            }
        } catch (RuntimeException error) {
            toast(AppLocalization.t("Open the phone app to end this call"));
        }
        renderDialAction();
    }

    private void chooseDefaultCallAccount() {
        DefaultCallAccount.Snapshot snapshot = DefaultCallAccount.snapshot(this);
        String[] choices = new String[snapshot.accounts().size() + 1];
        choices[0] = AppLocalization.t("Follow System Default");
        String key = DefaultCallAccount.selectedKey(this);
        int checked = key.isEmpty() ? 0 : -1;
        for (int i = 0; i < snapshot.accounts().size(); i++) {
            DefaultCallAccount.Account account = snapshot.accounts().get(i);
            choices[i + 1] = account.label() + (account.number().isEmpty() ? "" : "\n" + account.number());
            if (key.equals(account.key())) checked = i + 1;
        }
        showPersianDialog(new AlertDialog.Builder(this).setTitle(AppLocalization.t("Default Calling SIM"))
                .setSingleChoiceItems(choices, checked, (dialog, which) -> {
                    if (which == 0) DefaultCallAccount.followSystem(this);
                    else DefaultCallAccount.select(this, snapshot.accounts().get(which - 1));
                    dialog.dismiss();
                    toast(AppLocalization.t("Default call card saved"));
                }).setNegativeButton(AppLocalization.t("Cancel"), null).create());
    }

    private void continueStartupSetup() {
        if (wizardOverlay != null || isFinishing() || isDestroyed() || startupSetupInFlight) return;
        startupSetupPending = true;
        if (!resumed) return;
        if (appUpdates.showStartupNotes(this::continueStartupSetup)) return;
        ItamasBridgeManager itamas = ItamasBridgeManager.get(this);
        // iTamas must be selected by the user as the system dialer before
        // entering the app. Telecom controls are unavailable without this role.
        if (!dialerRoleHeld()) {
            startupSetupPending = false;
            startupSetupInFlight = true;
            requestDialerRole();
            return;
        }
        boolean directPairingInProgress = getSharedPreferences("direct_adb", MODE_PRIVATE)
                .getBoolean("pairing_in_progress", false);
        if (!directSetupPromptedThisLaunch && !directPairingInProgress
                && (!itamas.privilegeConnected() || !itamas.bridgeRunning())) {
            // Give the background audio bridge service a 6-second grace period after
            // launch (e.g. following a Force Stop + Reopen) before prompting the user.
            if (android.os.SystemClock.elapsedRealtime() - activityCreatedAtMs < 6_000L) {
                handler.removeCallbacks(startupSetup);
                handler.postDelayed(startupSetup, 2_000L);
                return;
            }
            directSetupPromptedThisLaunch = true;
            startupSetupPending = false;
            startupSetupInFlight = true;
            AlertDialog setupDialog = new AlertDialog.Builder(this)
                    .setTitle(AppLocalization.t("Audio bridge setup"))
                    .setMessage(AppLocalization.t("The audio bridge is not connected. Set it up now to forward call audio."))
                    .setPositiveButton(AppLocalization.t("Set up"), (dialog, which) -> {
                        completeStartupSetup();
                        DirectSetupDialog.startWirelessPairingNow(this);
                    })
                    .setNegativeButton(AppLocalization.t("Later"), (dialog, which) -> {
                        startupSetupInFlight = false;
                        continueStartupSetup();
                    })
                    .setOnCancelListener(dialog -> {
                        startupSetupInFlight = false;
                        continueStartupSetup();
                    }).create();
            showPersianDialog(setupDialog);
            return;
        }
        startupSetupInFlight = true;
        startupSetupPending = false;
        switch (DialerRoleSetupPolicy.initial(
                dialerRoleHeld(), itamas.dialerRoleAutomationAuthorized())) {
            case COMPLETE -> checkAVFEnvironmentAtStartup();
            case ITAMAS -> attemptPrivilegedDialerRole(false);
            case SYSTEM_ROLE -> requestDialerRole();
            case SETTINGS -> openDefaultAppsSettings();
        }
    }

    private void scheduleStartupSetup() {
        handler.removeCallbacks(startupSetup);
        handler.postDelayed(startupSetup, 500);
    }

    private boolean backgroundRestricted() {
        android.app.ActivityManager am = getSystemService(android.app.ActivityManager.class);
        return am == null || am.isBackgroundRestricted();
    }

    private boolean dozeExempt() {
        android.os.PowerManager pm = getSystemService(android.os.PowerManager.class);
        return pm != null && pm.isIgnoringBatteryOptimizations(getPackageName());
    }

    private static BackgroundAccessPolicy.Family powerFamily() {
        return BackgroundAccessPolicy.family(Build.MANUFACTURER, Build.BRAND);
    }

    private String vendorGuide(boolean fa) {
        return switch (powerFamily()) {
            case XIAOMI -> fa ? "شیائومی، ردمی یا پوکو · اگر اعلان‌ها دیر می‌رسند، در برنامه‌ها ← مجوزها ← اجرای خودکار در پس‌زمینه، iTamas را بررسی کنید."
                    : "Xiaomi / Redmi / POCO · If alerts are delayed, check Apps → Permissions → Background autostart for iTamas.";
            case SAMSUNG -> fa ? "سامسونگ · اگر اعلان‌ها دیر می‌رسند، در محدودیت‌های استفاده در پس‌زمینه، iTamas را به Never sleeping apps اضافه کنید."
                    : "Samsung · If alerts are delayed, add iTamas under Background usage limits → Never sleeping apps.";
            case HUAWEI -> fa ? "هواوی یا آنر · در App launch برای iTamas مدیریت دستی، اجرای خودکار، اجرای ثانویه و اجرا در پس‌زمینه را بررسی کنید."
                    : "Huawei / Honor · App launch → iTamas → Manage manually. Check Auto-launch, Secondary launch and Run in background.";
            default -> "";
        };
    }

    private boolean tryPowerPage(Intent intent) {
        try { startActivity(intent); return true; }
        catch (RuntimeException unavailable) { return false; }
    }

    private void openDevicePowerSettings() {
        switch (powerFamily()) {
            case SAMSUNG:
                if (tryPowerPage(new Intent("com.samsung.android.sm.ACTION_OPEN_CHECKABLE_LISTACTIVITY")
                        .setPackage("com.samsung.android.lool").putExtra("activity_type", 2))) return;
                break;
            case XIAOMI:
                if (tryPowerPage(new Intent("miui.intent.action.OP_AUTO_START").setPackage("com.miui.securitycenter"))
                        || tryPowerPage(new Intent().setClassName("com.miui.securitycenter",
                            "com.miui.permcenter.autostart.AutoStartManagementActivity"))) return;
                break;
            case HUAWEI:
                for (String pkg : new String[]{"com.huawei.systemmanager", "com.hihonor.systemmanager"}) {
                    if (tryPowerPage(new Intent().setClassName(pkg, pkg + ".startupmgr.ui.StartupNormalAppListActivity"))
                            || tryPowerPage(new Intent().setClassName(pkg, pkg + ".appcontrol.activity.StartupAppControlActivity"))) return;
                }
                break;
            default: break;
        }
        toast(vendorGuide(AppLocalization.isPersian()));
        tryPowerPage(new Intent(android.provider.Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                Uri.parse("package:" + getPackageName())));
    }

    private int standbyBucket() {
        try {
            android.app.usage.UsageStatsManager usage = getSystemService(android.app.usage.UsageStatsManager.class);
            return usage == null ? -1 : usage.getAppStandbyBucket();
        } catch (RuntimeException unavailable) { return -1; }
    }

    private boolean backgroundReady() {
        return !backgroundRestricted() && dozeExempt() && standbyBucket() < android.app.usage.UsageStatsManager.STANDBY_BUCKET_RARE;
    }

    private String backgroundSummary() {
        boolean fa = AppLocalization.isPersian();
        int bucket = standbyBucket();
        String standby = bucket < 0 ? (fa ? "وضعیت آماده‌به‌کار نامشخص است." : "Standby unknown.")
                : bucket >= android.app.usage.UsageStatsManager.STANDBY_BUCKET_RARE
                ? (fa ? "محدودیت آماده‌به‌کار فعال است." : "Standby limited.")
                : (fa ? "محدودیت شدید آماده‌به‌کار گزارش نشده." : "No rare or restricted standby bucket reported.");
        return (backgroundRestricted() ? (fa ? "فعالیت پس‌زمینه محدود است." : "Background activity restricted.")
                : (fa ? "فعالیت پس‌زمینه مجاز است." : "Background activity allowed."))
                + " " + (dozeExempt() ? (fa ? "معافیت Doze فعال است." : "Doze exemption active.")
                : (fa ? "معافیت Doze فعال نیست." : "No Doze exemption.")) + " " + standby;
    }

    private void offerBackgroundAccess() {
        if (!resumed || isFinishing() || isDestroyed()) return;
        boolean xiaomi = powerFamily() == BackgroundAccessPolicy.Family.XIAOMI;
        if (backgroundReady() && !xiaomi) {
            toast(backgroundSummary());
            return;
        }
        boolean fa = AppLocalization.isPersian();
        ItamasBridgeManager manager = ItamasBridgeManager.get(this);
        if (!manager.privilegeConnected()) {
            toast(fa ? "ابتدا پل صوتی را متصل کنید." : "Connect the audio bridge first.");
            return;
        }
        String extra = xiaomi ? (fa ? " در صورت پشتیبانی رام، اجرای خودکار iTamas هم درخواست می‌شود."
                : " Also request iTamas autostart if supported by this ROM.") : "";
        AlertDialog dialog = new AlertDialog.Builder(this)
                .setTitle(fa ? "فعالیت iTamas در پس‌زمینه" : "Background access for iTamas")
                .setMessage(backgroundSummary() + "\n\n" + (fa
                    ? "برای دریافت تماس و پیامک با صفحهٔ خاموش، با ADB محدودیت پس‌زمینهٔ iTamas را برداریم و آن را از Doze معاف کنیم؟ مصرف باتری ممکن است بیشتر شود."
                    : "Use ADB to allow background activity and exempt iTamas from Doze for calls and SMS while the screen is off? Battery use may increase.") + extra)
                .setPositiveButton(fa ? "اجازه می‌دهم" : "Allow", (d, w) -> {
                    manager.requestBackgroundAccess(result -> {
                        if (!resumed || isFinishing() || isDestroyed()) return;
                        if (currentPage == Page.SETTINGS) showPage(Page.SETTINGS);
                        boolean verified = xiaomi && "allowed".equals(result);
                        String detail = "unavailable".equals(result)
                                ? (fa ? "ارتباط ADB برقرار نشد." : "ADB request unavailable.")
                                : verified ? (fa ? "رام برای AUTO_START وضعیت مجاز گزارش کرد." : "ROM reports AUTO_START allowed.")
                                : powerFamily() == BackgroundAccessPolicy.Family.OTHER ? ""
                                : (fa ? "وضعیت تنظیمات اختصاصی سازنده تأیید نشد." : "Manufacturer settings not verified.");
                        AlertDialog.Builder report = new AlertDialog.Builder(this)
                                .setTitle(fa ? "نتیجهٔ بررسی پس‌زمینه" : "Background access check")
                                .setMessage(backgroundSummary() + "\n" + detail + "\n" + vendorGuide(fa))
                                .setPositiveButton(android.R.string.ok, null);
                        if (!verified && powerFamily() != BackgroundAccessPolicy.Family.OTHER)
                            report.setNeutralButton(fa ? "تنظیمات گوشی" : "Device settings", (dlg, which) -> openDevicePowerSettings());
                        showPersianDialog(report.create());
                    });
                })
                .setNegativeButton(android.R.string.cancel, null)
                .create();
        showPersianDialog(dialog);
    }

    private void completeStartupSetup() {
        startupSetupInFlight = false;
        startupSetupPending = false;
        startupSetupCompleted = true;
        handler.post(this::maybeShowCrashReportPrompt);
    }

    private void requestDialerRole() {
        RoleManager manager = getSystemService(RoleManager.class);
        if (manager == null || !manager.isRoleAvailable(RoleManager.ROLE_DIALER)) {
            showRequiredDialerRoleDialog();
            return;
        }
        try {
            startActivityForResult(manager.createRequestRoleIntent(RoleManager.ROLE_DIALER), ROLE_REQUEST);
        } catch (RuntimeException error) {
            BridgeLog.error("dialer_role_system_request_failed", error);
            showRequiredDialerRoleDialog();
        }
    }

    private void showRequiredDialerRoleDialog() {
        if (isFinishing() || isDestroyed()) return;
        startupSetupInFlight = true;
        startupSetupPending = false;
        AlertDialog dialog = new AlertDialog.Builder(this)
                .setTitle(AppLocalization.t("Choose iTamas as the default phone app"))
                .setMessage(AppLocalization.t("This selection is required to continue. Choose iTamas on the Android system screen."))
                .setPositiveButton(AppLocalization.t("Choose iTamas"), (d, which) -> {
                    RoleManager roles = getSystemService(RoleManager.class);
                    if (roles != null && roles.isRoleAvailable(RoleManager.ROLE_DIALER)) requestDialerRole();
                    else openDefaultAppsSettings();
                })
                .create();
        dialog.setCancelable(false);
        dialog.setCanceledOnTouchOutside(false);
        showPersianDialog(dialog);
    }

    private void continueAfterSystemRoleRequest() {
        if (wizardOverlay != null) {
            startupSetupInFlight = false;
            wizardOverlay.refreshLiveState();
            return;
        }
        if (dialerRoleHeld()) {
            startupSetupInFlight = false;
            startupSetupPending = true;
            scheduleStartupSetup();
        } else {
            showRequiredDialerRoleDialog();
        }
    }

    private void attemptPrivilegedDialerRole(boolean requestPermission) {
        ItamasBridgeManager.get(this).ensureDialerRole(requestPermission, (success, detail) -> {
            if (isFinishing() || isDestroyed()) return;
            refreshStatus();
            DialerRoleSetupPolicy.Action next = DialerRoleSetupPolicy.afterPrivilegedAttempt(
                    success && dialerRoleHeld());
            if (next == DialerRoleSetupPolicy.Action.COMPLETE) {
                toast(AppLocalization.t("The default phone role is enabled by the system"));
                checkAVFEnvironmentAtStartup();
            } else {
                toast(detail + AppLocalization.t(",Please select iTamas in the default app"));
                openDefaultAppsSettings();
            }
        });
    }

    private void openDefaultAppsSettings() {
        Intent settings = new Intent(Settings.ACTION_MANAGE_DEFAULT_APPS_SETTINGS);
        try {
            startActivityForResult(settings, DEFAULT_APPS_REQUEST);
        } catch (RuntimeException error) {
            BridgeLog.error("default_apps_settings_open_failed", error);
            Intent details = new Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS,
                    Uri.parse("package:" + getPackageName()));
            startActivityForResult(details, DEFAULT_APPS_REQUEST);
        }
    }

    private void localCall(String action) {
        if (!dialerRoleHeld()) {
            toast(AppLocalization.t("Current call belongs to another default phone app; select iTamas first"));
            requestDialerRole();
            return;
        }
        String callId = CallRepository.idForAction(action);
        if (callId.isEmpty()) { toast(AppLocalization.t("There is currently no controllable call")); return; }
        Executors.newSingleThreadExecutor().execute(() -> {
            CallRepository.ActionResult result = CallRepository.execute(
                    MainActivity.this, new AgentCommand(UUID.randomUUID().toString(), action, callId, ""));
            runOnUiThread(() -> toast(result.success ? AppLocalization.t("Telecom has confirmed") : result.error));
        });
    }

    private void refreshAgent() {
        refreshAgent(false);
    }

    private void refreshAgent(boolean showResult) {
        final int generation = ++agentRefreshGeneration;
        agentDetail = AppLocalization.t("In the detection");
        if (showResult) setAgentRefreshMessage(AppLocalization.t("Is requesting ") + AppConfig.endpoint(this)
                + AppLocalization.t(" The state of the agent..."), MUTED);
        updateVisibleStatus();
        Executors.newSingleThreadExecutor().execute(() -> {
            String address = AppConfig.endpoint(this);
            String path = AppConfig.configured(this) ? "/api/android/status" : "/api/health";
            try {
                boolean paired = AppConfig.configured(this);
                AgentClient client = new AgentClient(this);
                String payload = paired ? client.status() : client.health();
                JSONObject result = new JSONObject(payload);
                boolean healthy = result.optBoolean("ok", false);
                String profile = result.optString("runtime_profile", AppLocalization.t("Unknown"));
                String detail = paired
                        ? AppLocalization.t("Interfaces:GET ") + path + AppLocalization.t(" · HTTP 200\nAgent: ") + address
                                + AppLocalization.t("\nRun mode:") + profile
                                + AppLocalization.t(" · Pending the order:") + result.optInt("pending_commands", 0)
                                + AppLocalization.t("\nRecent Activities:") + result.optString("last_seen", AppLocalization.t("Unrecorded"))
                        : AppLocalization.t("Interfaces:GET ") + path + AppLocalization.t(" · HTTP 200\nAgent: ") + address
                                + "\nVersion:" + result.optString("version", AppLocalization.t("Unknown"))
                                + AppLocalization.t(" · Run mode:") + profile
                                + AppLocalization.t("\nControl Token: Not configured yet");
                BridgeLog.info(AppLocalization.t("agent_status_refresh path=") + path + AppLocalization.t(" ok=") + healthy
                        + AppLocalization.t(" profile=") + profile + AppLocalization.t(" endpoint=") + address);
                runOnUiThread(() -> {
                    if (generation != agentRefreshGeneration) return;
                    agentOnline = paired && healthy;
                    agentDetail = healthy
                            ? (paired ? AppLocalization.t("Online") : AppLocalization.t("Reach · No Pair Control Token yet"))
                            : AppLocalization.t("Reach · Agent Report not ready");
                    if (showResult) {
                        setAgentRefreshMessage(
                                (healthy ? AppLocalization.t("Refreshing Success") : AppLocalization.t("Agent Unprepared")) + "\n" + detail,
                                healthy ? PRIMARY : WARNING);
                        toast(AppLocalization.isPersian()
                                ? (healthy ? "سرویس برنامه فعال و آماده است" : "سرویس برنامه آماده نیست")
                                : (healthy ? "App service is online and ready" : "App service is not ready"));
                    }
                    updateVisibleStatus();
                });
                try {
                    JSONObject pushStatus = new JSONObject(client.pushStatus());
                    runOnUiThread(() -> {
                        if (generation != agentRefreshGeneration) return;
                        updatePushStatus(pushStatus);
                        updateVisibleStatus();
                    });
                } catch (Exception error) {
                    BridgeLog.error(AppLocalization.t("push_status_refresh_failed endpoint=") + address, error);
                    String pushError = error.getClass().getSimpleName() + " · " + error.getMessage();
                    runOnUiThread(() -> {
                        if (generation != agentRefreshGeneration) return;
                        pushConfigured = false;
                        pushDetail = AppLocalization.t("Status Unreadable");
                        cloudRelayConfigured = false;
                        cloudLastError = DebugRedactor.sanitize(pushError);
                        pushDiagnostic = AppLocalization.t("Reading /api/push/status failed:")
                                + DebugRedactor.sanitize(pushError);
                        updateVisibleStatus();
                    });
                }
            } catch (Exception error) {
                BridgeLog.error(AppLocalization.t("agent_status_refresh_failed path=") + path + AppLocalization.t(" endpoint=") + address, error);
                runOnUiThread(() -> {
                    if (generation != agentRefreshGeneration) return;
                    agentOnline = false;
                    agentDetail = AppLocalization.t("Offline · ") + error.getClass().getSimpleName();
                    pushConfigured = false;
                    pushDetail = AppLocalization.t("Agent is not available");
                    cloudRelayConfigured = false;
                    cloudLastError = RuntimeMode.agentLabel(this) + AppLocalization.t("Unreachable");
                    pushDiagnostic = AppLocalization.t("Recover first") + RuntimeMode.agentLabel(this)
                            + AppLocalization.t(";Currently you cannot query /api/push/status.");
                    if (showResult) setAgentRefreshMessage(AppLocalization.t("Refresh failed · GET ") + path
                            + AppLocalization.t("\nAgent: ") + address + AppLocalization.t("\nThe reason:")
                            + DebugRedactor.sanitize(error.getClass().getSimpleName() + " · "
                                    + String.valueOf(error.getMessage())), DANGER);
                    updateVisibleStatus();
                });
            }
        });
    }

    private void setAgentRefreshMessage(String message, int color) {
        agentRefreshMessage = message;
        agentRefreshColor = color;
        if (agentRefreshResult != null) {
            agentRefreshResult.setText(AppLocalization.t(message));
            agentRefreshResult.setTextColor(color);
            agentRefreshResult.setVisibility(View.VISIBLE);
        }
    }

    private void updatePushStatus(JSONObject result) {
        boolean enabled = result.optBoolean("cloud_enabled", false);
        boolean calls = result.optBoolean("call_push_ready", false);
        boolean messages = result.optBoolean("message_push_ready", false);
        String relay = result.optString("relay_url", "");
        String lastError = result.optString("last_error", "");
        cloudEnabled = enabled;
        cloudRelayConfigured = enabled && result.optBoolean("configured", false) && !relay.isEmpty();
        cloudLastError = DebugRedactor.sanitize(lastError);
        pushConfigured = enabled && calls && messages;
        pushDetail = !enabled ? AppLocalization.t("The cloud is off") : pushConfigured ? AppLocalization.t("Push is configured") : AppLocalization.t("Incomplete configuration");
        pushDiagnostic = AppLocalization.t("Switch on the Cloud:") + (enabled ? AppLocalization.t("Enable") : AppLocalization.t("Close"))
                + AppLocalization.t("\nIncoming Call  Push: ") + (calls ? AppLocalization.t("Configured") : AppLocalization.t("Unprepared"))
                + AppLocalization.t(" Send a message to Push:") + (messages ? AppLocalization.t("Configured") : AppLocalization.t("Unprepared"))
                + AppLocalization.t("\nRelay: ") + (relay.isEmpty() ? AppLocalization.t("Not Configured") : relay)
                + AppLocalization.t("\nAPNs Environment:") + result.optString("environment", AppLocalization.t("Unknown"))
                + AppLocalization.t(" · WAN: ") + result.optString("wan_interface", AppLocalization.t("Not detected"))
                + (lastError.isEmpty() ? "" : AppLocalization.t("\nRecent error:") + DebugRedactor.sanitize(lastError))
                + AppLocalization.t("\nNote: Not set to public network  Relay Verified reachable.");
    }

    private void showFeatureDetails(Feature feature) {
        AlertDialog dialog = new AlertDialog.Builder(this)
                .setTitle(AppLocalization.t(featureTitle(feature)))
                .setMessage(AppLocalization.t(featureDetails(feature, "")))
                .setPositiveButton(AppLocalization.t("Close"), null)
                .setNeutralButton(AppLocalization.t("Recheck"), (ignored, which) -> showFeatureDetails(feature))
                .create();
        showPersianDialog(dialog);
        if (feature != Feature.AGENT && feature != Feature.PUSH) return;
        Executors.newSingleThreadExecutor().execute(() -> {
            String live;
            try {
                AgentClient client = new AgentClient(this);
                JSONObject result = new JSONObject(feature == Feature.PUSH
                        ? client.pushStatus()
                        : AppConfig.configured(this) ? client.status() : client.health());
                if (feature == Feature.PUSH) {
                    String cloudLogs;
                    try {
                        cloudLogs = cloudAgentLogs(new JSONObject(client.debugSnapshot()));
                    } catch (Exception error) {
                        cloudLogs = AppLocalization.t("Agent Cloud Event Read Failed:") + DebugRedactor.sanitize(
                                error.getClass().getSimpleName() + " · " + error.getMessage());
                    }
                    String liveCloudLogs = cloudLogs;
                    runOnUiThread(() -> {
                        updatePushStatus(result);
                        updateVisibleStatus();
                        if (dialog.isShowing()) dialog.setMessage(featureDetails(feature,
                                AppLocalization.t("Real Time Query:/api/push/status · HTTP 200\n\nAgent Cloud Event (New to Old)\n")
                                        + liveCloudLogs));
                    });
                    return;
                }
                live = AppLocalization.t("Real Time Query:") + (AppConfig.configured(this) ? "/api/android/status" : "/api/health")
                        + AppLocalization.t(" · HTTP 200\nReturn:ok=") + result.optBoolean("ok", false)
                        + AppLocalization.t(" · runtime_profile=") + result.optString("runtime_profile", AppLocalization.t("Unknown"))
                        + (AppConfig.configured(this)
                            ? AppLocalization.t(" · pending_commands=") + result.optInt("pending_commands", 0)
                            : AppLocalization.t(" · version=") + result.optString("version", AppLocalization.t("Unknown")));
            } catch (Exception error) {
                live = AppLocalization.t("Live query failed:") + DebugRedactor.sanitize(
                        error.getClass().getSimpleName() + " · " + error.getMessage());
                BridgeLog.error(AppLocalization.t("feature_diagnostic_failed feature=") + feature, error);
            }
            String outcome = live;
            runOnUiThread(() -> {
                if (dialog.isShowing()) dialog.setMessage(AppLocalization.t(featureDetails(feature, outcome)));
            });
        });
    }

    private String cloudAgentLogs(JSONObject snapshot) {
        JSONArray events = snapshot.optJSONArray("events");
        if (events == null) return AppLocalization.t("Agent did not return event list");
        StringBuilder output = new StringBuilder();
        int count = 0;
        for (int index = events.length() - 1; index >= 0 && count < 10; index--) {
            JSONObject event = events.optJSONObject(index);
            if (event == null) continue;
            String category = event.optString("category", "");
            if (!category.equals("push") && !category.startsWith("cloud")) continue;
            if (output.length() > 0) output.append('\n');
            output.append(DebugRedactor.sanitize(event.optString("timestamp", "")))
                    .append(" · ").append(category)
                    .append(" · ").append(DebugRedactor.sanitize(event.optString("summary", "")));
            String payload = event.optString("payload", "");
            if (!payload.isEmpty()) output.append("\n  ").append(
                    payload.contains("://") ? AppLocalization.t("[May contain media credentials, link details omitted]")
                            : DebugRedactor.sanitize(payload));
            count++;
        }
        return output.length() == 0 ? AppLocalization.t("No Push / Cloud events yet") : output.toString();
    }

    private String featureTitle(Feature feature) {
        return switch (feature) {
            case VOWLAN -> "VoWLAN connection details";
            case AGENT -> RuntimeMode.agentLabel(this) + " Details";
            case AUDIO_BRIDGE -> "Audio Bridge Details";
            case PUSH -> "Push / Relay Details";
            case ITAMAS -> "Permission Channel Details";
        };
    }

    private String featureDetails(Feature feature, String live) {
        String log = BridgeLog.read();
        String details;
        String[] keywords;
        switch (feature) {
            case VOWLAN -> {
                boolean paired = com.itamas.voble.VoBLEGatewayService.hasStoredCredential(this);
                boolean connected = com.itamas.voble.VoBLEGatewayService.isAuthenticated();
                details = "Bluetooth:" + (connected ? AppLocalization.t("Connected") : (paired ? AppLocalization.t("Waiting for iPhone") : AppLocalization.t("Not paired")));
                keywords = new String[]{"voble", "pairing"};
            }
            case AGENT -> {
                details = "Status:" + agentDetail
                        + AppLocalization.t("\nThe reason:") + (agentOnline ? AppLocalization.t("Last status check passed")
                            : AppLocalization.t("Check front desk service, notification permissions and system power saving restrictions"))
                        + "\n" + agentRefreshMessage;
                keywords = new String[]{"agent", "standalone"};
            }
            case AUDIO_BRIDGE -> {
                String itamas = ItamasBridgeManager.get(this).status();
                String reason = !privilegeReady() ? AppLocalization.t("Direct ADB bridge is disconnected. Open Audio bridge setup to connect.")
                        : !pcmBridgeRunning() ? AppLocalization.t("Audio Bridge process not running yet")
                        : AppLocalization.t("Current check item satisfied; still need actual call verification bidirectional audio");
                details = AppLocalization.t("Permission channel:") + itamas + AppLocalization.t("\nBridge Status:") + (pcmBridgeRunning() ? AppLocalization.t("Running") : AppLocalization.t("Not started"))
                        + AppLocalization.t("\nReason for Status:") + reason;
                keywords = new String[]{"pcm", "direct_adb", "itamas"};
            }
            case PUSH -> {
                details = "Status:" + pushDetail + "\n" + pushDiagnostic
                        + AppLocalization.t("\nThe reason:") + (agentOnline ? AppLocalization.t("Please check the switch,Relay The address APNs token With Recent Mistakes")
                            : AppLocalization.t("Cloud registration or heartbeat cannot be confirmed when Agent is unavailable"));
                keywords = new String[]{"push", "relay", "pairing"};
            }
            case ITAMAS -> {
                String itamas = ItamasBridgeManager.get(this).status();
                details = "Status:" + itamas + AppLocalization.t("\nThe reason:") + (privilegeReady()
                        ? AppLocalization.t("Permission channel connected. Test a call to verify two-way audio.")
                        : AppLocalization.t("Check the selected access method. For direct mode, open Direct setup and start the connection."));
                keywords = new String[]{"direct_adb", "itamas", "local_output"};
            }
            default -> throw new IllegalStateException(AppLocalization.t("Unknown feature"));
        }
        String recent = MainScreenPresentation.recentMatchingLogLines(log, 12, keywords);
        return details + (live.isEmpty() ? "" : "\n\n" + live)
                + AppLocalization.t("\n\nRelated Logs (New to Old)\n") + recent;
    }

	private void checkAVFEnvironmentAtStartup() {
		StandaloneAgentService.start(this);
		completeStartupSetup();
	}

    private void updateVisibleStatus() {
        if (status != null) status.setText(roleText() + AppLocalization.t("\nAgent: ") + agentDetail);
        if (currentPage == Page.SETTINGS && settingsSection == 5 && contentHost != null
                && bottomBar.getVisibility() == View.VISIBLE) showPage(Page.SETTINGS);
    }

    private void refreshStatus() {
        refreshItamasStatus();
    }

    private String callAudioVolumeExplanation() {
        boolean fa = AppLocalization.isPersian();
        String policy = AppConfig.callAudioVolumePolicy(this);
        if ("mute".equals(policy)) {
            return fa
                    ? "پس از پاسخ دادن به تماس روی آیفون، صدای اسپیکر و بلندگوی مکالمه گوشی اندروید به‌طور کامل قطع می‌شود و پس از پایان تماس به حالت قبلی برمی‌گردد. اگر روی برخی گوشی‌ها صدای طرف مقابل در آیفون قطع شد، گزینه «حداقل صدای ممکن» را انتخاب کنید."
                    : "When a call is answered on iPhone, Android's speaker and earpiece are completely muted and automatically restored after hangup. If the remote voice is silent on a coupled audio HAL, switch to Minimum nonzero volume.";
        }
        if ("preserve_volume".equals(policy)) {
            return fa
                    ? "حجم صدای گوشی اندروید تغییر نمی‌کند و می‌توانید در حین تماس با دکمه‌های صدا آن را دستی تنظیم کنید."
                    : "Android call volume is left untouched so you can adjust it manually during the call.";
        }
        return fa
                ? "هنگام مکالمه روی آیفون، اسپیکر اندروید خاموش شده و صدای مکالمه روی کمترین سطح غیرصفر (۱) قرار می‌گیرد تا هم صدای نشتی به حداقل برسد و هم صدای طرف مقابل در آیفون قطع نشود؛ پس از پایان تماس به حالت قبل برمی‌گردد."
                : "During iPhone calls, Android's speakerphone is forced off and call volume is lowered to the minimum nonzero level (1) so remote audio is never silenced; volume is restored after hangup.";
    }

    private void refreshItamasStatus() {
        if (itamasStatus == null) return;
        boolean fa = AppLocalization.isPersian();
        ItamasBridgeManager mgr = ItamasBridgeManager.get(this);
        if (mgr.privilegeConnected() && mgr.bridgeRunning()) {
            itamasStatus.setText(fa ? "● پل صوتی متصل و آماده است" : "● Audio bridge connected and ready");
            itamasStatus.setTextColor(PRIMARY);
        } else if (mgr.isDirectConnecting()) {
            itamasStatus.setText(fa ? "● در حال اتصال به پل صوتی…" : "● Connecting to audio bridge…");
            itamasStatus.setTextColor(BLUE);
        } else if (mgr.privilegeConnected()) {
            itamasStatus.setText(fa ? "● دسترسی برقرار است · در حال آماده‌سازی پل صوتی…" : "● Connected · starting audio bridge…");
            itamasStatus.setTextColor(WARNING);
        } else {
            itamasStatus.setText(fa ? "● پل صوتی متصل نیست" : "● Audio bridge not connected");
            itamasStatus.setTextColor(MUTED);
        }
    }

    private void refreshDebugLog() {
        if (debugRows == null) return;
        String log = BridgeLog.read();
        if (log.equals(lastRenderedDebugLog) && activeDebugFilter.equals(lastRenderedDebugFilter)) return;
        lastRenderedDebugLog = log;
        lastRenderedDebugFilter = activeDebugFilter;
        debugRows.removeAllViews();
        String visible = MainScreenPresentation.recentLogLines(
                log, activeDebugFilter, 60);
        if (visible.equals("No debug logs yet") || visible.equals("No log for this category")) {
            TextView empty = description(visible);
            empty.setGravity(Gravity.CENTER);
            empty.setPadding(dp(8), dp(28), dp(8), dp(28));
            debugRows.addView(empty);
            return;
        }
        String[] lines = visible.split("\\R");
        for (int index = 0; index < lines.length; index++) {
            LinearLayout row = new LinearLayout(this);
            row.setOrientation(LinearLayout.HORIZONTAL);
            row.setGravity(Gravity.TOP);
            row.setPadding(dp(2), dp(6), dp(2), dp(6));

            View dot = new View(this);
            dot.setBackground(rounded(MainScreenPresentation.isErrorLog(lines[index]) ? DANGER : PRIMARY,
                    4, Color.TRANSPARENT, 0));
            LinearLayout.LayoutParams dotParams = new LinearLayout.LayoutParams(dp(7), dp(7));
            dotParams.topMargin = dp(5);
            row.addView(dot, dotParams);

            LinearLayout copy = column(dp(9));
            TextView metadata = label(MainScreenPresentation.logMetadata(lines[index]),
                    10, MUTED, Gravity.START);
            copy.addView(metadata);
            TextView title = label(MainScreenPresentation.activitySummary(lines[index]),
                    13, TEXT, Gravity.START);
            title.setTypeface(uiTypeface(true));
            copy.addView(title, matchWithTop(1));
            TextView detail = label(MainScreenPresentation.eventBody(lines[index]),
                    11, MUTED, Gravity.START);
            detail.setTypeface(Typeface.MONOSPACE);
            copy.addView(detail, matchWithTop(1));
            row.addView(copy, weighted());
            debugRows.addView(row);

            if (index < lines.length - 1) {
                View divider = new View(this);
                divider.setBackgroundColor(BORDER);
                LinearLayout.LayoutParams dividerParams = new LinearLayout.LayoutParams(
                        ViewGroup.LayoutParams.MATCH_PARENT, dp(1));
                dividerParams.leftMargin = dp(18);
                debugRows.addView(divider, dividerParams);
            }
        }
    }

    private void copyDebugLog() {
        String value = BridgeLog.read();
        getSystemService(ClipboardManager.class).setPrimaryClip(
                ClipData.newPlainText(AppLocalization.t("iTamas Debug Log"), value));
        toast(AppLocalization.t("The log has been copied"));
    }

    private void exportDebugLog() {
        Intent share = new Intent(Intent.ACTION_SEND);
        share.setType("text/plain");
        share.putExtra(Intent.EXTRA_SUBJECT, AppLocalization.t("iTamas Android Diagnostics"));
        share.putExtra(Intent.EXTRA_TEXT, BridgeLog.read());
        startActivity(Intent.createChooser(share, AppLocalization.t("Export Diagnostics")));
    }

	private void shareCrashReport() {
		String payload = CrashReportSharePayload.compose(
				CrashReportStore.read(getFilesDir()), BridgeLog.read());
		if (payload.isBlank()) {
			toast(AppLocalization.t("No crash report available"));
			return;
		}
		Intent share = new Intent(Intent.ACTION_SEND);
		share.setType("text/plain");
		share.putExtra(Intent.EXTRA_SUBJECT, AppLocalization.t("iTamas Android Crash Report"));
		share.putExtra(Intent.EXTRA_TEXT, payload);
		startActivity(Intent.createChooser(share, AppLocalization.t("Send Crash Report")));
	}

	private void maybeShowCrashReportPrompt() {
		if (!resumed || startupSetupInFlight || isFinishing() || isDestroyed()) return;
        if (crashPromptShown || !CrashReportStore.hasReport(getFilesDir())) {
            appUpdates.foreground();
            return;
        }
		crashPromptShown = true;
		AlertDialog dialog = new AlertDialog.Builder(this)
				.setTitle(AppLocalization.t("Previous Crash Detected"))
				.setMessage(AppLocalization.t("iTamas has saved the redaction report natively. Will it not automatically upload, is it now sent to developers?"))
				.setPositiveButton(AppLocalization.t("Send"), (ignored, which) -> shareCrashReport())
				.setNeutralButton(AppLocalization.t("View View"), (ignored, which) -> showPage(Page.DEBUG))
				.setNegativeButton(AppLocalization.t("Later"), null)
				.setOnDismissListener(ignored -> appUpdates.foreground())
				.create();
		showPersianDialog(dialog);
	}

    private void saveConfiguration() {
        try {
            if (RuntimeMode.isStandalone(this)) {
                AppConfig.save(this, "", "", selectedMode);
            } else {
                AppConfig.save(this, endpoint.getText().toString(), token.getText().toString(), selectedMode);
            }
            StandaloneAgentService.start(this);
            toast(RuntimeMode.isStandalone(this)
                    ? AppLocalization.t("Mode is saved, built-in Agent is starting") : AppLocalization.t("Configuration saved, daemon service is starting"));
            refreshAgent();
        } catch (IllegalArgumentException error) {
            toast(error.getMessage());
        }
    }

    private String roleText() {
        return AppLocalization.t("Default Phone Role:") + (dialerRoleHeld() ? AppLocalization.t("Enabled") : AppLocalization.t("Not enabled"));
    }

    private boolean dialerRoleHeld() {
        RoleManager manager = getSystemService(RoleManager.class);
        return manager != null && manager.isRoleAvailable(RoleManager.ROLE_DIALER)
                && manager.isRoleHeld(RoleManager.ROLE_DIALER);
    }

    private void refreshPrivilegeTile() {
        ItamasBridgeManager manager = ItamasBridgeManager.get(this);
        boolean ready = manager.privilegeConnected();
        BridgeNotification.refreshPinnedWidget(this);
        if (currentPage == Page.STATUS && privilegeFeatureRow != null) {
            renderHomeServiceRow(privilegeFeatureRow, ready);
        }
        if (privilegeHealthTile == null) return;
        styleHealthTileState(privilegeHealthTile, ready);
    }

    private boolean privilegeReady() {
        return ItamasBridgeManager.get(this).privilegeConnected();
    }

    private boolean pcmBridgeRunning() {
        return ItamasBridgeManager.get(this).bridgeRunning();
    }

    private String latestActivity() {
        String line = MainScreenPresentation.recentLogLines(BridgeLog.read(), "", 1);
        return AppLocalization.t("No debug logs yet").equals(line)
                ? AppLocalization.t("Waiting for connection activity")
                : AppLocalization.t("Just now ") + MainScreenPresentation.activitySummary(line);
    }

    private LinearLayout pageRoot() {
        LinearLayout root = new LinearLayout(this);
        root.setOrientation(LinearLayout.VERTICAL);
        root.setPadding(dp(18), dp(20), dp(18), dp(116));
        root.setLayoutDirection(AppLocalization.isPersian() ? View.LAYOUT_DIRECTION_RTL : View.LAYOUT_DIRECTION_LTR);
        root.setBackgroundColor(BG);
        return root;
    }

    private View scroll(View content) {
        ScrollView scroll = new ScrollView(this);
        scroll.setFillViewport(true);
        scroll.setClipToPadding(false);
        scroll.setOverScrollMode(View.OVER_SCROLL_NEVER);
        if (content instanceof LinearLayout root) {
            int headerIndex = -1;
            for (int index = 0; index < Math.min(2, root.getChildCount()); index++) {
                if ("airsim-page-header".equals(root.getChildAt(index).getTag())) {
                    headerIndex = index;
                    break;
                }
            }
            if (headerIndex >= 0) {
                LinearLayout shell = new LinearLayout(this);
                shell.setOrientation(LinearLayout.VERTICAL);
                shell.setLayoutDirection(AppLocalization.isPersian() ? View.LAYOUT_DIRECTION_RTL : View.LAYOUT_DIRECTION_LTR);
                shell.setBackgroundColor(BG);
                LinearLayout fixed = new LinearLayout(this);
                fixed.setOrientation(LinearLayout.VERTICAL);
                fixed.setPadding(dp(18), dp(12), dp(18), dp(10));
                fixed.setBackgroundColor(BG);
                // On detail pages the Back button stays next to the heading.
                for (int index = 0; index <= headerIndex; index++) {
                    View header = root.getChildAt(0);
                    root.removeViewAt(0);
                    fixed.addView(header);
                }
                root.setPadding(dp(18), dp(12), dp(18), dp(116));
                shell.addView(fixed);
                scroll.addView(root, new ScrollView.LayoutParams(
                        ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));
                shell.addView(scroll, new LinearLayout.LayoutParams(
                        ViewGroup.LayoutParams.MATCH_PARENT, 0, 1));
                return shell;
            }
        }
        scroll.addView(content, new ScrollView.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        return scroll;
    }

    private LinearLayout card(int color, int radius) {
        LinearLayout card = new LinearLayout(this);
        if (color == SURFACE) {
            android.graphics.drawable.GradientDrawable glassBg = new android.graphics.drawable.GradientDrawable(
                    android.graphics.drawable.GradientDrawable.Orientation.TL_BR,
                    darkMode ? new int[]{Color.rgb(24, 31, 46), Color.rgb(17, 23, 35)}
                             : new int[]{Color.WHITE, Color.rgb(246, 250, 255)});
            glassBg.setCornerRadius(dp(radius));
            glassBg.setStroke(dp(1), darkMode ? Color.argb(56, 148, 163, 184) : Color.argb(145, 203, 213, 225));
            card.setBackground(glassBg);
            card.setElevation(dp(3));
        } else {
            card.setBackground(rounded(color, radius, BORDER, 1));
            card.setElevation(dp(2));
        }
        return card;
    }

    private LinearLayout row() {
        LinearLayout row = new LinearLayout(this);
        row.setOrientation(LinearLayout.HORIZONTAL);
        row.setLayoutDirection(AppLocalization.isPersian() ? View.LAYOUT_DIRECTION_RTL : View.LAYOUT_DIRECTION_LTR);
        return row;
    }

    private LinearLayout column(int startPadding) {
        LinearLayout column = new LinearLayout(this);
        column.setOrientation(LinearLayout.VERTICAL);
        column.setLayoutDirection(AppLocalization.isPersian() ? View.LAYOUT_DIRECTION_RTL : View.LAYOUT_DIRECTION_LTR);
        if (startPadding > 0) column.setPadding(startPadding, 0, 0, 0);
        return column;
    }

    private TextView sectionTitle(String value) {
        TextView title = label(value, 16, TEXT, Gravity.START);
        title.setTypeface(headerTypeface());
        return title;
    }

    private Typeface headerTypeface() { return AppLocalization.isPersian() ? uiTypeface(true) : Typeface.DEFAULT_BOLD; }

    private TextView overline(String value) {
        TextView text = label(value, 12, MUTED, Gravity.START);
        text.setLetterSpacing(0.04f);
        return text;
    }

    private TextView description(String value) {
        TextView text = label(value, 12, MUTED, Gravity.START);
        text.setLineSpacing(dp(1), 1f);
        return text;
    }

    private android.graphics.drawable.RippleDrawable buttonBackground(int color, int radius) {
        return new android.graphics.drawable.RippleDrawable(
                ColorStateList.valueOf(Color.argb(55, 55, 112, 200)),
                rounded(color, radius, BORDER, 1),
                rounded(SURFACE, radius, Color.TRANSPARENT, 0));
    }

    private void animateButton(View button) {
        button.setOnTouchListener((view, event) -> {
            int action = event.getActionMasked();
            if (action == android.view.MotionEvent.ACTION_DOWN) {
                view.animate().cancel();
                view.animate().scaleX(0.96f).scaleY(0.96f).setDuration(90)
                        .withEndAction(() -> view.animate().scaleX(1f).scaleY(1f)
                                .setDuration(180).start()).start();
            } else if (action == android.view.MotionEvent.ACTION_UP
                    || action == android.view.MotionEvent.ACTION_CANCEL) {
                view.animate().cancel();
                view.animate().scaleX(1f).scaleY(1f).setDuration(140).start();
            }
            return false;
        });
        button.addOnAttachStateChangeListener(new View.OnAttachStateChangeListener() {
            @Override public void onViewAttachedToWindow(View view) {
                view.setScaleX(1f); view.setScaleY(1f);
            }
            @Override public void onViewDetachedFromWindow(View view) {
                view.animate().cancel();
                view.setScaleX(1f); view.setScaleY(1f);
            }
        });
    }

    private TextView label(String value, int sp, int color, int gravity) {
        TextView view = new TextView(this);
        view.setText(AppLocalization.t(value));
        view.setTextSize(sp);
        view.setTextColor(color);
        view.setTypeface(uiTypeface(false));
        view.setLayoutDirection(AppLocalization.isPersian() ? View.LAYOUT_DIRECTION_RTL : View.LAYOUT_DIRECTION_LTR);
        view.setTextDirection(AppLocalization.isPersian() ? View.TEXT_DIRECTION_RTL : View.TEXT_DIRECTION_LTR);
        view.setGravity(gravity);
        view.setFontFeatureSettings("kern");
        return view;
    }

    private Typeface uiTypeface(boolean bold) {
        if (AppLocalization.isPersian()) {
            Typeface font = bold ? vazirBold : vazirRegular;
            if (font != null) return font;
        }
        return bold ? Typeface.DEFAULT_BOLD : Typeface.DEFAULT;
    }

    /** Covers translated Persian labels created by Android widgets as well as our own label helper. */
    private void applyPersianTypeface(View view) {
        if (!AppLocalization.isPersian() || view == null) return;
        if (view instanceof TextView text && containsPersian(text.getText())) {
            boolean bold = text.getTypeface() != null && text.getTypeface().isBold();
            text.setTypeface(uiTypeface(bold));
        }
        if (view instanceof ViewGroup group) {
            for (int index = 0; index < group.getChildCount(); index++) {
                applyPersianTypeface(group.getChildAt(index));
            }
        }
    }

    private void showOfflineAudioPortDialog(Switch targetSwitch) {
        boolean fa = AppLocalization.isPersian();
        LinearLayout content = new LinearLayout(this);
        content.setOrientation(LinearLayout.VERTICAL);
        content.setGravity(Gravity.CENTER_HORIZONTAL);
        content.setPadding(dp(22), dp(22), dp(22), dp(18));
        content.setLayoutDirection(fa ? View.LAYOUT_DIRECTION_RTL : View.LAYOUT_DIRECTION_LTR);
        content.setBackground(rounded(SURFACE, 26, BORDER, 1));

        ImageView gear = icon(android.R.drawable.ic_menu_preferences, Color.rgb(79, 70, 229), 52);
        gear.setPadding(dp(12), dp(12), dp(12), dp(12));
        gear.setBackground(rounded(Color.argb(darkMode ? 55 : 28, 79, 70, 229), 26, 0, 0));
        content.addView(gear, new LinearLayout.LayoutParams(dp(52), dp(52)));

        TextView title = label(fa ? "راه افتادن صدای تماس حتی بدون وای‌فای"
                : "Start call audio even without Wi-Fi", 18, TEXT, Gravity.CENTER);
        title.setTypeface(uiTypeface(true));
        content.addView(title, matchWithTop(14));

        String bodyText = fa
                ? "بعد از روشن و خاموش شدن این گوشی، به محض اینکه به یک شبکه‌ی وای‌فای وصل شود، صدای تماس خودش دوباره راه می‌افتد. هر وای‌فایی کافی است، حتی بدون اینترنت یا هات‌اسپات یک گوشی دیگر. تا آن موقع تماس‌ها را با همین گوشی جواب می‌دهید؛ پیامک و زنگ خوردن تماس روی آیفون در هر حال کار می‌کند.\n\n"
                  + "اگر این را روشن کنید، آی‌تماس بعد از هر روشن و خاموش شدن پورت شبکه‌ی ۵۵۵۵ برای adb را هم باز می‌کند (تا روشن و خاموش شدن بعدی) تا صدای تماس حتی بدون هیچ وای‌فایی هم راه بیفتد. adb آنجا هم کلید مجاز می‌خواهد.\n\n"
                  + "به‌طور پیش‌فرض روشن است. اگر بعداً خاموشش کنید، پورت در روشن و خاموش شدن بعدی بسته می‌شود."
                : "After restarting this phone, call audio automatically resumes as soon as it connects to any Wi-Fi network (even without internet or another phone's hotspot). Until then, SMS and incoming call alerts on iPhone still work.\n\n"
                  + "If you enable this option, iTamas also opens ADB network port 5555 (until the next reboot) so call audio can start even without any Wi-Fi network. ADB still requires an authorized key.\n\n"
                  + "This is on by default. If you disable it later, the port closes on the next reboot.";
        TextView body = label(bodyText, 13, MUTED, Gravity.CENTER);
        body.setLineSpacing(dp(4), 1f);
        content.addView(body, matchWithTop(12));

        LinearLayout buttons = row();
        buttons.setGravity(Gravity.CENTER);
        AlertDialog dialog = new AlertDialog.Builder(this).setView(content).create();
        if (dialog.getWindow() != null) dialog.getWindow().setBackgroundDrawableResource(android.R.color.transparent);

        TextView cancelBtn = label(fa ? "انصراف" : "Cancel", 14, Color.rgb(79, 70, 229), Gravity.CENTER);
        cancelBtn.setTypeface(uiTypeface(true));
        cancelBtn.setPadding(dp(18), dp(12), dp(18), dp(12));
        cancelBtn.setOnClickListener(v -> dialog.dismiss());

        TextView enableBtn = primaryButton(fa ? "روشن کردن" : "Enable", Color.rgb(99, 102, 241));
        enableBtn.setMinHeight(dp(44));
        enableBtn.setPadding(dp(22), dp(10), dp(22), dp(10));
        enableBtn.setOnClickListener(v -> {
            getSharedPreferences("direct_adb", MODE_PRIVATE).edit()
                    .putBoolean("offline_tcpip_5555", true).apply();
            targetSwitch.setChecked(true);
            ItamasBridgeManager.get(this).applyOfflineTcpip5555Now();
            dialog.dismiss();
            toast(fa ? "پورت ۵۵۵۵ برای راه‌اندازی بدون وای‌فای فعال شد"
                     : "Port 5555 enabled for Wi-Fi-less audio startup");
        });
        animateButton(enableBtn);

        buttons.addView(cancelBtn, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1));
        buttons.addView(enableBtn, new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1));
        content.addView(buttons, matchWithTop(18));
        applyPersianTypeface(content);
        dialog.show();
    }

    private void showPersianDialog(AlertDialog dialog) {
        dialog.setOnShowListener(ignored -> {
            if (dialog.getWindow() != null) applyPersianTypeface(dialog.getWindow().getDecorView());
        });
        dialog.show();
    }

    private static boolean containsPersian(CharSequence value) {
        if (value == null) return false;
        for (int index = 0; index < value.length(); index++) {
            char character = value.charAt(index);
            if ((character >= '\u0600' && character <= '\u06FF')
                    || (character >= '\u0750' && character <= '\u077F')
                    || (character >= '\u08A0' && character <= '\u08FF')) return true;
        }
        return false;
    }

    private EditText input(String hint, int type) {
        EditText view = new EditText(this);
        view.setTypeface(uiTypeface(false));
        view.setHint(AppLocalization.t(hint));
        view.setHintTextColor(MUTED);
        view.setTextColor(TEXT);
        view.setTextSize(15);
        view.setInputType(type);
        view.setSingleLine(true);
        view.setTextDirection(View.TEXT_DIRECTION_LTR);
        view.setLayoutDirection(View.LAYOUT_DIRECTION_LTR);
        view.setPadding(dp(14), dp(11), dp(14), dp(11));
        view.setBackground(rounded(SURFACE_HIGH, 15, BORDER, 1));
        return view;
    }

    private int darkenColor(int color, float factor) {
        int r = Math.max(0, Math.min(255, Math.round(Color.red(color) * factor)));
        int g = Math.max(0, Math.min(255, Math.round(Color.green(color) * factor)));
        int b = Math.max(0, Math.min(255, Math.round(Color.blue(color) * factor)));
        return Color.rgb(r, g, b);
    }

    private HomeVisuals.ShimmerActionButton shimmerCtaButton(String title, boolean connectedStyle) {
        HomeVisuals.ShimmerActionButton btn = new HomeVisuals.ShimmerActionButton(this);
        btn.setConnectedStyle(connectedStyle);
        btn.setText(title);
        btn.setTextSize(14);
        btn.setTextColor(Color.WHITE);
        btn.setTypeface(uiTypeface(true));
        btn.setGravity(Gravity.CENTER);
        btn.setMaxLines(1);
        btn.setEllipsize(TextUtils.TruncateAt.END);
        btn.setShowActionBadge(true);
        btn.setMinHeight(dp(48));
        btn.setPaddingRelative(dp(20), dp(10), dp(40), dp(10));
        btn.setElevation(0f);
        animateButton(btn);
        return btn;
    }

    private TextView primaryButton(String title, int color) {
        TextView button = label(title, 15, Color.WHITE, Gravity.CENTER);
        button.setTypeface(uiTypeface(true));
        button.setShadowLayer(2f, 0f, 1f, Color.argb(95, 0, 0, 0));
        button.setMinHeight(dp(48));
        button.setPadding(dp(16), dp(10), dp(16), dp(10));
        int base = darkMode ? darkenColor(color, 0.80f) : color;
        int deep = darkenColor(base, 0.78f);
        android.graphics.drawable.GradientDrawable grad = new android.graphics.drawable.GradientDrawable(
                android.graphics.drawable.GradientDrawable.Orientation.TL_BR,
                new int[]{base, deep});
        grad.setCornerRadius(dp(16));
        grad.setStroke(dp(1), Color.argb(72, 255, 255, 255));
        button.setBackground(grad);
        button.setElevation(dp(3));
        button.setClickable(true);
        button.setFocusable(true);
        animateButton(button);
        return button;
    }

    private TextView tintedButton(String title, int accent) {
        TextView button = label(title, 13, accent, Gravity.CENTER);
        button.setTypeface(uiTypeface(true));
        button.setMaxLines(1);
        button.setEllipsize(TextUtils.TruncateAt.END);
        button.setMinHeight(dp(44));
        button.setPadding(dp(12), dp(9), dp(12), dp(9));
        button.setBackground(rounded(
                Color.argb(darkMode ? 44 : 22, Color.red(accent), Color.green(accent), Color.blue(accent)),
                15,
                Color.argb(darkMode ? 105 : 70, Color.red(accent), Color.green(accent), Color.blue(accent)),
                1));
        button.setClickable(true);
        button.setFocusable(true);
        animateButton(button);
        return button;
    }

    private TextView secondaryButton(String title) {
        TextView button = label(title, 13, TEXT, Gravity.CENTER);
        button.setTypeface(uiTypeface(true));
        button.setMinHeight(dp(46));
        button.setPadding(dp(12), dp(9), dp(12), dp(9));
        android.graphics.drawable.GradientDrawable glassBtn = new android.graphics.drawable.GradientDrawable(
                android.graphics.drawable.GradientDrawable.Orientation.TL_BR,
                darkMode ? new int[]{Color.rgb(30, 39, 56), Color.rgb(21, 28, 42)}
                         : new int[]{Color.WHITE, Color.rgb(241, 246, 254)});
        glassBtn.setCornerRadius(dp(16));
        glassBtn.setStroke(dp(1), darkMode ? Color.argb(72, 148, 163, 184) : Color.argb(155, 203, 213, 225));
        button.setBackground(glassBtn);
        button.setElevation(dp(1));
        button.setClickable(true);
        button.setFocusable(true);
        animateButton(button);
        return button;
    }

    private ImageView icon(int resource, int tint, int contentSize) {
        ImageView view = new ImageView(this);
        view.setImageResource(resource);
        view.setImageTintList(ColorStateList.valueOf(tint));
        view.setScaleType(ImageView.ScaleType.CENTER_INSIDE);
        view.setMinimumWidth(dp(contentSize));
        view.setMinimumHeight(dp(contentSize));
        return view;
    }

    private GradientDrawable rounded(int color, int radius, int strokeColor, int strokeWidth) {
        GradientDrawable drawable = new GradientDrawable();
        drawable.setColor(color);
        drawable.setCornerRadius(dp(radius));
        if (strokeWidth > 0 && strokeColor != Color.TRANSPARENT) {
            drawable.setStroke(dp(strokeWidth), strokeColor);
        }
        return drawable;
    }

    private LinearLayout.LayoutParams weighted() {
        return new LinearLayout.LayoutParams(0, ViewGroup.LayoutParams.WRAP_CONTENT, 1);
    }

    private LinearLayout.LayoutParams weightedWithStart(int start) {
        LinearLayout.LayoutParams params = weighted();
        params.setMarginStart(dp(start));
        return params;
    }

    private LinearLayout.LayoutParams weightedWithEnd(int end) {
        LinearLayout.LayoutParams params = weighted();
        params.setMarginEnd(dp(end));
        return params;
    }

    private LinearLayout.LayoutParams matchWithTop(int top) {
        LinearLayout.LayoutParams params = new LinearLayout.LayoutParams(
                ViewGroup.LayoutParams.MATCH_PARENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        params.topMargin = dp(top);
        return params;
    }

    private int dp(float value) {
        return Math.round(value * getResources().getDisplayMetrics().density);
    }

    private void toast(String message) {
        Toast.makeText(this, message, Toast.LENGTH_LONG).show();
    }

    @Override protected void onActivityResult(int request, int result, Intent data) {
        super.onActivityResult(request, result, data);
        if (request == BLUETOOTH_ENABLE_REQUEST) {
            renderConnectionState(); return;
        }
        if (request == DIAGNOSTIC_TXT_REQUEST) {
            if (result == RESULT_OK && data != null && data.getData() != null) {
                Uri destination = data.getData();
                DIAGNOSTIC_WORKER.execute(() -> {
                    try (java.io.OutputStream output = getContentResolver().openOutputStream(destination, "wt")) {
                        if (output == null) throw new java.io.IOException(AppLocalization.t("document unavailable"));
                        String report = AudioWatchdogReport.compose(AppInformation.version(this), Build.VERSION.SDK_INT,
                                Build.MANUFACTURER, Build.MODEL, BridgeLog.read());
                        output.write(report.getBytes(java.nio.charset.StandardCharsets.UTF_8));
                        runOnUiThread(() -> toast(AppLocalization.t("Watchdog TXT has been saved")));
                    } catch (Exception error) {
                        runOnUiThread(() -> toast(AppLocalization.t("Failed to save TXT, please try again or use copy log")));
                    }
                });
            }
            return;
        }
        refreshStatus();
        if (request == ROLE_REQUEST) {
            continueAfterSystemRoleRequest();
        } else if (request == DEFAULT_APPS_REQUEST) {
            if (dialerRoleHeld()) {
                showPage(currentPage);
                startupSetupInFlight = false;
                startupSetupPending = true;
                scheduleStartupSetup();
            } else showRequiredDialerRoleDialog();
        }
    }

    @Override protected void onNewIntent(Intent intent) {
        super.onNewIntent(intent);
        setIntent(intent);
        handleDonateDeepLink(intent);
        if (intent != null && Intent.ACTION_DIAL.equals(intent.getAction()) && intent.getData() != null) {
            showPage(Page.CALLS);
            if (number != null) number.setText(intent.getData().getSchemeSpecificPart());
        }
    }

    @Override protected void onSaveInstanceState(Bundle out) {
        super.onSaveInstanceState(out);
        out.putBoolean("wizard_battery", wizardOverlay != null && wizardOverlay.isBatteryStep());
    }

    @Override protected void onResume() {
        super.onResume();
        resumed = true;
        if (wizardOverlay != null && wizardOverlay.isBatteryStep()) wizardOverlay.refreshLiveState();
        handler.removeCallbacks(connectionRefresh);
        handler.post(connectionRefresh);
        if (hasVoBLEPermissions() && bluetoothEnabled()) {
            com.itamas.voble.VoBLEGatewayService.start(this);
        }
        if (RemoteRelayClient.get(this).isEnabled()) {
            StandaloneAgentService.start(this);
            RemoteRelayClient.get(this).startIfEnabled();
        }
        if (!getSharedPreferences("direct_adb", MODE_PRIVATE)
                .getBoolean("pairing_in_progress", false)) {
            ItamasBridgeManager.get(this).resumeDirectChannelAfterWirelessSettings();
        }
        if (startupSetupPending) scheduleStartupSetup();
        if (currentPage == Page.SETTINGS && !voBLEAuthenticationVisible) showPage(Page.SETTINGS);
        if ((currentPage == Page.STATUS || currentPage == Page.SETTINGS) && pcmStatusPoller != null) pcmStatusPoller.start();
        if (voBLEAuthenticationVisible) handler.post(voBLEAuthenticationRefresh);
        refreshItamasStatus();
        BridgeNotification.refreshPinnedWidget(this);
        refreshPreferredNetworkModesAsync(true);
        if (currentPage == Page.STATUS) refreshSimCards();
        if (currentPage == Page.RECENTS) loadRecentsAsync(false);
        else if (currentPage == Page.CONTACTS && selectedContactId < 0) loadContactsAsync(false);
		startSMSInboxBaselineIfAuthorized();
        if (startupSetupCompleted && !startupSetupPending && !startupSetupInFlight) {
            handler.post(this::maybeShowCrashReportPrompt);
        }
    }

    @Override protected void onPause() {
        resumed = false;
        handler.removeCallbacks(connectionRefresh);

        android.telephony.TelephonyManager phones = getSystemService(android.telephony.TelephonyManager.class);
        for (int slot = 0; slot < 2; slot++) stopNetworkDisplay(slot, phones);
        if (appUpdates != null) appUpdates.pause();
        if (pcmStatusPoller != null) pcmStatusPoller.stop();
        handler.removeCallbacks(voBLEAuthenticationRefresh);
        super.onPause();
    }

    @Override public void onBackPressed() {
        if (bottomBar != null && bottomBar.getVisibility() == View.GONE) {
            showPage(detailReturnPage);
            return;
        }
        if (currentPage == Page.CONTACTS && selectedContactId >= 0) {
            selectedContactId = -1; showPage(Page.CONTACTS); return;
        }
        if (currentPage == Page.DEBUG) {
            settingsSection = -1; showPage(Page.SETTINGS); return;
        }
        if (currentPage == Page.SETTINGS && settingsSection >= 0) {
            settingsSection = -1; showPage(Page.SETTINGS); return;
        }
        if (currentPage != Page.STATUS) {
            showPage(Page.STATUS);
            return;
        }
        super.onBackPressed();
    }

    @Override protected void onDestroy() {
        if (activeUpdateDialog != null) { try { activeUpdateDialog.dismiss(); } catch (Exception ignored) {} activeUpdateDialog = null; }
        if (appUpdates != null) appUpdates.destroy();
        if (donationManager != null) donationManager.destroy();
        handler.removeCallbacks(startupSetup);
        if (pcmStatusPoller != null) pcmStatusPoller.stop();
        handler.removeCallbacks(debugRefresh);
        handler.removeCallbacks(voBLEAuthenticationRefresh);
        dataLoader.shutdownNow();
        super.onDestroy();
    }

    private void handleDonateDeepLink(Intent intent) {
        if (intent == null) return;
        Uri data = intent.getData();
        if (data == null) return;
        if (!DonationManager.APP_DONATE_SCHEME.equalsIgnoreCase(data.getScheme())) return;
        if (!DonationManager.APP_DONATE_HOST.equalsIgnoreCase(data.getHost())) return;
        if ("1".equals(data.getQueryParameter("paid"))) {
            boolean fa = AppLocalization.isPersian();
            Toast.makeText(this,
                    fa ? "💚 سپاس فراوان از حمایت مالی شما از iTamas!"
                       : "💚 Thank you so much for supporting iTamas!",
                    Toast.LENGTH_LONG).show();
        }
    }


    private AlertDialog activeUpdateDialog;

    private void showAppUpdatePopup(AppUpdatePresenter.ReleaseInfo info) {
        if (info == null || !info.updateAvailable || isFinishing() || isDestroyed()) return;
        if (activeUpdateDialog != null && activeUpdateDialog.isShowing()) return;
        boolean fa = AppLocalization.isPersian();

        LinearLayout sheet = new LinearLayout(this);
        sheet.setOrientation(LinearLayout.VERTICAL);
        sheet.setGravity(Gravity.CENTER_HORIZONTAL);
        sheet.setPadding(dp(20), dp(22), dp(20), dp(18));
        sheet.setLayoutDirection(fa ? View.LAYOUT_DIRECTION_RTL : View.LAYOUT_DIRECTION_LTR);
        GradientDrawable bg = new GradientDrawable(
                GradientDrawable.Orientation.TL_BR,
                darkMode ? new int[]{Color.rgb(14, 34, 46), Color.rgb(15, 23, 42)}
                         : new int[]{Color.rgb(240, 253, 244), Color.WHITE});
        bg.setCornerRadius(dp(26));
        bg.setStroke(dp(1), Color.argb(darkMode ? 120 : 95, 16, 185, 129));
        sheet.setBackground(bg);

        FrameLayout halo = new FrameLayout(this);
        GradientDrawable hBg = new GradientDrawable();
        hBg.setShape(GradientDrawable.OVAL);
        hBg.setColor(Color.argb(darkMode ? 48 : 28, 16, 185, 129));
        halo.setBackground(hBg);
        halo.setPadding(dp(8), dp(8), dp(8), dp(8));
        halo.addView(new SettingsCategoryIcon(this, 8, PRIMARY),
                new FrameLayout.LayoutParams(dp(50), dp(50), Gravity.CENTER));
        sheet.addView(halo, new LinearLayout.LayoutParams(dp(66), dp(66)));

        TextView badge = label(fa ? "نسخه جدید iTamas منتشر شد!" : "NEW VERSION AVAILABLE", 10, PRIMARY, Gravity.CENTER);
        badge.setTypeface(uiTypeface(true));
        badge.setPadding(dp(12), dp(4), dp(12), dp(4));
        badge.setBackground(rounded(Color.argb(darkMode ? 52 : 24, 16, 185, 129), 999, Color.argb(95, 52, 211, 153), 1));
        LinearLayout.LayoutParams bLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT);
        bLp.topMargin = dp(12);
        sheet.addView(badge, bLp);

        TextView title = label(
                fa ? ("آپدیت " + info.tagName + " آماده نصب است") : ("Update " + info.tagName + " is ready"),
                17, TEXT, Gravity.CENTER);
        title.setTypeface(uiTypeface(true));
        sheet.addView(title, matchWithTop(8));

        // Version arrow strip
        LinearLayout verRow = row();
        verRow.setGravity(Gravity.CENTER);
        verRow.setLayoutDirection(View.LAYOUT_DIRECTION_LTR);
        TextView oldV = label("v" + AppUpdatePresenter.currentVersionName(this), 11, MUTED, Gravity.CENTER);
        oldV.setTypeface(Typeface.MONOSPACE, Typeface.BOLD);
        oldV.setPadding(dp(9), dp(4), dp(9), dp(4));
        oldV.setBackground(rounded(SURFACE_HIGH, 10, BORDER, 1));
        TextView arr = label("→", 14, PRIMARY, Gravity.CENTER);
        arr.setPadding(dp(8), 0, dp(8), 0);
        TextView newV = label(info.tagName, 11, PRIMARY, Gravity.CENTER);
        newV.setTypeface(Typeface.MONOSPACE, Typeface.BOLD);
        newV.setPadding(dp(9), dp(4), dp(9), dp(4));
        newV.setBackground(rounded(Color.argb(darkMode ? 52 : 24, 16, 185, 129), 10, Color.argb(110, 52, 211, 153), 1));
        verRow.addView(oldV, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        verRow.addView(arr, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        verRow.addView(newV, new LinearLayout.LayoutParams(ViewGroup.LayoutParams.WRAP_CONTENT, ViewGroup.LayoutParams.WRAP_CONTENT));
        sheet.addView(verRow, matchWithTop(10));

        if (!info.formattedSize().isEmpty()) {
            sheet.addView(label((fa ? "حجم فایل نصبی: " : "APK size: ") + info.formattedSize(), 11, MUTED, Gravity.CENTER), matchWithTop(6));
        }

        if (info.notes != null && !info.notes.isEmpty()) {
            ScrollView notesScroll = new ScrollView(this);
            notesScroll.setVerticalScrollBarEnabled(true);
            TextView notesTxt = label(info.notes, 12, MUTED, Gravity.START);
            notesTxt.setLineSpacing(dp(3), 1f);
            notesTxt.setPadding(dp(12), dp(10), dp(12), dp(10));
            notesScroll.addView(notesTxt);
            notesScroll.setBackground(rounded(SURFACE_HIGH, 14, BORDER, 1));
            LinearLayout.LayoutParams nsLp = new LinearLayout.LayoutParams(ViewGroup.LayoutParams.MATCH_PARENT, dp(130));
            nsLp.topMargin = dp(12);
            sheet.addView(notesScroll, nsLp);
        }

        AlertDialog dialog = new AlertDialog.Builder(this).setView(sheet).create();
        if (dialog.getWindow() != null) dialog.getWindow().setBackgroundDrawableResource(android.R.color.transparent);

        TextView dlBtn = primaryButton(fa ? "⬇️ دانلود نسخه جدید" : "⬇️ Download Update", PRIMARY);
        GradientDrawable dlGrad = new GradientDrawable(
                GradientDrawable.Orientation.LEFT_RIGHT,
                new int[]{Color.rgb(16, 185, 129), Color.rgb(14, 165, 233)});
        dlGrad.setCornerRadius(dp(16));
        dlBtn.setBackground(dlGrad);
        dlBtn.setOnClickListener(v -> {
            dialog.dismiss();
            openProjectURL(info.bestDownloadUrl());
        });
        sheet.addView(dlBtn, matchWithTop(16));

        LinearLayout subBtns = row();
        TextView detailsBtn = secondaryButton(fa ? "جزئیات در بروزرسانی" : "Update Page");
        detailsBtn.setOnClickListener(v -> {
            dialog.dismiss();
            settingsSection = 8;
            showPage(Page.SETTINGS);
        });
        TextView laterBtn = secondaryButton(fa ? "فعلاً نه" : "Later");
        laterBtn.setOnClickListener(v -> {
            if (appUpdates != null) appUpdates.markDismissedForNow(info.tagName);
            dialog.dismiss();
        });
        subBtns.addView(detailsBtn, weightedWithEnd(5));
        subBtns.addView(laterBtn, weightedWithStart(5));
        sheet.addView(subBtns, matchWithTop(8));

        dialog.setOnDismissListener(d -> {
            if (activeUpdateDialog == dialog) activeUpdateDialog = null;
        });
        applyPersianTypeface(sheet);
        activeUpdateDialog = dialog;
        dialog.show();
    }

    /** Crisp transparent-background vector Telegram & GitHub icons for Settings footer and cards. */
    private static final class MiniSocialIconView extends View {
        static final int ICON_TELEGRAM = 1;
        static final int ICON_GITHUB = 2;
        private final int type;
        private final android.graphics.Paint paint = new android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG);
        private final android.graphics.Path path = new android.graphics.Path();
        private final android.graphics.RectF rect = new android.graphics.RectF();

        MiniSocialIconView(android.content.Context context, int type, int tintColor) {
            super(context);
            this.type = type;
            paint.setColor(tintColor);
            paint.setStrokeCap(android.graphics.Paint.Cap.ROUND);
            paint.setStrokeJoin(android.graphics.Paint.Join.ROUND);
        }

        @Override protected void onDraw(android.graphics.Canvas canvas) {
            super.onDraw(canvas);
            float scale = Math.min(getWidth(), getHeight()) / 24.0f;
            canvas.save();
            canvas.scale(scale, scale);
            path.reset();
            if (type == ICON_TELEGRAM) {
                paint.setStyle(android.graphics.Paint.Style.FILL);
                paint.setAlpha(255);
                path.moveTo(21.4f, 4.2f);
                path.lineTo(2.4f, 11.6f);
                path.lineTo(8.8f, 14.0f);
                path.lineTo(18.0f, 7.6f);
                path.lineTo(11.3f, 15.2f);
                path.lineTo(16.8f, 20.1f);
                path.close();
                canvas.drawPath(path, paint);
                path.reset();
                path.moveTo(9.4f, 15.2f);
                path.lineTo(10.1f, 20.0f);
                path.lineTo(12.9f, 17.2f);
                path.close();
                paint.setAlpha(185);
                canvas.drawPath(path, paint);
            } else {
                paint.setStyle(android.graphics.Paint.Style.FILL);
                paint.setAlpha(255);
                canvas.drawOval(4.2f, 5.2f, 19.8f, 16.8f, paint);
                path.moveTo(5.8f, 8.8f);
                path.lineTo(5.0f, 3.4f);
                path.lineTo(9.8f, 5.8f);
                path.close();
                canvas.drawPath(path, paint);
                path.reset();
                path.moveTo(18.2f, 8.8f);
                path.lineTo(19.0f, 3.4f);
                path.lineTo(14.2f, 5.8f);
                path.close();
                canvas.drawPath(path, paint);
                rect.set(8.2f, 15.2f, 15.8f, 21.4f);
                canvas.drawRoundRect(rect, 2.6f, 2.6f, paint);
                paint.setStyle(android.graphics.Paint.Style.STROKE);
                paint.setStrokeWidth(2.1f);
                path.reset();
                path.moveTo(8.4f, 18.8f);
                path.cubicTo(5.4f, 19.0f, 4.8f, 16.8f, 3.4f, 16.6f);
                canvas.drawPath(path, paint);
            }
            canvas.restore();
        }
    }

    private static final class GuideCheckBadgeView extends View {
        private final android.graphics.Paint circlePaint = new android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG);
        private final android.graphics.Paint checkPaint = new android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG);
        private final int checkedColor;
        private final int mutedColor;
        private final boolean dark;
        private boolean checked;
        private float progress;

        GuideCheckBadgeView(android.content.Context context, int checkedColor, int mutedColor, boolean dark) {
            super(context);
            this.checkedColor = checkedColor;
            this.mutedColor = mutedColor;
            this.dark = dark;
            float d = context.getResources().getDisplayMetrics().density;
            checkPaint.setColor(Color.WHITE);
            checkPaint.setStyle(android.graphics.Paint.Style.STROKE);
            checkPaint.setStrokeWidth(2.4f * d);
            checkPaint.setStrokeCap(android.graphics.Paint.Cap.ROUND);
            checkPaint.setStrokeJoin(android.graphics.Paint.Join.ROUND);
        }

        void setChecked(boolean value, boolean animate) {
            boolean changed = (checked != value);
            checked = value;
            if (!animate || !android.animation.ValueAnimator.areAnimatorsEnabled()) {
                progress = value ? 1f : 0f;
                invalidate();
                return;
            }
            if (changed || (value && progress < 1f)) {
                android.animation.ValueAnimator anim = android.animation.ValueAnimator.ofFloat(progress, value ? 1f : 0f);
                anim.setDuration(value ? 340 : 200);
                anim.setInterpolator(value
                        ? new android.view.animation.OvershootInterpolator(1.3f)
                        : new android.view.animation.DecelerateInterpolator());
                anim.addUpdateListener(a -> {
                    progress = (float) a.getAnimatedValue();
                    invalidate();
                });
                anim.start();
            } else {
                invalidate();
            }
        }

        @Override protected void onDraw(android.graphics.Canvas canvas) {
            float w = getWidth(), h = getHeight();
            if (w <= 0 || h <= 0) return;
            float cx = w / 2f, cy = h / 2f;
            float d = getResources().getDisplayMetrics().density;
            float maxR = Math.min(w, h) * 0.44f;

            if (progress <= 0.02f) {
                circlePaint.setStyle(android.graphics.Paint.Style.STROKE);
                circlePaint.setStrokeWidth(1.8f * d);
                circlePaint.setColor(mutedColor);
                circlePaint.setAlpha(dark ? 120 : 100);
                canvas.drawCircle(cx, cy, maxR, circlePaint);
                return;
            }

            float p = Math.max(0f, Math.min(1.15f, progress));
            circlePaint.setStyle(android.graphics.Paint.Style.FILL);
            circlePaint.setColor(checkedColor);
            circlePaint.setAlpha((int) (45 * Math.min(1f, p)));
            canvas.drawCircle(cx, cy, maxR * 1.12f * Math.min(1.05f, p), circlePaint);

            circlePaint.setAlpha(255);
            canvas.drawCircle(cx, cy, maxR * Math.min(1.05f, p), circlePaint);

            float checkP = Math.max(0f, Math.min(1f, (progress - 0.15f) / 0.85f));
            if (checkP > 0f) {
                float x1 = cx - maxR * 0.40f, y1 = cy + maxR * 0.02f;
                float x2 = cx - maxR * 0.10f, y2 = cy + maxR * 0.34f;
                float x3 = cx + maxR * 0.44f, y3 = cy - maxR * 0.28f;
                android.graphics.Path path = new android.graphics.Path();
                path.moveTo(x1, y1);
                if (checkP <= 0.45f) {
                    float t = checkP / 0.45f;
                    path.lineTo(x1 + (x2 - x1) * t, y1 + (y2 - y1) * t);
                } else {
                    float t = (checkP - 0.45f) / 0.55f;
                    path.lineTo(x2, y2);
                    path.lineTo(x2 + (x3 - x2) * t, y2 + (y3 - y2) * t);
                }
                canvas.drawPath(path, checkPaint);
            }
        }
    }

    private static final class ModernCallHandsetDrawable extends android.graphics.drawable.Drawable {
        private final int size;
        private final android.graphics.Paint paint = new android.graphics.Paint(android.graphics.Paint.ANTI_ALIAS_FLAG);
        ModernCallHandsetDrawable(int size) {
            this.size = size;
            paint.setColor(Color.WHITE);
            paint.setStyle(android.graphics.Paint.Style.FILL);
        }
        @Override public int getIntrinsicWidth() { return size; }
        @Override public int getIntrinsicHeight() { return size; }
        @Override public void draw(android.graphics.Canvas canvas) {
            android.graphics.Rect b = getBounds();
            canvas.save();
            canvas.translate(b.left, b.top);
            canvas.scale(b.width() / 24f, b.height() / 24f);
            android.graphics.Path p = new android.graphics.Path();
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
