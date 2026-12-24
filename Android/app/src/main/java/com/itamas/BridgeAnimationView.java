package com.itamas;

import android.animation.ValueAnimator;
import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.DashPathEffect;
import android.graphics.LinearGradient;
import android.graphics.Paint;
import android.graphics.Path;
import android.graphics.RadialGradient;
import android.graphics.RectF;
import android.graphics.Shader;
import android.graphics.Typeface;
import android.view.View;
import android.view.animation.LinearInterpolator;

/**
 * Flagship animated dual-device bridge view with distinct, state-aware animations
 * for Bluetooth (VoBLE), Remote Server (Cloud), Dual Link, Local Wi-Fi, Connecting,
 * Bluetooth-Off, and Offline/Disconnected states.
 */
public final class BridgeAnimationView extends View {
    public static final int OFFLINE = 0, CONNECTING = 1, CONNECTED = 2, BLUETOOTH_OFF = 3;
    public static final int TRANSPORT_NONE = 0;
    public static final int TRANSPORT_BLUETOOTH = 1;
    public static final int TRANSPORT_REMOTE = 2;
    public static final int TRANSPORT_DUAL = 3;
    public static final int TRANSPORT_WIFI = 4;
    public static final int TRANSPORT_REMOTE_WAITING = 5;

    private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint glowPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint pathPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint textPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Path wavePath1 = new Path();
    private final Path wavePath2 = new Path();
    private final Path auxPath = new Path();
    private final RectF tempRect = new RectF();
    private ValueAnimator animator;
    private float phase;
    private int mode = OFFLINE;
    private int transport = TRANSPORT_NONE;
    private static volatile Typeface cachedPersianBold;
    private final boolean dark;
    private final Typeface persianBold;

    public BridgeAnimationView(Context context, boolean dark) {
        super(context);
        this.dark = dark;
        this.persianBold = loadPersianBold(context);
        setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
    }

    private static Typeface loadPersianBold(Context context) {
        if (cachedPersianBold != null) return cachedPersianBold;
        try {
            Typeface tf = Typeface.createFromAsset(context.getAssets(), "fonts/Vazirmatn-Bold.ttf");
            if (tf != null) cachedPersianBold = tf;
        } catch (Throwable ignored) { }
        return cachedPersianBold;
    }

    public void setMode(int next) {
        if (mode == next) return;
        mode = next;
        invalidate();
    }

    public void setTransport(int nextTransport) {
        if (transport == nextTransport) return;
        transport = nextTransport;
        invalidate();
    }

    public void setState(int nextMode, int nextTransport) {
        if (mode == nextMode && transport == nextTransport) return;
        mode = nextMode;
        transport = nextTransport;
        invalidate();
    }

    @Override protected void onAttachedToWindow() {
        super.onAttachedToWindow();
        if (!ValueAnimator.areAnimatorsEnabled()) return;
        if (animator != null) animator.cancel();
        animator = ValueAnimator.ofFloat(0f, 1f);
        animator.setDuration(2600);
        animator.setInterpolator(new LinearInterpolator());
        animator.setRepeatCount(ValueAnimator.INFINITE);
        animator.addUpdateListener(value -> {
            phase = (float) value.getAnimatedValue();
            invalidate();
        });
        animator.start();
    }

    @Override protected void onDetachedFromWindow() {
        if (animator != null) { animator.cancel(); animator = null; }
        super.onDetachedFromWindow();
    }

    @Override protected void onDraw(Canvas canvas) {
        super.onDraw(canvas);
        float d = getResources().getDisplayMetrics().density;
        float w = getWidth(), h = getHeight();
        if (w <= 0 || h <= 0) return;

        float cy = h * 0.44f;
        float leftX = w * 0.175f;
        float rightX = w * 0.825f;
        float phoneW = Math.min(44 * d, w * 0.175f);
        float phoneH = Math.min(76 * d, h * 0.58f);

        // Modern curated palette
        int emerald = Color.rgb(16, 185, 129);
        int cyan = Color.rgb(6, 182, 212);
        int sky = Color.rgb(56, 189, 248);
        int blue = Color.rgb(59, 130, 246);
        int violet = Color.rgb(139, 92, 246);
        int amber = Color.rgb(245, 158, 11);
        int coral = Color.rgb(244, 63, 94);
        int slate = dark ? Color.rgb(120, 134, 162) : Color.rgb(148, 163, 184);

        int effectiveTransport = transport;
        if (mode == CONNECTED && effectiveTransport == TRANSPORT_NONE) {
            effectiveTransport = TRANSPORT_BLUETOOTH;
        }

        int accentA;
        int accentB;
        if (mode == CONNECTED) {
            if (effectiveTransport == TRANSPORT_REMOTE) {
                accentA = blue;
                accentB = violet;
            } else if (effectiveTransport == TRANSPORT_DUAL) {
                accentA = emerald;
                accentB = violet;
            } else if (effectiveTransport == TRANSPORT_WIFI) {
                accentA = cyan;
                accentB = emerald;
            } else {
                accentA = emerald;
                accentB = cyan;
            }
        } else if (mode == CONNECTING) {
            accentA = effectiveTransport == TRANSPORT_REMOTE_WAITING ? blue : amber;
            accentB = violet;
        } else if (mode == BLUETOOTH_OFF) {
            accentA = coral;
            accentB = Color.rgb(251, 113, 133);
        } else {
            accentA = slate;
            accentB = dark ? Color.rgb(94, 108, 136) : Color.rgb(180, 192, 210);
        }

        double tau = phase * Math.PI * 2.0;
        float pulse = (float) (0.5 + 0.5 * Math.sin(tau));
        float floatAmp = (mode == CONNECTED ? 3.2f : (mode == CONNECTING ? 2.2f : 1.0f)) * d;
        float floatLeft = (float) Math.sin(tau) * floatAmp;
        float floatRight = (float) Math.sin(tau + Math.PI * 0.78) * floatAmp;

        float startX = leftX + phoneW * 0.56f;
        float endX = rightX - phoneW * 0.56f;
        float midX = (startX + endX) * 0.5f;

        // 1. Ambient floating light particles across the stage
        if (mode == CONNECTED || mode == CONNECTING) {
            paint.setStyle(Paint.Style.FILL);
            for (int i = 0; i < 8; i++) {
                float p = (phase * 0.45f + i * 0.125f) % 1f;
                float px = startX - 10 * d + (endX - startX + 20 * d) * p;
                float py = cy + (float) Math.sin(tau + i * 1.4) * (h * 0.28f);
                float pr = (0.9f + 1.0f * (float) Math.sin(p * Math.PI)) * d;
                paint.setColor(i % 2 == 0 ? accentA : accentB);
                paint.setAlpha((int) ((dark ? 110 : 80) * Math.sin(p * Math.PI)));
                canvas.drawCircle(px, py, pr, paint);
            }
            paint.setAlpha(255);
        }

        // 2. Soft ambient glow auras behind Android and iPhone
        int auraAlpha = mode == CONNECTED ? (dark ? 66 : 42)
                : mode == CONNECTING ? (dark ? 52 : 34)
                : mode == BLUETOOTH_OFF ? (dark ? 48 : 30) : (dark ? 26 : 18);
        drawRadialGlow(canvas, leftX, cy + floatLeft, phoneH * (0.76f + 0.08f * pulse), accentA, auraAlpha);
        drawRadialGlow(canvas, rightX, cy + floatRight, phoneH * (0.76f + 0.08f * (1f - pulse)), accentB, auraAlpha);

        // 3. Transport-specific & Disconnection-specific animated link layer
        if (mode == CONNECTED) {
            if (effectiveTransport == TRANSPORT_REMOTE) {
                drawRemoteCloudLink(canvas, startX, endX, midX, cy, d, blue, violet, sky);
            } else if (effectiveTransport == TRANSPORT_DUAL) {
                drawDualLink(canvas, startX, endX, midX, cy, d, emerald, cyan, blue, violet);
            } else if (effectiveTransport == TRANSPORT_WIFI) {
                drawWifiLink(canvas, startX, endX, midX, cy, d, cyan, emerald);
            } else {
                drawBluetoothWaveLink(canvas, startX, endX, midX, cy, d, emerald, cyan);
            }
        } else if (mode == CONNECTING) {
            drawConnectingRadarLink(canvas, leftX, rightX, startX, endX, midX, cy, phoneW, d, accentA, accentB);
        } else if (mode == BLUETOOTH_OFF) {
            drawBluetoothOffLink(canvas, startX, endX, midX, cy, d, coral, pulse);
        } else {
            drawOfflineBrokenLink(canvas, startX, endX, midX, cy, d, slate, coral, pulse);
        }

        // 4. Sculpted Flagship Smartphones (Android on left, iPhone on right)
        drawFlagshipPhone(canvas, leftX, cy + floatLeft, phoneW, phoneH, true, accentA, accentB, d, pulse);
        drawFlagshipPhone(canvas, rightX, cy + floatRight, phoneW, phoneH, false, accentB, accentA, d, 1f - pulse);

        // 5. Center Glass Emblem Orb (distinct symbol per transport/state)
        drawCenterHub(canvas, midX, cy, d, mode, effectiveTransport, accentA, accentB, pulse);

        // 6. Clean modern localized device labels underneath each phone
        boolean fa = AppLocalization.isPersian();
        drawDeviceCaption(canvas, fa ? "اندروید" : "Android", leftX, h - 10 * d, accentA, mode == CONNECTED, d, fa);
        drawDeviceCaption(canvas, fa ? "آیفون" : "iPhone", rightX, h - 10 * d, accentB, mode == CONNECTED, d, fa);
    }

    private void drawBluetoothWaveLink(Canvas canvas, float startX, float endX, float midX, float cy,
                                       float d, int emerald, int cyan) {
        int steps = 36;
        float span = endX - startX;
        float amp1 = 10.5f * d;
        float amp2 = 8.0f * d;
        double tau = phase * Math.PI * 2.0;

        wavePath1.reset();
        wavePath2.reset();
        for (int i = 0; i <= steps; i++) {
            float f = (float) i / steps;
            float x = startX + span * f;
            float env = (float) Math.sin(f * Math.PI);
            float y1 = cy + (float) Math.sin(f * Math.PI * 3.0 - tau * 2.0) * amp1 * env;
            float y2 = cy + (float) Math.sin(f * Math.PI * 3.0 + tau * 2.0 + Math.PI) * amp2 * env;
            if (i == 0) {
                wavePath1.moveTo(x, y1);
                wavePath2.moveTo(x, y2);
            } else {
                wavePath1.lineTo(x, y1);
                wavePath2.lineTo(x, y2);
            }
        }

        // Soft glow under-stroke
        pathPaint.setStyle(Paint.Style.STROKE);
        pathPaint.setStrokeCap(Paint.Cap.ROUND);
        pathPaint.setPathEffect(null);
        pathPaint.setShader(new LinearGradient(startX, cy, endX, cy, emerald, cyan, Shader.TileMode.CLAMP));
        pathPaint.setStrokeWidth(5.5f * d);
        pathPaint.setAlpha(dark ? 44 : 32);
        canvas.drawPath(wavePath1, pathPaint);

        // Primary crisp sine waves
        pathPaint.setStrokeWidth(2.2f * d);
        pathPaint.setAlpha(dark ? 225 : 200);
        canvas.drawPath(wavePath1, pathPaint);

        pathPaint.setStrokeWidth(1.6f * d);
        pathPaint.setAlpha(dark ? 150 : 125);
        canvas.drawPath(wavePath2, pathPaint);
        pathPaint.setShader(null);
        pathPaint.setAlpha(255);

        // 4 glowing energy packets surfing along both waves
        for (int i = 0; i < 4; i++) {
            float t1 = (phase + i * 0.25f) % 1f;
            float x1 = startX + span * t1;
            float env1 = (float) Math.sin(t1 * Math.PI);
            float y1 = cy + (float) Math.sin(t1 * Math.PI * 3.0 - tau * 2.0) * amp1 * env1;
            drawGlowDot(canvas, x1, y1, emerald, 2.7f * d, d);

            float t2 = 1f - ((phase + i * 0.25f + 0.125f) % 1f);
            float x2 = startX + span * t2;
            float env2 = (float) Math.sin(t2 * Math.PI);
            float y2 = cy + (float) Math.sin(t2 * Math.PI * 3.0 + tau * 2.0 + Math.PI) * amp2 * env2;
            drawGlowDot(canvas, x2, y2, cyan, 2.3f * d, d);
        }
    }

    private void drawRemoteCloudLink(Canvas canvas, float startX, float endX, float midX, float cy,
                                     float d, int blue, int violet, int sky) {
        float lift = 22 * d;
        wavePath1.reset();
        wavePath1.moveTo(startX, cy + 4 * d);
        wavePath1.quadTo(midX, cy - lift, endX, cy + 4 * d);

        wavePath2.reset();
        wavePath2.moveTo(endX, cy + 8 * d);
        wavePath2.quadTo(midX, cy + lift * 0.85f, startX, cy + 8 * d);

        pathPaint.setStyle(Paint.Style.STROKE);
        pathPaint.setStrokeCap(Paint.Cap.ROUND);
        pathPaint.setPathEffect(null);
        pathPaint.setShader(new LinearGradient(startX, cy, endX, cy, blue, violet, Shader.TileMode.CLAMP));

        pathPaint.setStrokeWidth(6.0f * d);
        pathPaint.setAlpha(dark ? 45 : 30);
        canvas.drawPath(wavePath1, pathPaint);

        pathPaint.setStrokeWidth(2.3f * d);
        pathPaint.setAlpha(dark ? 220 : 195);
        canvas.drawPath(wavePath1, pathPaint);

        pathPaint.setStrokeWidth(1.6f * d);
        pathPaint.setAlpha(dark ? 130 : 105);
        canvas.drawPath(wavePath2, pathPaint);
        pathPaint.setShader(null);
        pathPaint.setAlpha(255);

        // Orbiting satellite ring around the center cloud hub
        canvas.save();
        canvas.rotate(-18f, midX, cy);
        pathPaint.setStyle(Paint.Style.STROKE);
        pathPaint.setStrokeWidth(1.3f * d);
        pathPaint.setColor(sky);
        pathPaint.setAlpha(dark ? 130 : 105);
        tempRect.set(midX - 27 * d, cy - 11 * d, midX + 27 * d, cy + 11 * d);
        canvas.drawOval(tempRect, pathPaint);
        double orbA = phase * Math.PI * 2.0;
        float ox = midX + (float) Math.cos(orbA) * 27 * d;
        float oy = cy + (float) Math.sin(orbA) * 11 * d;
        drawGlowDot(canvas, ox, oy, sky, 2.5f * d, d);
        canvas.restore();

        // Comet-tailed photon packets traveling through the cloud relay
        for (int i = 0; i < 3; i++) {
            float t = (phase + i / 3f) % 1f;
            drawQuadComet(canvas, startX, cy + 4 * d, midX, cy - lift, endX, cy + 4 * d, t, sky, d);
            drawQuadComet(canvas, endX, cy + 8 * d, midX, cy + lift * 0.85f, startX, cy + 8 * d, (t + 0.5f) % 1f, violet, d);
        }
    }

    private void drawDualLink(Canvas canvas, float startX, float endX, float midX, float cy,
                              float d, int emerald, int cyan, int blue, int violet) {
        // Upper optical arc: Remote Server (Blue -> Violet)
        float upperLift = 24 * d;
        wavePath1.reset();
        wavePath1.moveTo(startX, cy - 5 * d);
        wavePath1.quadTo(midX, cy - upperLift, endX, cy - 5 * d);

        // Lower harmonic wave: Bluetooth VoBLE (Emerald -> Cyan)
        float lowerDrop = 22 * d;
        wavePath2.reset();
        wavePath2.moveTo(endX, cy + 5 * d);
        wavePath2.quadTo(midX, cy + lowerDrop, startX, cy + 5 * d);

        pathPaint.setStyle(Paint.Style.STROKE);
        pathPaint.setStrokeCap(Paint.Cap.ROUND);
        pathPaint.setPathEffect(null);

        pathPaint.setShader(new LinearGradient(startX, cy, endX, cy, blue, violet, Shader.TileMode.CLAMP));
        pathPaint.setStrokeWidth(2.3f * d);
        pathPaint.setAlpha(dark ? 225 : 195);
        canvas.drawPath(wavePath1, pathPaint);

        pathPaint.setShader(new LinearGradient(startX, cy, endX, cy, emerald, cyan, Shader.TileMode.CLAMP));
        pathPaint.setStrokeWidth(2.3f * d);
        pathPaint.setAlpha(dark ? 225 : 195);
        canvas.drawPath(wavePath2, pathPaint);
        pathPaint.setShader(null);
        pathPaint.setAlpha(255);

        for (int i = 0; i < 3; i++) {
            float t = (phase + i / 3f) % 1f;
            drawQuadComet(canvas, startX, cy - 5 * d, midX, cy - upperLift, endX, cy - 5 * d, t, blue, d);
            drawQuadComet(canvas, endX, cy + 5 * d, midX, cy + lowerDrop, startX, cy + 5 * d, t, emerald, d);
        }
    }

    private void drawWifiLink(Canvas canvas, float startX, float endX, float midX, float cy,
                              float d, int cyan, int emerald) {
        // Sleek horizontal optical beam + radiating Wi-Fi wave pulses
        pathPaint.setStyle(Paint.Style.STROKE);
        pathPaint.setStrokeCap(Paint.Cap.ROUND);
        pathPaint.setPathEffect(null);
        pathPaint.setShader(new LinearGradient(startX, cy, endX, cy, cyan, emerald, Shader.TileMode.CLAMP));
        pathPaint.setStrokeWidth(2.2f * d);
        pathPaint.setAlpha(dark ? 190 : 165);
        canvas.drawLine(startX, cy, endX, cy, pathPaint);
        pathPaint.setShader(null);

        for (int i = 0; i < 3; i++) {
            float rp = (phase + i / 3f) % 1f;
            float r = (16 + rp * 26) * d;
            pathPaint.setColor(i % 2 == 0 ? cyan : emerald);
            pathPaint.setStrokeWidth(1.6f * d);
            pathPaint.setAlpha((int) ((1f - rp) * 155));
            tempRect.set(midX - r, cy - r, midX + r, cy + r);
            canvas.drawArc(tempRect, -40, 80, false, pathPaint);
            canvas.drawArc(tempRect, 140, 80, false, pathPaint);
        }
        pathPaint.setAlpha(255);

        float span = endX - startX;
        for (int i = 0; i < 3; i++) {
            float t = (phase + i / 3f) % 1f;
            drawGlowDot(canvas, startX + span * t, cy, cyan, 2.7f * d, d);
            drawGlowDot(canvas, endX - span * t, cy, emerald, 2.3f * d, d);
        }
    }

    private void drawConnectingRadarLink(Canvas canvas, float leftX, float rightX,
                                         float startX, float endX, float midX, float cy,
                                         float phoneW, float d, int accentA, int accentB) {
        pathPaint.setStyle(Paint.Style.STROKE);
        pathPaint.setPathEffect(null);
        for (int r = 0; r < 3; r++) {
            float rp = (phase + r / 3f) % 1f;
            float rad = phoneW * 0.48f + rp * 32 * d;
            pathPaint.setStrokeWidth(1.6f * d);
            pathPaint.setColor(accentA);
            pathPaint.setAlpha((int) ((1f - rp) * 165));
            canvas.drawCircle(leftX, cy, rad, pathPaint);
            pathPaint.setColor(accentB);
            pathPaint.setAlpha((int) ((1f - rp) * 165));
            canvas.drawCircle(rightX, cy, rad, pathPaint);
        }

        // Subtle dotted guidance track
        pathPaint.setStrokeWidth(1.6f * d);
        pathPaint.setStrokeCap(Paint.Cap.ROUND);
        pathPaint.setPathEffect(new DashPathEffect(new float[]{3 * d, 6 * d}, -phase * 27 * d));
        pathPaint.setShader(new LinearGradient(startX, cy, endX, cy, accentA, accentB, Shader.TileMode.CLAMP));
        pathPaint.setAlpha(dark ? 155 : 130);
        canvas.drawLine(startX, cy, endX, cy, pathPaint);
        pathPaint.setShader(null);
        pathPaint.setPathEffect(null);
        pathPaint.setAlpha(255);

        // Ping-pong scanner comet gliding smoothly between the two phones
        float pingPong = phase < 0.5f ? (phase * 2f) : (2f - phase * 2f);
        float eased = (float) (0.5 - 0.5 * Math.cos(pingPong * Math.PI));
        float cx = startX + (endX - startX) * eased;
        drawGlowDot(canvas, cx, cy, phase < 0.5f ? accentA : accentB, 3.4f * d, d);
    }

    private void drawBluetoothOffLink(Canvas canvas, float startX, float endX, float midX, float cy,
                                      float d, int coral, float pulse) {
        float gap = (24 + 2.5f * pulse) * d;
        pathPaint.setStyle(Paint.Style.STROKE);
        pathPaint.setStrokeWidth(2.0f * d);
        pathPaint.setStrokeCap(Paint.Cap.ROUND);
        pathPaint.setPathEffect(new DashPathEffect(new float[]{4 * d, 5 * d}, 0));
        pathPaint.setColor(coral);
        pathPaint.setAlpha((int) ((dark ? 140 : 120) + 45 * pulse));
        canvas.drawLine(startX, cy, midX - gap, cy, pathPaint);
        canvas.drawLine(midX + gap, cy, endX, cy, pathPaint);
        pathPaint.setPathEffect(null);
        pathPaint.setAlpha(255);

        // Soft pulsing warning ring around center
        pathPaint.setStrokeWidth(1.4f * d);
        pathPaint.setColor(coral);
        pathPaint.setAlpha((int) ((1f - pulse) * 120));
        canvas.drawCircle(midX, cy, (20 + pulse * 14) * d, pathPaint);
        pathPaint.setAlpha(255);
    }

    private void drawOfflineBrokenLink(Canvas canvas, float startX, float endX, float midX, float cy,
                                       float d, int slate, int coral, float pulse) {
        // Two sleek magnetic half-arcs reaching toward each other with a gentle breathing gap
        float gap = (24 + 4.5f * pulse) * d;
        pathPaint.setStyle(Paint.Style.STROKE);
        pathPaint.setStrokeWidth(2.0f * d);
        pathPaint.setStrokeCap(Paint.Cap.ROUND);
        pathPaint.setPathEffect(new DashPathEffect(new float[]{5 * d, 5 * d}, 0));
        pathPaint.setColor(slate);
        pathPaint.setAlpha(dark ? 150 : 130);
        canvas.drawLine(startX, cy, midX - gap, cy, pathPaint);
        canvas.drawLine(midX + gap, cy, endX, cy, pathPaint);
        pathPaint.setPathEffect(null);

        // Subtle glowing endpoints indicating standby magnetic poles
        paint.setStyle(Paint.Style.FILL);
        paint.setColor(slate);
        paint.setAlpha((int) (130 + 95 * (1f - pulse)));
        canvas.drawCircle(midX - gap, cy, 2.3f * d, paint);
        canvas.drawCircle(midX + gap, cy, 2.3f * d, paint);

        // Very subtle breathing outer standby ring
        pathPaint.setStrokeWidth(1.2f * d);
        pathPaint.setColor(slate);
        pathPaint.setAlpha((int) (35 + 45 * (1f - pulse)));
        canvas.drawCircle(midX, cy, (21 + pulse * 6) * d, pathPaint);
        pathPaint.setAlpha(255);
        paint.setAlpha(255);
    }

    private void drawCenterHub(Canvas canvas, float midX, float cy, float d,
                               int mode, int effectiveTransport, int accentA, int accentB, float pulse) {
        float badgeR = 17.5f * d;

        // Animated outer sonar ring when connected
        if (mode == CONNECTED) {
            pathPaint.setStyle(Paint.Style.STROKE);
            pathPaint.setPathEffect(null);
            pathPaint.setStrokeWidth(1.4f * d);
            for (int r = 0; r < 2; r++) {
                float rp = (phase + r * 0.5f) % 1f;
                pathPaint.setColor(r == 0 ? accentA : accentB);
                pathPaint.setAlpha((int) ((1f - rp) * 120));
                canvas.drawCircle(midX, cy, badgeR + (3 + rp * 18) * d, pathPaint);
            }
            pathPaint.setAlpha(255);
        }

        // Soft glowing halo
        drawRadialGlow(canvas, midX, cy, badgeR + (10 + 4 * pulse) * d, accentA,
                mode == CONNECTED ? (dark ? 88 : 58) : (dark ? 52 : 34));

        // Outer crisp glass ring border
        paint.setStyle(Paint.Style.FILL);
        paint.setColor(dark ? Color.rgb(16, 22, 34) : Color.WHITE);
        canvas.drawCircle(midX, cy, badgeR + 2.4f * d, paint);

        // Main gradient orb
        paint.setShader(new LinearGradient(
                midX - badgeR, cy - badgeR, midX + badgeR, cy + badgeR,
                accentA, accentB, Shader.TileMode.CLAMP));
        canvas.drawCircle(midX, cy, badgeR, paint);
        paint.setShader(null);

        // Top glossy highlight crescent
        paint.setShader(new LinearGradient(midX, cy - badgeR, midX, cy,
                Color.argb(90, 255, 255, 255), Color.TRANSPARENT, Shader.TileMode.CLAMP));
        canvas.drawCircle(midX, cy - 1.5f * d, badgeR * 0.84f, paint);
        paint.setShader(null);

        // Crisp vector emblem inside the hub
        pathPaint.setStyle(Paint.Style.STROKE);
        pathPaint.setPathEffect(null);
        pathPaint.setColor(Color.WHITE);
        pathPaint.setStrokeCap(Paint.Cap.ROUND);
        pathPaint.setStrokeJoin(Paint.Join.ROUND);

        if (mode == CONNECTED) {
            if (effectiveTransport == TRANSPORT_REMOTE) {
                drawCloudGlyph(canvas, midX, cy + 0.5f * d, d);
            } else if (effectiveTransport == TRANSPORT_DUAL) {
                drawDualLinkGlyph(canvas, midX, cy, d);
            } else if (effectiveTransport == TRANSPORT_WIFI) {
                drawWifiGlyph(canvas, midX, cy + 2.5f * d, d);
            } else {
                drawBluetoothGlyph(canvas, midX, cy, d, false);
            }
        } else if (mode == CONNECTING) {
            // Rotating futuristic arc + center glyph
            pathPaint.setStrokeWidth(2.2f * d);
            float sr = 9.5f * d;
            tempRect.set(midX - sr, cy - sr, midX + sr, cy + sr);
            canvas.drawArc(tempRect, phase * 360f, 120f, false, pathPaint);
            canvas.drawArc(tempRect, phase * 360f + 180f, 95f, false, pathPaint);
            paint.setStyle(Paint.Style.FILL);
            paint.setColor(Color.WHITE);
            canvas.drawCircle(midX, cy, (2.2f + 1.0f * pulse) * d, paint);
        } else if (mode == BLUETOOTH_OFF) {
            drawBluetoothGlyph(canvas, midX, cy, d, true);
        } else {
            drawBrokenLinkGlyph(canvas, midX, cy, d);
        }
    }

    private void drawBluetoothGlyph(Canvas canvas, float cx, float cy, float d, boolean slashed) {
        auxPath.reset();
        float r = 6.8f * d;
        auxPath.moveTo(cx - r * 0.52f, cy - r * 0.45f);
        auxPath.lineTo(cx + r * 0.56f, cy + r * 0.48f);
        auxPath.lineTo(cx, cy + r);
        auxPath.lineTo(cx, cy - r);
        auxPath.lineTo(cx + r * 0.56f, cy - r * 0.48f);
        auxPath.lineTo(cx - r * 0.52f, cy + r * 0.45f);
        pathPaint.setStrokeWidth(2.0f * d);
        canvas.drawPath(auxPath, pathPaint);
        if (slashed) {
            pathPaint.setStrokeWidth(2.2f * d);
            canvas.drawLine(cx - 7.5f * d, cy - 7.5f * d, cx + 7.5f * d, cy + 7.5f * d, pathPaint);
        }
    }

    private void drawCloudGlyph(Canvas canvas, float cx, float cy, float d) {
        auxPath.reset();
        auxPath.moveTo(cx - 5.5f * d, cy + 4.0f * d);
        auxPath.lineTo(cx + 5.8f * d, cy + 4.0f * d);
        auxPath.cubicTo(cx + 9.2f * d, cy + 4.0f * d, cx + 9.5f * d, cy - 1.2f * d, cx + 5.8f * d, cy - 1.6f * d);
        auxPath.cubicTo(cx + 5.5f * d, cy - 6.6f * d, cx - 1.8f * d, cy - 7.2f * d, cx - 3.2f * d, cy - 2.4f * d);
        auxPath.cubicTo(cx - 8.2f * d, cy - 2.6f * d, cx - 9.0f * d, cy + 4.0f * d, cx - 5.5f * d, cy + 4.0f * d);
        auxPath.close();
        pathPaint.setStrokeWidth(2.0f * d);
        canvas.drawPath(auxPath, pathPaint);
    }

    private void drawDualLinkGlyph(Canvas canvas, float cx, float cy, float d) {
        canvas.save();
        canvas.rotate(-40f, cx, cy);
        pathPaint.setStrokeWidth(2.1f * d);
        tempRect.set(cx - 8.2f * d, cy - 3.4f * d, cx + 1.0f * d, cy + 3.4f * d);
        canvas.drawRoundRect(tempRect, 3.4f * d, 3.4f * d, pathPaint);
        tempRect.set(cx - 1.0f * d, cy - 3.4f * d, cx + 8.2f * d, cy + 3.4f * d);
        canvas.drawRoundRect(tempRect, 3.4f * d, 3.4f * d, pathPaint);
        canvas.restore();
    }

    private void drawWifiGlyph(Canvas canvas, float cx, float cy, float d) {
        pathPaint.setStrokeWidth(2.0f * d);
        float[] radii = {4.2f * d, 7.6f * d, 11.0f * d};
        for (float r : radii) {
            tempRect.set(cx - r, cy - r, cx + r, cy + r);
            canvas.drawArc(tempRect, -135f, 90f, false, pathPaint);
        }
        paint.setStyle(Paint.Style.FILL);
        paint.setColor(Color.WHITE);
        canvas.drawCircle(cx, cy + 1.2f * d, 1.6f * d, paint);
    }

    private void drawBrokenLinkGlyph(Canvas canvas, float cx, float cy, float d) {
        canvas.save();
        canvas.rotate(-38f, cx, cy);
        pathPaint.setStrokeWidth(2.0f * d);
        // Left separated half-link
        tempRect.set(cx - 8.8f * d, cy - 3.2f * d, cx - 1.8f * d, cy + 3.2f * d);
        canvas.drawArc(tempRect, 90f, 180f, false, pathPaint);
        canvas.drawLine(cx - 5.3f * d, cy - 3.2f * d, cx - 2.6f * d, cy - 3.2f * d, pathPaint);
        canvas.drawLine(cx - 5.3f * d, cy + 3.2f * d, cx - 2.6f * d, cy + 3.2f * d, pathPaint);
        // Right separated half-link
        tempRect.set(cx + 1.8f * d, cy - 3.2f * d, cx + 8.8f * d, cy + 3.2f * d);
        canvas.drawArc(tempRect, -90f, 180f, false, pathPaint);
        canvas.drawLine(cx + 2.6f * d, cy - 3.2f * d, cx + 5.3f * d, cy - 3.2f * d, pathPaint);
        canvas.drawLine(cx + 2.6f * d, cy + 3.2f * d, cx + 5.3f * d, cy + 3.2f * d, pathPaint);
        canvas.restore();
        // Tiny separation spark ticks
        pathPaint.setStrokeWidth(1.5f * d);
        canvas.drawLine(cx - 3.6f * d, cy - 5.8f * d, cx - 2.0f * d, cy - 3.8f * d, pathPaint);
        canvas.drawLine(cx + 2.0f * d, cy + 3.8f * d, cx + 3.6f * d, cy + 5.8f * d, pathPaint);
    }

    private void drawFlagshipPhone(Canvas canvas, float cx, float cy, float pw, float ph,
                                   boolean isAndroid, int primaryAccent, int secondaryAccent,
                                   float d, float pulse) {
        RectF body = new RectF(cx - pw / 2f, cy - ph / 2f, cx + pw / 2f, cy + ph / 2f);
        float cornerR = pw * 0.25f;

        // Ground floating shadow beneath phone
        paint.setStyle(Paint.Style.FILL);
        paint.setShader(new RadialGradient(cx, body.bottom + 5 * d, pw * 0.62f,
                Color.argb(dark ? 110 : 48, 0, 0, 0), Color.TRANSPARENT, Shader.TileMode.CLAMP));
        tempRect.set(cx - pw * 0.56f, body.bottom + 1.5f * d, cx + pw * 0.56f, body.bottom + 8.5f * d);
        canvas.drawOval(tempRect, paint);
        paint.setShader(null);

        // Titanium metallic chassis
        paint.setShader(new LinearGradient(body.left, body.top, body.right, body.bottom,
                dark ? Color.rgb(74, 86, 108) : Color.rgb(235, 240, 248),
                dark ? Color.rgb(28, 36, 52) : Color.rgb(196, 207, 224),
                Shader.TileMode.CLAMP));
        canvas.drawRoundRect(body, cornerR, cornerR, paint);
        paint.setShader(null);

        // Recessed OLED glass display
        float bezel = 2.6f * d;
        RectF screen = new RectF(body.left + bezel, body.top + bezel, body.right - bezel, body.bottom - bezel);
        float screenR = cornerR * 0.78f;
        paint.setShader(new LinearGradient(screen.left, screen.top, screen.right, screen.bottom,
                dark ? Color.rgb(10, 14, 24) : Color.rgb(250, 252, 255),
                Color.argb(dark ? 95 : 52, Color.red(primaryAccent), Color.green(primaryAccent), Color.blue(primaryAccent)),
                Shader.TileMode.CLAMP));
        canvas.drawRoundRect(screen, screenR, screenR, paint);
        paint.setShader(null);

        // Diagonal specular glass sheen on screen
        int save = canvas.save();
        auxPath.reset();
        auxPath.addRoundRect(screen, screenR, screenR, Path.Direction.CW);
        canvas.clipPath(auxPath);
        paint.setShader(new LinearGradient(screen.left, screen.top, screen.right * 0.85f, screen.top + ph * 0.45f,
                dark ? Color.argb(30, 255, 255, 255) : Color.argb(135, 255, 255, 255),
                Color.TRANSPARENT, Shader.TileMode.CLAMP));
        canvas.drawRect(screen.left, screen.top, screen.right, screen.top + ph * 0.45f, paint);
        paint.setShader(null);

        // Live OLED Screen UI content
        if (mode == CONNECTED) {
            // Smooth oscillating mini-waveform bars inside screen
            float bw = 2.6f * d, bgap = 2.1f * d;
            float totalW = 4 * bw + 3 * bgap;
            float bx0 = cx - totalW / 2f;
            for (int b = 0; b < 4; b++) {
                float wave = 0.25f + 0.75f * (float) (0.5 + 0.5 * Math.sin(
                        phase * Math.PI * 4.0 + b * 1.15 + (isAndroid ? 0f : 1.5f)));
                float bh = (5.0f + 13.0f * wave) * d;
                paint.setColor(b % 2 == 0 ? primaryAccent : secondaryAccent);
                paint.setAlpha(dark ? 235 : 210);
                tempRect.set(bx0 + b * (bw + bgap), cy + 1.5f * d - bh / 2f,
                        bx0 + b * (bw + bgap) + bw, cy + 1.5f * d + bh / 2f);
                canvas.drawRoundRect(tempRect, bw / 2f, bw / 2f, paint);
            }
            paint.setAlpha(255);
        } else if (mode == CONNECTING) {
            // Vertical laser scan shimmer sweeping down screen
            float scanY = screen.top + 10 * d + (screen.height() - 18 * d) * phase;
            paint.setShader(new LinearGradient(cx, scanY - 8 * d, cx, scanY + 8 * d,
                    new int[]{Color.TRANSPARENT, Color.argb(145, Color.red(primaryAccent), Color.green(primaryAccent), Color.blue(primaryAccent)), Color.TRANSPARENT},
                    new float[]{0f, 0.5f, 1f}, Shader.TileMode.CLAMP));
            canvas.drawRect(screen.left, scanY - 8 * d, screen.right, scanY + 8 * d, paint);
            paint.setShader(null);
        } else {
            // Minimal dimmed standby lock cards
            paint.setColor(primaryAccent);
            paint.setAlpha(dark ? 90 : 75);
            tempRect.set(cx - pw * 0.23f, cy - 5 * d, cx + pw * 0.23f, cy - 1 * d);
            canvas.drawRoundRect(tempRect, 2 * d, 2 * d, paint);
            paint.setAlpha(dark ? 55 : 48);
            tempRect.set(cx - pw * 0.15f, cy + 3 * d, cx + pw * 0.15f, cy + 7 * d);
            canvas.drawRoundRect(tempRect, 2 * d, 2 * d, paint);
            paint.setAlpha(255);
        }
        canvas.restoreToCount(save);

        // Crisp luminous accent outline around chassis
        pathPaint.setStyle(Paint.Style.STROKE);
        pathPaint.setPathEffect(null);
        pathPaint.setStrokeWidth(1.45f * d);
        pathPaint.setShader(new LinearGradient(body.left, body.top, body.right, body.bottom,
                Color.argb(dark ? 215 : 195, Color.red(primaryAccent), Color.green(primaryAccent), Color.blue(primaryAccent)),
                Color.argb(dark ? 110 : 120, Color.red(secondaryAccent), Color.green(secondaryAccent), Color.blue(secondaryAccent)),
                Shader.TileMode.CLAMP));
        canvas.drawRoundRect(body, cornerR, cornerR, pathPaint);
        pathPaint.setShader(null);

        // Top bezel signature: punch-hole for Android, Dynamic Island (with active glow!) for iPhone
        paint.setStyle(Paint.Style.FILL);
        if (isAndroid) {
            paint.setColor(dark ? Color.rgb(148, 163, 184) : Color.rgb(71, 85, 105));
            canvas.drawCircle(cx, screen.top + 5.2f * d, 1.9f * d, paint);
        } else {
            tempRect.set(cx - pw * 0.21f, screen.top + 3.2f * d, cx + pw * 0.21f, screen.top + 7.2f * d);
            paint.setColor(Color.rgb(12, 16, 26));
            canvas.drawRoundRect(tempRect, 2.2f * d, 2.2f * d, paint);
            if (mode == CONNECTED || mode == CONNECTING) {
                paint.setColor(primaryAccent);
                paint.setAlpha((int) (160 + 95 * pulse));
                canvas.drawCircle(tempRect.right - 2.6f * d, tempRect.centerY(), 1.2f * d, paint);
                paint.setAlpha(255);
            }
        }

        // Bottom gesture home bar
        paint.setColor(dark ? Color.argb(125, 255, 255, 255) : Color.argb(85, 15, 23, 42));
        tempRect.set(cx - pw * 0.17f, screen.bottom - 4.4f * d, cx + pw * 0.17f, screen.bottom - 2.5f * d);
        canvas.drawRoundRect(tempRect, 1.2f * d, 1.2f * d, paint);
        paint.setAlpha(255);
    }

    private void drawDeviceCaption(Canvas canvas, String label, float cx, float baselineY,
                                   int accent, boolean active, float d, boolean fa) {
        textPaint.setStyle(Paint.Style.FILL);
        textPaint.setTextSize((fa ? 11.8f : 11.2f) * d);
        textPaint.setTypeface((fa && persianBold != null) ? persianBold : Typeface.create(Typeface.DEFAULT, Typeface.BOLD));
        textPaint.setTextAlign(Paint.Align.CENTER);
        textPaint.setColor(dark ? Color.rgb(226, 232, 240) : Color.rgb(51, 65, 85));
        float textCenterX = cx + (active ? (fa ? -3.5f * d : 3.5f * d) : 0f);
        canvas.drawText(label, textCenterX, baselineY, textPaint);
        if (active) {
            float tw = textPaint.measureText(label);
            float dotX = fa ? (textCenterX + tw / 2f + 5.5f * d) : (textCenterX - tw / 2f - 5.5f * d);
            paint.setStyle(Paint.Style.FILL);
            paint.setColor(accent);
            canvas.drawCircle(dotX, baselineY - 3.6f * d, 2.4f * d, paint);
        }
    }

    private void drawRadialGlow(Canvas canvas, float cx, float cy, float radius, int color, int maxAlpha) {
        glowPaint.setStyle(Paint.Style.FILL);
        glowPaint.setShader(new RadialGradient(cx, cy, Math.max(1f, radius),
                Color.argb(maxAlpha, Color.red(color), Color.green(color), Color.blue(color)),
                Color.TRANSPARENT, Shader.TileMode.CLAMP));
        canvas.drawCircle(cx, cy, radius, glowPaint);
        glowPaint.setShader(null);
    }

    private void drawGlowDot(Canvas canvas, float x, float y, int color, float coreR, float d) {
        paint.setStyle(Paint.Style.FILL);
        paint.setColor(color);
        paint.setAlpha(72);
        canvas.drawCircle(x, y, coreR * 2.2f, paint);
        paint.setAlpha(255);
        canvas.drawCircle(x, y, coreR, paint);
        paint.setColor(Color.WHITE);
        paint.setAlpha(185);
        canvas.drawCircle(x, y, coreR * 0.45f, paint);
        paint.setAlpha(255);
    }

    private void drawQuadComet(Canvas canvas, float x0, float y0, float cx, float cy, float x1, float y1,
                               float t, int color, float d) {
        for (int tail = 3; tail >= 1; tail--) {
            float tt = t - tail * 0.032f;
            if (tt < 0f) continue;
            float inv = 1f - tt;
            float px = inv * inv * x0 + 2 * inv * tt * cx + tt * tt * x1;
            float py = inv * inv * y0 + 2 * inv * tt * cy + tt * tt * y1;
            paint.setStyle(Paint.Style.FILL);
            paint.setColor(color);
            paint.setAlpha((4 - tail) * 42);
            canvas.drawCircle(px, py, (2.4f - tail * 0.4f) * d, paint);
        }
        float inv = 1f - t;
        float px = inv * inv * x0 + 2 * inv * t * cx + t * t * x1;
        float py = inv * inv * y0 + 2 * inv * t * cy + t * t * y1;
        drawGlowDot(canvas, px, py, color, 2.7f * d, d);
    }
}
