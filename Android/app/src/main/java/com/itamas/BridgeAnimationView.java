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

/** Modern animated dual-phone bridge view with distinct Connected, Connecting, and Offline states. */
public final class BridgeAnimationView extends View {
    public static final int OFFLINE = 0, CONNECTING = 1, CONNECTED = 2, BLUETOOTH_OFF = 3;
    private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint glowPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint pathPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Path topArc = new Path();
    private final Path bottomArc = new Path();
    private ValueAnimator animator;
    private float phase;
    private int mode = OFFLINE;
    private final boolean dark;

    public BridgeAnimationView(Context context, boolean dark) {
        super(context);
        this.dark = dark;
        setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
    }

    public void setMode(int next) {
        if (mode == next) return;
        mode = next;
        invalidate();
    }

    @Override protected void onAttachedToWindow() {
        super.onAttachedToWindow();
        if (animator != null) animator.cancel();
        animator = ValueAnimator.ofFloat(0f, 1f);
        animator.setDuration(2200);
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
        float leftX = w * 0.19f;
        float rightX = w * 0.81f;
        float phoneW = Math.min(40 * d, w * 0.165f);
        float phoneH = Math.min(68 * d, h * 0.56f);

        int emerald = Color.rgb(16, 185, 129);
        int skyBlue = Color.rgb(56, 189, 248);
        int indigo = Color.rgb(99, 102, 241);
        int amber = Color.rgb(245, 158, 11);
        int coral = Color.rgb(244, 63, 94);
        int muted = dark ? Color.rgb(120, 134, 162) : Color.rgb(148, 163, 184);

        int primaryColor = mode == CONNECTED ? emerald
                : mode == CONNECTING ? amber
                : mode == BLUETOOTH_OFF ? coral : muted;

        float pulse = (float) (0.5 + 0.5 * Math.sin(phase * Math.PI * 2.0));

        // 1. Ambient radial aura behind both phones
        drawPhoneAura(canvas, leftX, cy, phoneH * (0.68f + 0.08f * pulse),
                mode == CONNECTED ? emerald : (mode == CONNECTING ? amber : coral),
                mode == CONNECTED ? 48 : (mode == CONNECTING ? 42 : 24));
        drawPhoneAura(canvas, rightX, cy, phoneH * (0.68f + 0.08f * (1f - pulse)),
                mode == CONNECTED ? skyBlue : (mode == CONNECTING ? indigo : muted),
                mode == CONNECTED ? 48 : (mode == CONNECTING ? 42 : 24));

        // 2. State-specific bridge & radar animations
        float startX = leftX + phoneW * 0.58f;
        float endX = rightX - phoneW * 0.58f;
        float midX = (startX + endX) * 0.5f;

        if (mode == CONNECTED) {
            // Dual curved Bezier data streams with glowing particles
            float arcLift = 16 * d;
            topArc.reset();
            topArc.moveTo(startX, cy - 4 * d);
            topArc.quadTo(midX, cy - arcLift, endX, cy - 4 * d);

            bottomArc.reset();
            bottomArc.moveTo(endX, cy + 4 * d);
            bottomArc.quadTo(midX, cy + arcLift, startX, cy + 4 * d);

            pathPaint.setStyle(Paint.Style.STROKE);
            pathPaint.setStrokeCap(Paint.Cap.ROUND);
            pathPaint.setPathEffect(null);
            pathPaint.setStrokeWidth(2.2f * d);
            pathPaint.setShader(new LinearGradient(startX, cy, endX, cy, emerald, skyBlue, Shader.TileMode.CLAMP));
            pathPaint.setAlpha(dark ? 155 : 135);
            canvas.drawPath(topArc, pathPaint);
            canvas.drawPath(bottomArc, pathPaint);
            pathPaint.setShader(null);

            // Flowing particles on top (Android -> iPhone) and bottom (iPhone -> Android)
            for (int i = 0; i < 3; i++) {
                float t = (phase + i / 3f) % 1f;
                drawQuadParticle(canvas, startX, cy - 4 * d, midX, cy - arcLift, endX, cy - 4 * d, t, emerald, d);
                drawQuadParticle(canvas, endX, cy + 4 * d, midX, cy + arcLift, startX, cy + 4 * d, t, skyBlue, d);
            }
        } else if (mode == CONNECTING) {
            // Expanding radar pulses from both phones
            pathPaint.setStyle(Paint.Style.STROKE);
            pathPaint.setPathEffect(null);
            for (int r = 0; r < 2; r++) {
                float rp = (phase + r * 0.5f) % 1f;
                pathPaint.setStrokeWidth(1.6f * d);
                pathPaint.setColor(amber);
                pathPaint.setAlpha((int) ((1f - rp) * 165));
                canvas.drawCircle(leftX, cy, phoneW * 0.55f + rp * 26 * d, pathPaint);
                pathPaint.setColor(indigo);
                pathPaint.setAlpha((int) ((1f - rp) * 165));
                canvas.drawCircle(rightX, cy, phoneW * 0.55f + rp * 26 * d, pathPaint);
            }
            // Scanning dotted wave across the center
            int dots = 7;
            paint.setStyle(Paint.Style.FILL);
            for (int i = 0; i < dots; i++) {
                float frac = (float) i / (dots - 1);
                float dx = startX + (endX - startX) * frac;
                float dist = Math.abs(phase - frac);
                if (dist > 0.5f) dist = 1f - dist;
                float glow = Math.max(0f, 1f - dist * 3.5f);
                paint.setColor(i % 2 == 0 ? amber : indigo);
                paint.setAlpha((int) (65 + glow * 190));
                canvas.drawCircle(dx, cy, (2.2f + glow * 2.4f) * d, paint);
            }
        } else {
            // OFFLINE / BLUETOOTH_OFF: Dashed broken link with subtle breathing gap
            float gap = (15 + 3 * pulse) * d;
            pathPaint.setStyle(Paint.Style.STROKE);
            pathPaint.setStrokeWidth(2.0f * d);
            pathPaint.setStrokeCap(Paint.Cap.ROUND);
            pathPaint.setPathEffect(new DashPathEffect(new float[]{5 * d, 5 * d}, 0));
            pathPaint.setColor(mode == BLUETOOTH_OFF ? coral : muted);
            pathPaint.setAlpha(dark ? 140 : 120);
            canvas.drawLine(startX, cy, midX - gap, cy, pathPaint);
            canvas.drawLine(midX + gap, cy, endX, cy, pathPaint);
            pathPaint.setPathEffect(null);
        }

        // 3. Draw sleek modern Android phone (left) and iPhone (right)
        drawModernPhone(canvas, leftX, cy, phoneW, phoneH, true,
                mode == CONNECTED ? emerald : (mode == CONNECTING ? amber : muted), d);
        drawModernPhone(canvas, rightX, cy, phoneW, phoneH, false,
                mode == CONNECTED ? skyBlue : (mode == CONNECTING ? indigo : muted), d);

        // 4. Center floating status badge
        float badgeR = 15 * d;
        glowPaint.setStyle(Paint.Style.FILL);
        glowPaint.setColor(primaryColor);
        glowPaint.setAlpha(mode == CONNECTED ? (int) (35 + 30 * pulse) : 32);
        canvas.drawCircle(midX, cy, badgeR + (4 + 3 * pulse) * d, glowPaint);

        paint.setStyle(Paint.Style.FILL);
        paint.setColor(dark ? Color.rgb(20, 26, 38) : Color.WHITE);
        canvas.drawCircle(midX, cy, badgeR + 2 * d, paint);

        paint.setShader(new LinearGradient(midX - badgeR, cy - badgeR, midX + badgeR, cy + badgeR,
                primaryColor, mode == CONNECTED ? skyBlue : (mode == CONNECTING ? indigo : primaryColor),
                Shader.TileMode.CLAMP));
        canvas.drawCircle(midX, cy, badgeR, paint);
        paint.setShader(null);

        // Badge icon
        paint.setColor(Color.WHITE);
        paint.setStyle(Paint.Style.STROKE);
        paint.setStrokeCap(Paint.Cap.ROUND);
        paint.setStrokeJoin(Paint.Join.ROUND);
        paint.setStrokeWidth(2.5f * d);
        if (mode == CONNECTED) {
            canvas.drawLine(midX - 5.2f * d, cy + 0.2f * d, midX - 1.2f * d, cy + 4.2f * d, paint);
            canvas.drawLine(midX - 1.2f * d, cy + 4.2f * d, midX + 5.8f * d, cy - 4.0f * d, paint);
        } else if (mode == CONNECTING) {
            canvas.drawArc(new RectF(midX - 6.5f * d, cy - 6.5f * d, midX + 6.5f * d, cy + 6.5f * d),
                    phase * 360f, 250f, false, paint);
        } else {
            canvas.drawLine(midX - 4.5f * d, cy - 4.5f * d, midX + 4.5f * d, cy + 4.5f * d, paint);
            canvas.drawLine(midX + 4.5f * d, cy - 4.5f * d, midX - 4.5f * d, cy + 4.5f * d, paint);
        }

        // 5. Device captions
        paint.setStyle(Paint.Style.FILL);
        paint.setColor(dark ? Color.rgb(226, 232, 240) : Color.rgb(51, 65, 85));
        paint.setTextSize(11.5f * d);
        paint.setTypeface(Typeface.create(Typeface.DEFAULT, Typeface.BOLD));
        paint.setTextAlign(Paint.Align.CENTER);
        canvas.drawText("Android", leftX, h - 5 * d, paint);
        canvas.drawText("iPhone", rightX, h - 5 * d, paint);
    }

    private void drawPhoneAura(Canvas canvas, float cx, float cy, float radius, int color, int maxAlpha) {
        glowPaint.setStyle(Paint.Style.FILL);
        glowPaint.setShader(new RadialGradient(cx, cy, radius,
                Color.argb(maxAlpha, Color.red(color), Color.green(color), Color.blue(color)),
                Color.TRANSPARENT, Shader.TileMode.CLAMP));
        canvas.drawCircle(cx, cy, radius, glowPaint);
        glowPaint.setShader(null);
    }

    private void drawQuadParticle(Canvas canvas, float x0, float y0, float cx, float cy, float x1, float y1,
                                  float t, int color, float d) {
        float inv = 1f - t;
        float px = inv * inv * x0 + 2 * inv * t * cx + t * t * x1;
        float py = inv * inv * y0 + 2 * inv * t * cy + t * t * y1;
        paint.setStyle(Paint.Style.FILL);
        paint.setColor(color);
        paint.setAlpha(70);
        canvas.drawCircle(px, py, 6.2f * d, paint);
        paint.setAlpha(255);
        canvas.drawCircle(px, py, 2.8f * d, paint);
    }

    private void drawModernPhone(Canvas canvas, float cx, float cy, float pw, float ph,
                                 boolean isAndroid, int accent, float d) {
        RectF body = new RectF(cx - pw / 2f, cy - ph / 2f, cx + pw / 2f, cy + ph / 2f);
        float radius = pw * 0.24f;

        // Outer metallic frame
        paint.setStyle(Paint.Style.FILL);
        paint.setShader(new LinearGradient(body.left, body.top, body.right, body.bottom,
                dark ? Color.rgb(55, 65, 81) : Color.rgb(226, 232, 240),
                dark ? Color.rgb(30, 41, 59) : Color.rgb(203, 213, 225),
                Shader.TileMode.CLAMP));
        canvas.drawRoundRect(body, radius, radius, paint);
        paint.setShader(null);

        // Inner screen with subtle tinted gradient
        float inset = 2.4f * d;
        RectF screen = new RectF(body.left + inset, body.top + inset, body.right - inset, body.bottom - inset);
        paint.setShader(new LinearGradient(screen.left, screen.top, screen.right, screen.bottom,
                dark ? Color.rgb(15, 23, 42) : Color.rgb(248, 250, 252),
                Color.argb(dark ? 90 : 45, Color.red(accent), Color.green(accent), Color.blue(accent)),
                Shader.TileMode.CLAMP));
        canvas.drawRoundRect(screen, radius * 0.78f, radius * 0.78f, paint);
        paint.setShader(null);

        // Crisp accent outline
        paint.setStyle(Paint.Style.STROKE);
        paint.setStrokeWidth(1.5f * d);
        paint.setColor(accent);
        paint.setAlpha(dark ? 210 : 185);
        canvas.drawRoundRect(body, radius, radius, paint);
        paint.setAlpha(255);

        // Screen details: punch-hole for Android, Dynamic Island for iPhone
        paint.setStyle(Paint.Style.FILL);
        if (isAndroid) {
            paint.setColor(dark ? Color.rgb(148, 163, 184) : Color.rgb(71, 85, 105));
            canvas.drawCircle(cx, screen.top + 5.2f * d, 2.0f * d, paint);
        } else {
            paint.setColor(Color.rgb(15, 23, 42));
            canvas.drawRoundRect(new RectF(cx - pw * 0.19f, screen.top + 3.2f * d,
                    cx + pw * 0.19f, screen.top + 6.8f * d), 2f * d, 2f * d, paint);
        }

        // Subtle signal/content bars inside screen
        paint.setColor(accent);
        paint.setAlpha(dark ? 150 : 120);
        canvas.drawRoundRect(new RectF(cx - pw * 0.24f, cy - 4 * d, cx + pw * 0.24f, cy + 1 * d),
                2 * d, 2 * d, paint);
        paint.setAlpha(dark ? 90 : 70);
        canvas.drawRoundRect(new RectF(cx - pw * 0.16f, cy + 5 * d, cx + pw * 0.16f, cy + 9 * d),
                2 * d, 2 * d, paint);

        // Bottom home indicator
        paint.setColor(dark ? Color.argb(120, 255, 255, 255) : Color.argb(90, 15, 23, 42));
        canvas.drawRoundRect(new RectF(cx - pw * 0.18f, screen.bottom - 4.5f * d,
                cx + pw * 0.18f, screen.bottom - 2.5f * d), 1.5f * d, 1.5f * d, paint);
        paint.setAlpha(255);
    }
}
