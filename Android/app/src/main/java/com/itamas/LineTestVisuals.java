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
 * Aurora Glass animated illustrations, route option icons, reaction bursts, and
 * real-time dual-channel audio waveform graphs for LineTestActivity.
 */
final class LineTestVisuals {
    private LineTestVisuals() {}

    static final int STAGE_IDLE = 0;
    static final int STAGE_WAITING_DIAL = 1;
    static final int STAGE_WAITING_AUDIO = 2;
    static final int STAGE_SWITCHING = 3;
    static final int STAGE_TESTING = 4;
    static final int STAGE_VERIFY = 5;
    static final int STAGE_REACTION_PASS = 6;
    static final int STAGE_REACTION_FAIL = 7;
    static final int STAGE_DONE_SAVED = 8;
    static final int STAGE_ERROR = 9;

    static final int ICON_FRIEND = 100;
    static final int ICON_RESET = 101;
    static final int ICON_CONFIRM = 102;
    static final int ICON_SKIP_LEAK = 103;
    static final int ICON_STOP_SAVE = 104;
    static final int ICON_ROUTE_REDIRECT = 5;
    static final int ICON_ROUTE_AM_TX = 6;
    static final int ICON_ROUTE_SCREENING = 4;
    static final int ICON_ROUTE_AM_FULL = 8;
    static final int ICON_ROUTE_SCREEN_AM = 9;
    static final int ICON_ROUTE_TEL_RX = 10;
    static final int ICON_ROUTE_DIRECT = 11;
    static final int ICON_ROUTE_SAMSUNG = 7;

    static final int BADGE_IDLE = 0;
    static final int BADGE_ACTIVE = 1;
    static final int BADGE_PASS = 2;
    static final int BADGE_FAIL = 3;

    /**
     * Hero Aurora Glass animated stage showing iPhone <-> Audio Bridge <-> Contact
     * with live speech packets and distinct visual reactions for every test event.
     */
    static final class LineTestSceneView extends View {
        private final boolean dark;
        private final Paint fillPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint strokePaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint textPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final RectF rect = new RectF();
        private final Path path = new Path();
        private ValueAnimator animator;
        private float phase;
        private float reactionProgress = 1f;
        private long reactionStartMs;
        private int stage = STAGE_IDLE;
        private String centerBadge = "iTamas";
        private float smoothTx;
        private float smoothRx;
        private int targetTx;
        private int targetRx;

        LineTestSceneView(Context context, boolean dark, Typeface boldFont) {
            super(context);
            this.dark = dark;
            strokePaint.setStyle(Paint.Style.STROKE);
            strokePaint.setStrokeCap(Paint.Cap.ROUND);
            strokePaint.setStrokeJoin(Paint.Join.ROUND);
            textPaint.setTextAlign(Paint.Align.CENTER);
            if (boldFont != null) textPaint.setTypeface(boldFont);
        }

        void setStage(int nextStage, String badge) {
            boolean changed = stage != nextStage;
            stage = nextStage;
            if (badge != null) centerBadge = badge;
            if (changed && (nextStage == STAGE_REACTION_PASS || nextStage == STAGE_REACTION_FAIL
                    || nextStage == STAGE_DONE_SAVED || nextStage == STAGE_ERROR)) {
                reactionStartMs = android.os.SystemClock.uptimeMillis();
                reactionProgress = 0f;
            }
            invalidate();
        }

        void setLiveLevels(int tx, int rx) {
            targetTx = Math.max(0, Math.min(100, tx));
            targetRx = Math.max(0, Math.min(100, rx));
        }

        @Override protected void onAttachedToWindow() {
            super.onAttachedToWindow();
            if (!ValueAnimator.areAnimatorsEnabled()) return;
            if (animator != null) animator.cancel();
            animator = ValueAnimator.ofFloat(0f, 1f);
            animator.setDuration(3200);
            animator.setInterpolator(new LinearInterpolator());
            animator.setRepeatCount(ValueAnimator.INFINITE);
            animator.addUpdateListener(a -> {
                phase = (float) a.getAnimatedValue();
                smoothTx += (targetTx - smoothTx) * 0.25f;
                smoothRx += (targetRx - smoothRx) * 0.25f;
                if (reactionProgress < 1f) {
                    long dt = android.os.SystemClock.uptimeMillis() - reactionStartMs;
                    reactionProgress = Math.min(1f, dt / 900f);
                }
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
            if (w <= 0 || h <= 0) return;

            int primary = dark ? Color.rgb(57, 211, 156) : Color.rgb(16, 168, 120);
            int cyan = dark ? Color.rgb(78, 211, 231) : Color.rgb(0, 149, 178);
            int blue = dark ? Color.rgb(126, 174, 255) : Color.rgb(52, 130, 240);
            int violet = dark ? Color.rgb(167, 139, 250) : Color.rgb(124, 58, 237);
            int warn = dark ? Color.rgb(255, 194, 105) : Color.rgb(217, 119, 6);
            int danger = dark ? Color.rgb(255, 116, 139) : Color.rgb(225, 29, 72);
            int textClr = dark ? Color.rgb(239, 244, 255) : Color.rgb(24, 34, 58);

            int accentA = primary;
            int accentB = cyan;
            if (stage == STAGE_WAITING_DIAL || stage == STAGE_WAITING_AUDIO) {
                accentA = blue; accentB = cyan;
            } else if (stage == STAGE_SWITCHING) {
                accentA = violet; accentB = cyan;
            } else if (stage == STAGE_VERIFY) {
                accentA = violet; accentB = primary;
            } else if (stage == STAGE_REACTION_FAIL) {
                accentA = danger; accentB = warn;
            } else if (stage == STAGE_ERROR) {
                accentA = warn; accentB = danger;
            } else if (stage == STAGE_DONE_SAVED || stage == STAGE_REACTION_PASS) {
                accentA = primary; accentB = Color.rgb(52, 211, 153);
            }

            float cx = w * 0.5f;
            float cy = h * 0.48f;
            float leftX = w * 0.16f;
            float rightX = w * 0.84f;
            double ang = phase * Math.PI * 2.0;

            // Ambient glowing orbs behind stage
            drawGlow(canvas, cx + (float) Math.cos(ang) * 26 * d, cy - 10 * d, w * 0.34f, accentA, dark ? 44 : 26);
            drawGlow(canvas, cx - (float) Math.sin(ang) * 28 * d, cy + 12 * d, w * 0.30f, accentB, dark ? 38 : 24);

            // Subtle shake offset on fail / error reaction
            float shakeX = 0f;
            if ((stage == STAGE_REACTION_FAIL || stage == STAGE_ERROR) && reactionProgress < 0.7f) {
                float decay = 1f - (reactionProgress / 0.7f);
                shakeX = (float) Math.sin(reactionProgress * Math.PI * 8.0) * 7f * d * decay;
            }
            canvas.save();
            canvas.translate(shakeX, 0f);

            // Connection lanes (upper TX arc: iPhone -> Contact, lower RX arc: Contact -> iPhone)
            float laneSpan = rightX - leftX - 58 * d;
            float xStart = leftX + 29 * d;
            float xEnd = rightX - 29 * d;
            float topY = cy - 16 * d;
            float botY = cy + 16 * d;

            // Base dashed guide tracks
            strokePaint.setStrokeWidth(1.6f * d);
            strokePaint.setPathEffect(new DashPathEffect(new float[]{5 * d, 5 * d}, -phase * 40 * d));
            strokePaint.setColor(Color.argb(dark ? 70 : 65, Color.red(cyan), Color.green(cyan), Color.blue(cyan)));
            canvas.drawLine(xStart, topY, xEnd, topY, strokePaint);

            strokePaint.setPathEffect(new DashPathEffect(new float[]{5 * d, 5 * d}, phase * 40 * d));
            strokePaint.setColor(Color.argb(dark ? 70 : 65, Color.red(primary), Color.green(primary), Color.blue(primary)));
            canvas.drawLine(xStart, botY, xEnd, botY, strokePaint);
            strokePaint.setPathEffect(null);

            // Animated energy pulses along lanes
            float txEnergy = stage == STAGE_TESTING ? Math.max(0.28f, smoothTx / 100f)
                    : (stage == STAGE_WAITING_DIAL || stage == STAGE_WAITING_AUDIO || stage == STAGE_SWITCHING ? 0.45f : 0.2f);
            float rxEnergy = stage == STAGE_TESTING ? Math.max(0.28f, smoothRx / 100f)
                    : (stage == STAGE_WAITING_AUDIO || stage == STAGE_SWITCHING ? 0.45f : 0.2f);

            if (stage != STAGE_REACTION_FAIL && stage != STAGE_ERROR) {
                for (int k = 0; k < 3; k++) {
                    float t = (phase + k / 3f) % 1f;
                    float pxTx = xStart + t * laneSpan;
                    float alphaTx = (float) Math.sin(t * Math.PI) * txEnergy;
                    drawParticle(canvas, pxTx, topY, (3.2f + 2.8f * txEnergy) * d, cyan, alphaTx);

                    float pxRx = xEnd - t * laneSpan;
                    float alphaRx = (float) Math.sin(t * Math.PI) * rxEnergy;
                    drawParticle(canvas, pxRx, botY, (3.2f + 2.8f * rxEnergy) * d, primary, alphaRx);
                }
            }

            // Left Node: iPhone icon with live TX ripple
            drawPhoneNode(canvas, leftX, cy, d, true, cyan, textClr,
                    stage == STAGE_WAITING_DIAL ? 0.9f : (stage == STAGE_TESTING ? smoothTx / 100f : 0.25f));

            // Right Node: Contact icon with live RX ripple
            drawPhoneNode(canvas, rightX, cy, d, false, primary, textClr,
                    stage == STAGE_TESTING ? smoothRx / 100f : (stage == STAGE_WAITING_AUDIO ? 0.6f : 0.25f));

            // Center Hub: Morphs per stage & reaction
            float hubR = 30f * d;
            float pulse = (float) Math.sin(ang) * 2.4f * d;

            // Expanding reaction halo
            if (stage == STAGE_REACTION_PASS || stage == STAGE_DONE_SAVED || stage == STAGE_REACTION_FAIL || stage == STAGE_ERROR) {
                float rp = stage == STAGE_DONE_SAVED ? phase : reactionProgress;
                float ringR = hubR + rp * 34f * d;
                int ringAlpha = (int) ((1f - rp) * (dark ? 150 : 120));
                strokePaint.setStrokeWidth(2.4f * d);
                strokePaint.setColor(Color.argb(Math.max(0, ringAlpha), Color.red(accentA), Color.green(accentA), Color.blue(accentA)));
                canvas.drawCircle(cx, cy, ringR, strokePaint);
            } else {
                // Soft ambient outer ring
                strokePaint.setStrokeWidth(1.5f * d);
                strokePaint.setColor(Color.argb(dark ? 85 : 65, Color.red(accentA), Color.green(accentA), Color.blue(accentA)));
                canvas.drawCircle(cx, cy, hubR + 7f * d + pulse * 0.5f, strokePaint);
            }

            // Glass hub disc
            fillPaint.setStyle(Paint.Style.FILL);
            fillPaint.setShader(new LinearGradient(cx - hubR, cy - hubR, cx + hubR, cy + hubR,
                    dark ? Color.argb(235, 28, 39, 58) : Color.argb(245, 255, 255, 255),
                    dark ? Color.argb(235, 16, 23, 37) : Color.argb(245, 236, 245, 255),
                    Shader.TileMode.CLAMP));
            canvas.drawCircle(cx, cy, hubR, fillPaint);
            fillPaint.setShader(null);

            strokePaint.setStrokeWidth(2.2f * d);
            strokePaint.setColor(Color.argb(dark ? 210 : 185, Color.red(accentA), Color.green(accentA), Color.blue(accentA)));
            canvas.drawCircle(cx, cy, hubR, strokePaint);

            // Animated spinning arc for active/waiting/switching stages
            if (stage == STAGE_WAITING_DIAL || stage == STAGE_WAITING_AUDIO || stage == STAGE_SWITCHING || stage == STAGE_TESTING) {
                rect.set(cx - hubR - 4 * d, cy - hubR - 4 * d, cx + hubR + 4 * d, cy + hubR + 4 * d);
                strokePaint.setStrokeWidth(2.6f * d);
                strokePaint.setColor(accentB);
                float sweep = stage == STAGE_SWITCHING ? 140f : 90f;
                canvas.drawArc(rect, phase * 360f, sweep, false, strokePaint);
                if (stage == STAGE_SWITCHING) {
                    strokePaint.setColor(accentA);
                    canvas.drawArc(rect, phase * 360f + 180f, 110f, false, strokePaint);
                }
            }

            // Center glyph per stage
            drawCenterGlyph(canvas, cx, cy, d, accentA, accentB);

            // Celebratory floating sparkles for PASS & DONE_SAVED
            if (stage == STAGE_REACTION_PASS || stage == STAGE_DONE_SAVED) {
                for (int i = 0; i < 6; i++) {
                    double a = (i / 6.0) * Math.PI * 2.0 + ang * 0.7;
                    float dist = hubR + (14f + 12f * (float) Math.sin(ang + i)) * d;
                    float sx = cx + (float) Math.cos(a) * dist;
                    float sy = cy + (float) Math.sin(a) * dist * 0.75f;
                    int sc = (i % 2 == 0) ? primary : cyan;
                    drawSparkle(canvas, sx, sy, (3.2f + (i % 2) * 1.4f) * d, sc, 0.85f);
                }
            }

            // Labels underneath nodes
            textPaint.setTextSize(10.5f * d);
            textPaint.setColor(Color.argb(dark ? 205 : 190, Color.red(textClr), Color.green(textClr), Color.blue(textClr)));
            boolean fa = AppLocalization.isPersian();
            canvas.drawText(fa ? "آیفون" : "iPhone", leftX, cy + 38 * d, textPaint);
            canvas.drawText(fa ? "مخاطب" : "Contact", rightX, cy + 38 * d, textPaint);
            textPaint.setColor(accentA);
            textPaint.setTextSize(11f * d);
            canvas.drawText(centerBadge, cx, cy + 44 * d, textPaint);

            canvas.restore();
        }

        private void drawCenterGlyph(Canvas canvas, float cx, float cy, float d, int accentA, int accentB) {
            strokePaint.setStrokeWidth(2.8f * d);
            strokePaint.setColor(accentA);
            switch (stage) {
                case STAGE_REACTION_PASS, STAGE_DONE_SAVED -> {
                    path.reset();
                    path.moveTo(cx - 10 * d, cy + 1 * d);
                    path.lineTo(cx - 3 * d, cy + 8 * d);
                    path.lineTo(cx + 11 * d, cy - 8 * d);
                    canvas.drawPath(path, strokePaint);
                }
                case STAGE_REACTION_FAIL -> {
                    canvas.drawLine(cx - 8 * d, cy - 8 * d, cx + 8 * d, cy + 8 * d, strokePaint);
                    canvas.drawLine(cx + 8 * d, cy - 8 * d, cx - 8 * d, cy + 8 * d, strokePaint);
                }
                case STAGE_ERROR -> {
                    canvas.drawLine(cx, cy - 9 * d, cx, cy + 2 * d, strokePaint);
                    fillPaint.setStyle(Paint.Style.FILL);
                    fillPaint.setColor(accentA);
                    canvas.drawCircle(cx, cy + 8 * d, 2.2f * d, fillPaint);
                }
                case STAGE_VERIFY -> {
                    // Verification shield + check
                    path.reset();
                    path.moveTo(cx, cy - 12 * d);
                    path.lineTo(cx + 10 * d, cy - 7 * d);
                    path.lineTo(cx + 10 * d, cy + 2 * d);
                    path.quadTo(cx + 10 * d, cy + 10 * d, cx, cy + 13 * d);
                    path.quadTo(cx - 10 * d, cy + 10 * d, cx - 10 * d, cy + 2 * d);
                    path.lineTo(cx - 10 * d, cy - 7 * d);
                    path.close();
                    strokePaint.setStrokeWidth(2.2f * d);
                    canvas.drawPath(path, strokePaint);
                    strokePaint.setColor(accentB);
                    path.reset();
                    path.moveTo(cx - 4.5f * d, cy + 0.5f * d);
                    path.lineTo(cx - 1 * d, cy + 4 * d);
                    path.lineTo(cx + 5.5f * d, cy - 3.5f * d);
                    canvas.drawPath(path, strokePaint);
                }
                default -> {
                    // Animated 5-bar bi-directional acoustic wave
                    float energy = stage == STAGE_TESTING ? Math.max(0.25f, Math.max(smoothTx, smoothRx) / 100f) : 0.45f;
                    for (int i = -2; i <= 2; i++) {
                        float bx = cx + i * 5.2f * d;
                        float wave = 0.5f + 0.5f * (float) Math.sin(phase * Math.PI * 4.0 + i * 1.1);
                        float bh = (4f + (10f - Math.abs(i) * 2.2f) * (0.35f + 0.65f * wave) * (0.5f + 0.75f * energy)) * d;
                        strokePaint.setColor(i % 2 == 0 ? accentA : accentB);
                        strokePaint.setStrokeWidth(2.8f * d);
                        canvas.drawLine(bx, cy - bh * 0.5f, bx, cy + bh * 0.5f, strokePaint);
                    }
                }
            }
        }

        private void drawPhoneNode(Canvas canvas, float cx, float cy, float d, boolean isIphone, int accent, int textClr, float energy) {
            float r = 22f * d;
            if (energy > 0.12f) {
                float rp = (phase * 1.5f) % 1f;
                int a = (int) ((1f - rp) * energy * (dark ? 140 : 110));
                strokePaint.setStrokeWidth(1.8f * d);
                strokePaint.setColor(Color.argb(Math.max(0, a), Color.red(accent), Color.green(accent), Color.blue(accent)));
                canvas.drawCircle(cx, cy, r + rp * 16f * d, strokePaint);
            }
            fillPaint.setStyle(Paint.Style.FILL);
            fillPaint.setColor(dark ? Color.argb(220, 24, 33, 50) : Color.argb(242, 255, 255, 255));
            canvas.drawCircle(cx, cy, r, fillPaint);
            strokePaint.setStrokeWidth(1.8f * d);
            strokePaint.setColor(Color.argb(dark ? 165 : 145, Color.red(accent), Color.green(accent), Color.blue(accent)));
            canvas.drawCircle(cx, cy, r, strokePaint);

            if (isIphone) {
                // Sleek iPhone frame with Dynamic Island pill
                rect.set(cx - 7.5f * d, cy - 12.5f * d, cx + 7.5f * d, cy + 12.5f * d);
                strokePaint.setStrokeWidth(1.8f * d);
                strokePaint.setColor(textClr);
                canvas.drawRoundRect(rect, 3.2f * d, 3.2f * d, strokePaint);
                fillPaint.setColor(accent);
                rect.set(cx - 3.2f * d, cy - 9.8f * d, cx + 3.2f * d, cy - 7.6f * d);
                canvas.drawRoundRect(rect, 1.5f * d, 1.5f * d, fillPaint);
            } else {
                // Contact person + sound wave glyph
                strokePaint.setStrokeWidth(1.8f * d);
                strokePaint.setColor(textClr);
                canvas.drawCircle(cx, cy - 4.5f * d, 4.2f * d, strokePaint);
                rect.set(cx - 8.5f * d, cy + 2f * d, cx + 8.5f * d, cy + 14f * d);
                canvas.drawArc(rect, 195f, 150f, false, strokePaint);
                strokePaint.setColor(accent);
                rect.set(cx + 5f * d, cy - 10f * d, cx + 11.5f * d, cy - 1f * d);
                canvas.drawArc(rect, -45f, 90f, false, strokePaint);
            }
        }

        private void drawGlow(Canvas canvas, float cx, float cy, float r, int color, int alpha) {
            fillPaint.setStyle(Paint.Style.FILL);
            fillPaint.setShader(new RadialGradient(cx, cy, Math.max(1f, r),
                    Color.argb(alpha, Color.red(color), Color.green(color), Color.blue(color)),
                    Color.TRANSPARENT, Shader.TileMode.CLAMP));
            canvas.drawCircle(cx, cy, r, fillPaint);
            fillPaint.setShader(null);
        }

        private void drawParticle(Canvas canvas, float cx, float cy, float r, int color, float alpha) {
            int a = Math.max(0, Math.min(255, (int) (alpha * 255)));
            if (a <= 4) return;
            fillPaint.setStyle(Paint.Style.FILL);
            fillPaint.setColor(Color.argb(a / 3, Color.red(color), Color.green(color), Color.blue(color)));
            canvas.drawCircle(cx, cy, r * 2.1f, fillPaint);
            fillPaint.setColor(Color.argb(a, Color.red(color), Color.green(color), Color.blue(color)));
            canvas.drawCircle(cx, cy, r, fillPaint);
        }

        private void drawSparkle(Canvas canvas, float cx, float cy, float r, int color, float alpha) {
            fillPaint.setStyle(Paint.Style.FILL);
            fillPaint.setColor(Color.argb((int) (alpha * 230), Color.red(color), Color.green(color), Color.blue(color)));
            path.reset();
            path.moveTo(cx, cy - r);
            path.lineTo(cx + r * 0.32f, cy - r * 0.32f);
            path.lineTo(cx + r, cy);
            path.lineTo(cx + r * 0.32f, cy + r * 0.32f);
            path.lineTo(cx, cy + r);
            path.lineTo(cx - r * 0.32f, cy + r * 0.32f);
            path.lineTo(cx - r, cy);
            path.lineTo(cx - r * 0.32f, cy - r * 0.32f);
            path.close();
            canvas.drawPath(path, fillPaint);
        }
    }

    /**
     * Real-time dual-channel Aurora Glass audio meter & waveform graph:
     * Top lane = iPhone Microphone (TX / Uplink), Bottom lane = Contact Voice (RX / Downlink).
     */
    static final class DualAudioGraphView extends View {
        private static final int BARS = 28;
        private final boolean dark;
        private final boolean fa;
        private final Paint fillPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint strokePaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint titlePaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint pillPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final RectF rect = new RectF();
        private final Path wavePath = new Path();
        private final Path path = new Path();
        private final int[] rawTx = new int[BARS];
        private final int[] rawRx = new int[BARS];
        private final float[] smoothTxBars = new float[BARS];
        private final float[] smoothRxBars = new float[BARS];
        private final float[] peakTxBars = new float[BARS];
        private final float[] peakRxBars = new float[BARS];
        private volatile boolean liveActive;
        private volatile int latestTx, latestRx;
        private float breathPhase;
        private ValueAnimator animator;

        DualAudioGraphView(Context context, boolean dark, boolean fa, Typeface regularFont, Typeface boldFont) {
            super(context);
            this.dark = dark;
            this.fa = fa;
            strokePaint.setStyle(Paint.Style.STROKE);
            strokePaint.setStrokeCap(Paint.Cap.ROUND);
            strokePaint.setStrokeJoin(Paint.Join.ROUND);
            if (boldFont != null) titlePaint.setTypeface(boldFont);
            if (regularFont != null) pillPaint.setTypeface(regularFont);
        }

        void updateFromTrial(LineTrial trial) {
            if (trial == null || trial.closed || trial.opened == 0) {
                liveActive = false;
                latestTx = 0;
                latestRx = 0;
                return;
            }
            liveActive = true;
            latestTx = trial.txLevel;
            latestRx = trial.rxLevel;
            trial.copyTxWave(rawTx);
            trial.copyRxWave(rawRx);
        }

        void setIdle() {
            liveActive = false;
            latestTx = 0;
            latestRx = 0;
            java.util.Arrays.fill(rawTx, 0);
            java.util.Arrays.fill(rawRx, 0);
        }

        @Override protected void onAttachedToWindow() {
            super.onAttachedToWindow();
            if (!ValueAnimator.areAnimatorsEnabled()) return;
            if (animator != null) animator.cancel();
            animator = ValueAnimator.ofFloat(0f, 1f);
            animator.setDuration(2400);
            animator.setInterpolator(new LinearInterpolator());
            animator.setRepeatCount(ValueAnimator.INFINITE);
            animator.addUpdateListener(a -> {
                breathPhase = (float) a.getAnimatedValue();
                for (int i = 0; i < BARS; i++) {
                    float tTx = liveActive ? rawTx[i] : (4f + 4f * (float) Math.sin(breathPhase * Math.PI * 2.0 + i * 0.45));
                    float tRx = liveActive ? rawRx[i] : (4f + 4f * (float) Math.cos(breathPhase * Math.PI * 2.0 + i * 0.45));
                    float kTx = tTx > smoothTxBars[i] ? 0.42f : 0.18f;
                    float kRx = tRx > smoothRxBars[i] ? 0.42f : 0.18f;
                    smoothTxBars[i] += (tTx - smoothTxBars[i]) * kTx;
                    smoothRxBars[i] += (tRx - smoothRxBars[i]) * kRx;
                    if (smoothTxBars[i] >= peakTxBars[i]) peakTxBars[i] = smoothTxBars[i];
                    else peakTxBars[i] = Math.max(smoothTxBars[i], peakTxBars[i] - 1.3f);
                    if (smoothRxBars[i] >= peakRxBars[i]) peakRxBars[i] = smoothRxBars[i];
                    else peakRxBars[i] = Math.max(smoothRxBars[i], peakRxBars[i] - 1.3f);
                }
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
            if (w <= 0 || h <= 0) return;

            float gap = 10f * d;
            float laneH = (h - gap) * 0.5f;
            int txStart = dark ? Color.rgb(56, 189, 248) : Color.rgb(2, 132, 199);
            int txEnd = dark ? Color.rgb(129, 140, 248) : Color.rgb(79, 70, 229);
            int rxStart = dark ? Color.rgb(52, 211, 153) : Color.rgb(16, 155, 110);
            int rxEnd = dark ? Color.rgb(45, 212, 191) : Color.rgb(13, 148, 136);

            drawLane(canvas, 0f, w, laneH, d,
                    fa ? "گراف میکروفون آیفون (ارسال)" : "iPhone Microphone (TX)",
                    latestTx, smoothTxBars, peakTxBars, txStart, txEnd, true);

            drawLane(canvas, laneH + gap, w, laneH, d,
                    fa ? "گراف صدای مخاطب (دریافت)" : "Contact Voice (RX)",
                    latestRx, smoothRxBars, peakRxBars, rxStart, rxEnd, false);
        }

        private void drawLane(Canvas canvas, float top, float w, float laneH, float d,
                              String title, int liveVal, float[] bars, float[] peaks,
                              int colorA, int colorB, boolean isMic) {
            float radius = 16f * d;
            rect.set(0f, top, w, top + laneH);
            fillPaint.setStyle(Paint.Style.FILL);
            fillPaint.setShader(new LinearGradient(0f, top, w, top + laneH,
                    dark ? Color.argb(185, 18, 25, 40) : Color.argb(220, 244, 248, 255),
                    dark ? Color.argb(185, 13, 18, 30) : Color.argb(220, 236, 243, 254),
                    Shader.TileMode.CLAMP));
            canvas.drawRoundRect(rect, radius, radius, fillPaint);
            fillPaint.setShader(null);

            boolean speaking = liveActive && liveVal >= 14;
            strokePaint.setStrokeWidth(1.1f * d);
            strokePaint.setColor(Color.argb(speaking ? (dark ? 150 : 140) : (dark ? 48 : 95),
                    Color.red(colorA), Color.green(colorA), Color.blue(colorA)));
            canvas.drawRoundRect(rect, radius, radius, strokePaint);

            // Header row inside lane
            float padX = 12f * d;
            float headerY = top + 20f * d;
            int textClr = dark ? Color.rgb(236, 242, 255) : Color.rgb(30, 41, 66);
            int mutedClr = dark ? Color.rgb(162, 178, 206) : Color.rgb(91, 105, 132);

            // Animated channel icon (right side in RTL, left side in LTR)
            float iconCx = fa ? (w - padX - 8f * d) : (padX + 8f * d);
            float iconCy = headerY - 4f * d;
            drawChannelIcon(canvas, iconCx, iconCy, d, isMic, colorA, speaking);

            titlePaint.setTextSize(12f * d);
            titlePaint.setColor(textClr);
            titlePaint.setTextAlign(fa ? Paint.Align.RIGHT : Paint.Align.LEFT);
            float titleX = fa ? (iconCx - 14f * d) : (iconCx + 14f * d);
            canvas.drawText(title, titleX, headerY, titlePaint);

            // Live status pill on opposite edge
            String pillText = !liveActive
                    ? (fa ? "آماده" : "Standby")
                    : (speaking ? (fa ? "فعال · " + liveVal + "٪" : "Live · " + liveVal + "%")
                                : (fa ? "سکوت" : "Quiet"));
            pillPaint.setTextSize(10.5f * d);
            float tw = pillPaint.measureText(pillText);
            float pw = tw + 14f * d;
            float ph = 18f * d;
            float px = fa ? padX : (w - padX - pw);
            float py = top + 7f * d;
            rect.set(px, py, px + pw, py + ph);
            fillPaint.setStyle(Paint.Style.FILL);
            fillPaint.setColor(Color.argb(speaking ? (dark ? 62 : 34) : (dark ? 32 : 24),
                    Color.red(speaking ? colorA : mutedClr),
                    Color.green(speaking ? colorA : mutedClr),
                    Color.blue(speaking ? colorA : mutedClr)));
            canvas.drawRoundRect(rect, 999f, 999f, fillPaint);
            pillPaint.setTextAlign(Paint.Align.CENTER);
            pillPaint.setColor(speaking ? colorA : mutedClr);
            canvas.drawText(pillText, px + pw * 0.5f, py + ph * 0.72f, pillPaint);

            // Equalizer bars + smooth glowing waveform line
            float graphLeft = padX;
            float graphRight = w - padX;
            float graphTop = top + 30f * d;
            float graphBottom = top + laneH - 10f * d;
            float graphH = Math.max(12f * d, graphBottom - graphTop);
            float graphW = Math.max(20f * d, graphRight - graphLeft);
            float slotW = graphW / BARS;
            float barW = Math.max(2.6f * d, slotW * 0.56f);

            // Subtle baseline grid line
            strokePaint.setStrokeWidth(0.8f * d);
            strokePaint.setColor(Color.argb(dark ? 32 : 45, Color.red(mutedClr), Color.green(mutedClr), Color.blue(mutedClr)));
            canvas.drawLine(graphLeft, graphBottom, graphRight, graphBottom, strokePaint);

            fillPaint.setStyle(Paint.Style.FILL);
            fillPaint.setShader(new LinearGradient(graphLeft, graphBottom, graphRight, graphTop,
                    colorA, colorB, Shader.TileMode.CLAMP));

            wavePath.reset();
            for (int i = 0; i < BARS; i++) {
                float norm = Math.max(0.05f, Math.min(1f, bars[i] / 100f));
                float bh = Math.max(3f * d, norm * graphH);
                float bx = graphLeft + i * slotW + (slotW - barW) * 0.5f;
                float by = graphBottom - bh;
                rect.set(bx, by, bx + barW, graphBottom);
                fillPaint.setAlpha(liveActive ? (dark ? 210 : 190) : (dark ? 90 : 80));
                canvas.drawRoundRect(rect, barW * 0.5f, barW * 0.5f, fillPaint);

                float midX = bx + barW * 0.5f;
                if (i == 0) wavePath.moveTo(midX, by);
                else wavePath.lineTo(midX, by);

                // Peak-hold cap
                if (liveActive && peaks[i] > 12f) {
                    float pkY = graphBottom - Math.min(1f, peaks[i] / 100f) * graphH - 2f * d;
                    fillPaint.setAlpha(235);
                    canvas.drawCircle(midX, Math.max(graphTop, pkY), 1.4f * d, fillPaint);
                }
            }
            fillPaint.setShader(null);
            fillPaint.setAlpha(255);

            // Soft glowing crest curve over the bars
            strokePaint.setStrokeWidth(1.5f * d);
            strokePaint.setColor(Color.argb(liveActive ? 190 : 85, Color.red(colorA), Color.green(colorA), Color.blue(colorA)));
            canvas.drawPath(wavePath, strokePaint);
        }

        private void drawChannelIcon(Canvas canvas, float cx, float cy, float d, boolean isMic, int color, boolean active) {
            if (active) {
                float pulse = (breathPhase * 2f) % 1f;
                fillPaint.setStyle(Paint.Style.FILL);
                fillPaint.setColor(Color.argb((int) ((1f - pulse) * 75), Color.red(color), Color.green(color), Color.blue(color)));
                canvas.drawCircle(cx, cy, (7f + pulse * 6f) * d, fillPaint);
            }
            strokePaint.setStrokeWidth(1.6f * d);
            strokePaint.setColor(color);
            if (isMic) {
                rect.set(cx - 2.6f * d, cy - 5.5f * d, cx + 2.6f * d, cy + 1.5f * d);
                canvas.drawRoundRect(rect, 2.6f * d, 2.6f * d, strokePaint);
                rect.set(cx - 5f * d, cy - 2f * d, cx + 5f * d, cy + 4.5f * d);
                canvas.drawArc(rect, 15f, 150f, false, strokePaint);
                canvas.drawLine(cx, cy + 4.5f * d, cx, cy + 6.8f * d, strokePaint);
            } else {
                // Contact speaker wave
                path.reset();
                path.moveTo(cx - 5.5f * d, cy - 2f * d);
                path.lineTo(cx - 2.5f * d, cy - 2f * d);
                path.lineTo(cx + 1.2f * d, cy - 5f * d);
                path.lineTo(cx + 1.2f * d, cy + 5f * d);
                path.lineTo(cx - 2.5f * d, cy + 2f * d);
                path.lineTo(cx - 5.5f * d, cy + 2f * d);
                path.close();
                canvas.drawPath(path, strokePaint);
                rect.set(cx + 1.8f * d, cy - 3.8f * d, cx + 6.2f * d, cy + 3.8f * d);
                canvas.drawArc(rect, -50f, 100f, false, strokePaint);
            }
        }
    }

    /**
     * Animated Aurora Glass vector icon tailored to each route method & action option.
     */
    static final class OptionIconView extends View {
        private final boolean dark;
        private final int kind;
        private int accent;
        private int badgeState = BADGE_IDLE;
        private final Paint fillPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint strokePaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final RectF rect = new RectF();
        private final Path path = new Path();
        private float phase;
        private ValueAnimator animator;

        OptionIconView(Context context, boolean dark, int kind, int accent) {
            super(context);
            this.dark = dark;
            this.kind = kind;
            this.accent = accent;
            strokePaint.setStyle(Paint.Style.STROKE);
            strokePaint.setStrokeCap(Paint.Cap.ROUND);
            strokePaint.setStrokeJoin(Paint.Join.ROUND);
        }

        void setBadgeState(int next, int nextAccent) {
            if (badgeState == next && accent == nextAccent) return;
            badgeState = next;
            accent = nextAccent;
            invalidate();
        }

        @Override protected void onAttachedToWindow() {
            super.onAttachedToWindow();
            if (!ValueAnimator.areAnimatorsEnabled()) return;
            if (animator != null) animator.cancel();
            animator = ValueAnimator.ofFloat(0f, 1f);
            animator.setDuration(2800);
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
            if (w <= 0 || h <= 0) return;
            float cx = w * 0.5f, cy = h * 0.5f;
            float r = Math.min(w, h) * 0.44f;

            // Glass badge tile
            int bgAlpha = badgeState == BADGE_ACTIVE ? (dark ? 78 : 42) : (dark ? 44 : 24);
            fillPaint.setStyle(Paint.Style.FILL);
            fillPaint.setColor(Color.argb(bgAlpha, Color.red(accent), Color.green(accent), Color.blue(accent)));
            rect.set(cx - r, cy - r, cx + r, cy + r);
            canvas.drawRoundRect(rect, r * 0.62f, r * 0.62f, fillPaint);

            strokePaint.setStrokeWidth(1.2f * d);
            strokePaint.setColor(Color.argb(badgeState == BADGE_ACTIVE ? 210 : (dark ? 95 : 75),
                    Color.red(accent), Color.green(accent), Color.blue(accent)));
            canvas.drawRoundRect(rect, r * 0.62f, r * 0.62f, strokePaint);

            // Animated active orbital ring
            if (badgeState == BADGE_ACTIVE) {
                strokePaint.setStrokeWidth(2.0f * d);
                strokePaint.setColor(accent);
                canvas.drawArc(rect, phase * 360f, 110f, false, strokePaint);
            }

            strokePaint.setStrokeWidth(1.9f * d);
            strokePaint.setColor(accent);
            fillPaint.setColor(accent);

            if (badgeState == BADGE_PASS) {
                path.reset();
                path.moveTo(cx - 5.5f * d, cy + 0.5f * d);
                path.lineTo(cx - 1.5f * d, cy + 4.5f * d);
                path.lineTo(cx + 6f * d, cy - 4.5f * d);
                canvas.drawPath(path, strokePaint);
                return;
            }
            if (badgeState == BADGE_FAIL) {
                canvas.drawLine(cx - 4.8f * d, cy - 4.8f * d, cx + 4.8f * d, cy + 4.8f * d, strokePaint);
                canvas.drawLine(cx + 4.8f * d, cy - 4.8f * d, cx - 4.8f * d, cy + 4.8f * d, strokePaint);
                return;
            }

            float bob = (float) Math.sin(phase * Math.PI * 2.0) * 1.4f * d;
            switch (kind) {
                case ICON_ROUTE_REDIRECT -> {
                    // Dual redirect arrows
                    canvas.drawLine(cx - 6 * d, cy - 3 * d, cx + 5 * d, cy - 3 * d, strokePaint);
                    canvas.drawLine(cx + 2 * d, cy - 6 * d, cx + 5.5f * d, cy - 3 * d, strokePaint);
                    canvas.drawLine(cx + 6 * d, cy + 3 * d, cx - 5 * d, cy + 3 * d, strokePaint);
                    canvas.drawLine(cx - 2 * d, cy + 6 * d, cx - 5.5f * d, cy + 3 * d, strokePaint);
                    canvas.drawCircle(cx - 5 * d + (phase * 10 * d), cy - 3 * d, 1.4f * d, fillPaint);
                }
                case ICON_ROUTE_AM_TX -> {
                    // Upward audio injection arrow + wave
                    canvas.drawLine(cx, cy + 6 * d, cx, cy - 5 * d + bob * 0.5f, strokePaint);
                    canvas.drawLine(cx - 4 * d, cy - 1.5f * d + bob * 0.5f, cx, cy - 5.5f * d + bob * 0.5f, strokePaint);
                    canvas.drawLine(cx + 4 * d, cy - 1.5f * d + bob * 0.5f, cx, cy - 5.5f * d + bob * 0.5f, strokePaint);
                    canvas.drawLine(cx - 5 * d, cy + 6 * d, cx + 5 * d, cy + 6 * d, strokePaint);
                }
                case ICON_ROUTE_SCREENING -> {
                    // Shield + inner acoustic dot
                    path.reset();
                    path.moveTo(cx, cy - 7 * d);
                    path.lineTo(cx + 6 * d, cy - 4 * d);
                    path.lineTo(cx + 6 * d, cy + 1 * d);
                    path.quadTo(cx + 6 * d, cy + 6 * d, cx, cy + 7.5f * d);
                    path.quadTo(cx - 6 * d, cy + 6 * d, cx - 6 * d, cy + 1 * d);
                    path.lineTo(cx - 6 * d, cy - 4 * d);
                    path.close();
                    canvas.drawPath(path, strokePaint);
                    canvas.drawCircle(cx, cy, (1.8f + Math.abs(bob) * 0.4f) * d, fillPaint);
                }
                case ICON_ROUTE_AM_FULL -> {
                    // Full duplex 3-bar balanced waveform
                    for (int i = -1; i <= 1; i++) {
                        float wv = 0.5f + 0.5f * (float) Math.sin(phase * Math.PI * 4.0 + i * 1.4);
                        float lh = (3.5f + 5.5f * wv) * d;
                        canvas.drawLine(cx + i * 4.5f * d, cy - lh * 0.5f, cx + i * 4.5f * d, cy + lh * 0.5f, strokePaint);
                    }
                }
                case ICON_ROUTE_SCREEN_AM -> {
                    // Diamond shield + center pulse
                    path.reset();
                    path.moveTo(cx, cy - 7 * d);
                    path.lineTo(cx + 7 * d, cy);
                    path.lineTo(cx, cy + 7 * d);
                    path.lineTo(cx - 7 * d, cy);
                    path.close();
                    canvas.drawPath(path, strokePaint);
                    canvas.drawCircle(cx, cy, (2.0f + Math.abs(bob) * 0.35f) * d, fillPaint);
                }
                case ICON_ROUTE_TEL_RX -> {
                    // Antenna / modem capture arcs
                    canvas.drawCircle(cx, cy + 3 * d, 2f * d, fillPaint);
                    rect.set(cx - 5 * d, cy - 5 * d, cx + 5 * d, cy + 5 * d);
                    canvas.drawArc(rect, 210f, 120f, false, strokePaint);
                    rect.set(cx - 8 * d, cy - 8 * d, cx + 8 * d, cy + 8 * d);
                    strokePaint.setAlpha((int) (130 + 110 * Math.abs(Math.sin(phase * Math.PI * 2.0))));
                    canvas.drawArc(rect, 215f, 110f, false, strokePaint);
                    strokePaint.setAlpha(255);
                }
                case ICON_ROUTE_DIRECT -> {
                    // Direct line bolt
                    path.reset();
                    path.moveTo(cx + 1.5f * d, cy - 7 * d);
                    path.lineTo(cx - 4.5f * d, cy + 0.5f * d);
                    path.lineTo(cx + 0.5f * d, cy + 0.5f * d);
                    path.lineTo(cx - 1.5f * d, cy + 7 * d);
                    path.lineTo(cx + 4.5f * d, cy - 0.5f * d);
                    path.lineTo(cx - 0.5f * d, cy - 0.5f * d);
                    path.close();
                    canvas.drawPath(path, strokePaint);
                }
                case ICON_ROUTE_SAMSUNG -> {
                    // Chip core square
                    rect.set(cx - 5 * d, cy - 5 * d, cx + 5 * d, cy + 5 * d);
                    canvas.drawRoundRect(rect, 2f * d, 2f * d, strokePaint);
                    canvas.drawCircle(cx, cy, (1.6f + Math.abs(bob) * 0.3f) * d, fillPaint);
                }
                case ICON_RESET -> {
                    // Rotating reset arc
                    rect.set(cx - 6 * d, cy - 6 * d, cx + 6 * d, cy + 6 * d);
                    canvas.save();
                    canvas.rotate(-phase * 180f, cx, cy);
                    canvas.drawArc(rect, 30f, 270f, false, strokePaint);
                    canvas.restore();
                }
                case ICON_CONFIRM -> {
                    path.reset();
                    path.moveTo(cx - 5.5f * d, cy + 0.5f * d);
                    path.lineTo(cx - 1.5f * d, cy + 4.5f * d);
                    path.lineTo(cx + 6f * d, cy - 4.5f * d);
                    canvas.drawPath(path, strokePaint);
                }
                case ICON_SKIP_LEAK -> {
                    canvas.drawLine(cx - 4 * d, cy - 4.5f * d, cx + 1.5f * d, cy, strokePaint);
                    canvas.drawLine(cx - 4 * d, cy + 4.5f * d, cx + 1.5f * d, cy, strokePaint);
                    canvas.drawLine(cx + 4.5f * d, cy - 4.5f * d, cx + 4.5f * d, cy + 4.5f * d, strokePaint);
                }
                case ICON_STOP_SAVE -> {
                    rect.set(cx - 4.8f * d, cy - 4.8f * d, cx + 4.8f * d, cy + 4.8f * d);
                    canvas.drawRoundRect(rect, 1.8f * d, 1.8f * d, strokePaint);
                }
                default -> {
                    // ICON_FRIEND: two-way voice wave
                    for (int i = -1; i <= 1; i++) {
                        float wv = 0.5f + 0.5f * (float) Math.sin(phase * Math.PI * 4.0 + i);
                        float lh = (4f + 6f * wv) * d;
                        canvas.drawLine(cx + i * 4.5f * d, cy - lh * 0.5f, cx + i * 4.5f * d, cy + lh * 0.5f, strokePaint);
                    }
                }
            }
        }
    }
}
