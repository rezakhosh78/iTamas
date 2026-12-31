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
 * Compact Aurora Glass animated illustrations, route option icons, reaction bursts,
 * and real-time side-by-side dual-channel audio waveform graphs for LineTestActivity.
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
    static final int ICON_SMART_AUTO = 105;
    static final int ICON_MANUAL_PICK = 106;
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
     * Compact hero Aurora Glass animated stage showing iPhone <-> Audio Bridge <-> Contact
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
            animator.setDuration(3000);
            animator.setInterpolator(new LinearInterpolator());
            animator.setRepeatCount(ValueAnimator.INFINITE);
            animator.addUpdateListener(a -> {
                phase = (float) a.getAnimatedValue();
                smoothTx += (targetTx - smoothTx) * 0.28f;
                smoothRx += (targetRx - smoothRx) * 0.28f;
                if (reactionProgress < 1f) {
                    long dt = android.os.SystemClock.uptimeMillis() - reactionStartMs;
                    reactionProgress = Math.min(1f, dt / 850f);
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

            // Adaptive vertical scale so the stage stays razor-sharp even in compact 84dp height
            float sc = Math.min(1f, h / (108f * d));
            float u = d * sc;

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
            float cy = h * 0.42f;
            float leftX = w * 0.14f;
            float rightX = w * 0.86f;
            double ang = phase * Math.PI * 2.0;

            drawGlow(canvas, cx + (float) Math.cos(ang) * 20 * u, cy - 4 * u, w * 0.30f, accentA, dark ? 40 : 24);
            drawGlow(canvas, cx - (float) Math.sin(ang) * 22 * u, cy + 6 * u, w * 0.26f, accentB, dark ? 34 : 20);

            float shakeX = 0f;
            if ((stage == STAGE_REACTION_FAIL || stage == STAGE_ERROR) && reactionProgress < 0.7f) {
                float decay = 1f - (reactionProgress / 0.7f);
                shakeX = (float) Math.sin(reactionProgress * Math.PI * 8.0) * 6f * d * decay;
            }
            canvas.save();
            canvas.translate(shakeX, 0f);

            float nodeR = 20f * u;
            float hubR = 26f * u;
            float xStart = leftX + nodeR + 6 * u;
            float xEnd = rightX - nodeR - 6 * u;
            float laneSpan = Math.max(10f, xEnd - xStart);
            float topY = cy - 12 * u;
            float botY = cy + 12 * u;

            strokePaint.setStrokeWidth(1.5f * d);
            strokePaint.setPathEffect(new DashPathEffect(new float[]{4.5f * d, 4.5f * d}, -phase * 36 * d));
            strokePaint.setColor(Color.argb(dark ? 72 : 65, Color.red(cyan), Color.green(cyan), Color.blue(cyan)));
            canvas.drawLine(xStart, topY, xEnd, topY, strokePaint);

            strokePaint.setPathEffect(new DashPathEffect(new float[]{4.5f * d, 4.5f * d}, phase * 36 * d));
            strokePaint.setColor(Color.argb(dark ? 72 : 65, Color.red(primary), Color.green(primary), Color.blue(primary)));
            canvas.drawLine(xStart, botY, xEnd, botY, strokePaint);
            strokePaint.setPathEffect(null);

            float txEnergy = stage == STAGE_TESTING ? Math.max(0.28f, smoothTx / 100f)
                    : (stage == STAGE_WAITING_DIAL || stage == STAGE_WAITING_AUDIO || stage == STAGE_SWITCHING ? 0.48f : 0.22f);
            float rxEnergy = stage == STAGE_TESTING ? Math.max(0.28f, smoothRx / 100f)
                    : (stage == STAGE_WAITING_AUDIO || stage == STAGE_SWITCHING ? 0.48f : 0.22f);

            if (stage != STAGE_REACTION_FAIL && stage != STAGE_ERROR) {
                for (int k = 0; k < 3; k++) {
                    float t = (phase + k / 3f) % 1f;
                    float pxTx = xStart + t * laneSpan;
                    float alphaTx = (float) Math.sin(t * Math.PI) * txEnergy;
                    drawParticle(canvas, pxTx, topY, (2.6f + 2.2f * txEnergy) * u, cyan, alphaTx);

                    float pxRx = xEnd - t * laneSpan;
                    float alphaRx = (float) Math.sin(t * Math.PI) * rxEnergy;
                    drawParticle(canvas, pxRx, botY, (2.6f + 2.2f * rxEnergy) * u, primary, alphaRx);
                }
            }

            drawPhoneNode(canvas, leftX, cy, u, nodeR, true, cyan, textClr,
                    stage == STAGE_WAITING_DIAL ? 0.9f : (stage == STAGE_TESTING ? smoothTx / 100f : 0.25f));
            drawPhoneNode(canvas, rightX, cy, u, nodeR, false, primary, textClr,
                    stage == STAGE_TESTING ? smoothRx / 100f : (stage == STAGE_WAITING_AUDIO ? 0.6f : 0.25f));

            float pulse = (float) Math.sin(ang) * 2.0f * u;
            if (stage == STAGE_REACTION_PASS || stage == STAGE_DONE_SAVED || stage == STAGE_REACTION_FAIL || stage == STAGE_ERROR) {
                float rp = stage == STAGE_DONE_SAVED ? phase : reactionProgress;
                float ringR = hubR + rp * 26f * u;
                int ringAlpha = (int) ((1f - rp) * (dark ? 150 : 120));
                strokePaint.setStrokeWidth(2.0f * d);
                strokePaint.setColor(Color.argb(Math.max(0, ringAlpha), Color.red(accentA), Color.green(accentA), Color.blue(accentA)));
                canvas.drawCircle(cx, cy, ringR, strokePaint);
            } else {
                strokePaint.setStrokeWidth(1.3f * d);
                strokePaint.setColor(Color.argb(dark ? 85 : 65, Color.red(accentA), Color.green(accentA), Color.blue(accentA)));
                canvas.drawCircle(cx, cy, hubR + 5.5f * u + pulse * 0.5f, strokePaint);
            }

            fillPaint.setStyle(Paint.Style.FILL);
            fillPaint.setShader(new LinearGradient(cx - hubR, cy - hubR, cx + hubR, cy + hubR,
                    dark ? Color.argb(235, 28, 39, 58) : Color.argb(245, 255, 255, 255),
                    dark ? Color.argb(235, 16, 23, 37) : Color.argb(245, 236, 245, 255),
                    Shader.TileMode.CLAMP));
            canvas.drawCircle(cx, cy, hubR, fillPaint);
            fillPaint.setShader(null);

            strokePaint.setStrokeWidth(2.0f * d);
            strokePaint.setColor(Color.argb(dark ? 210 : 185, Color.red(accentA), Color.green(accentA), Color.blue(accentA)));
            canvas.drawCircle(cx, cy, hubR, strokePaint);

            if (stage == STAGE_WAITING_DIAL || stage == STAGE_WAITING_AUDIO || stage == STAGE_SWITCHING || stage == STAGE_TESTING) {
                rect.set(cx - hubR - 3.5f * u, cy - hubR - 3.5f * u, cx + hubR + 3.5f * u, cy + hubR + 3.5f * u);
                strokePaint.setStrokeWidth(2.2f * d);
                strokePaint.setColor(accentB);
                canvas.drawArc(rect, phase * 360f, stage == STAGE_SWITCHING ? 140f : 90f, false, strokePaint);
                if (stage == STAGE_SWITCHING) {
                    strokePaint.setColor(accentA);
                    canvas.drawArc(rect, phase * 360f + 180f, 110f, false, strokePaint);
                }
            }

            drawCenterGlyph(canvas, cx, cy, u, accentA, accentB);

            if (stage == STAGE_REACTION_PASS || stage == STAGE_DONE_SAVED) {
                for (int i = 0; i < 6; i++) {
                    double a = (i / 6.0) * Math.PI * 2.0 + ang * 0.7;
                    float dist = hubR + (11f + 9f * (float) Math.sin(ang + i)) * u;
                    float sx = cx + (float) Math.cos(a) * dist;
                    float sy = cy + (float) Math.sin(a) * dist * 0.65f;
                    drawSparkle(canvas, sx, sy, (2.8f + (i % 2) * 1.1f) * u, (i % 2 == 0) ? primary : cyan, 0.85f);
                }
            }

            float labelY = h - 4f * d;
            textPaint.setTextSize(10f * d);
            textPaint.setColor(Color.argb(dark ? 205 : 190, Color.red(textClr), Color.green(textClr), Color.blue(textClr)));
            boolean fa = AppLocalization.isPersian();
            canvas.drawText(fa ? "آیفون" : "iPhone", leftX, labelY, textPaint);
            canvas.drawText(fa ? "مخاطب" : "Contact", rightX, labelY, textPaint);
            textPaint.setColor(accentA);
            textPaint.setTextSize(10.5f * d);
            canvas.drawText(centerBadge, cx, labelY, textPaint);

            canvas.restore();
        }

        private void drawCenterGlyph(Canvas canvas, float cx, float cy, float u, int accentA, int accentB) {
            strokePaint.setStrokeWidth(2.6f * u);
            strokePaint.setColor(accentA);
            switch (stage) {
                case STAGE_REACTION_PASS, STAGE_DONE_SAVED -> {
                    path.reset();
                    path.moveTo(cx - 9 * u, cy + 1 * u);
                    path.lineTo(cx - 2.5f * u, cy + 7.5f * u);
                    path.lineTo(cx + 10 * u, cy - 7 * u);
                    canvas.drawPath(path, strokePaint);
                }
                case STAGE_REACTION_FAIL -> {
                    canvas.drawLine(cx - 7 * u, cy - 7 * u, cx + 7 * u, cy + 7 * u, strokePaint);
                    canvas.drawLine(cx + 7 * u, cy - 7 * u, cx - 7 * u, cy + 7 * u, strokePaint);
                }
                case STAGE_ERROR -> {
                    canvas.drawLine(cx, cy - 8 * u, cx, cy + 2 * u, strokePaint);
                    fillPaint.setStyle(Paint.Style.FILL);
                    fillPaint.setColor(accentA);
                    canvas.drawCircle(cx, cy + 7 * u, 2.1f * u, fillPaint);
                }
                case STAGE_VERIFY -> {
                    path.reset();
                    path.moveTo(cx, cy - 11 * u);
                    path.lineTo(cx + 9 * u, cy - 6.5f * u);
                    path.lineTo(cx + 9 * u, cy + 1.5f * u);
                    path.quadTo(cx + 9 * u, cy + 9 * u, cx, cy + 11.5f * u);
                    path.quadTo(cx - 9 * u, cy + 9 * u, cx - 9 * u, cy + 1.5f * u);
                    path.lineTo(cx - 9 * u, cy - 6.5f * u);
                    path.close();
                    strokePaint.setStrokeWidth(2.0f * u);
                    canvas.drawPath(path, strokePaint);
                    strokePaint.setColor(accentB);
                    path.reset();
                    path.moveTo(cx - 4f * u, cy + 0.5f * u);
                    path.lineTo(cx - 1f * u, cy + 3.5f * u);
                    path.lineTo(cx + 5f * u, cy - 3f * u);
                    canvas.drawPath(path, strokePaint);
                }
                default -> {
                    float energy = stage == STAGE_TESTING ? Math.max(0.25f, Math.max(smoothTx, smoothRx) / 100f) : 0.45f;
                    for (int i = -2; i <= 2; i++) {
                        float bx = cx + i * 4.6f * u;
                        float wave = 0.5f + 0.5f * (float) Math.sin(phase * Math.PI * 4.0 + i * 1.1);
                        float bh = (3.5f + (9f - Math.abs(i) * 2.0f) * (0.35f + 0.65f * wave) * (0.5f + 0.75f * energy)) * u;
                        strokePaint.setColor(i % 2 == 0 ? accentA : accentB);
                        strokePaint.setStrokeWidth(2.5f * u);
                        canvas.drawLine(bx, cy - bh * 0.5f, bx, cy + bh * 0.5f, strokePaint);
                    }
                }
            }
        }

        private void drawPhoneNode(Canvas canvas, float cx, float cy, float u, float r, boolean isIphone, int accent, int textClr, float energy) {
            if (energy > 0.12f) {
                float rp = (phase * 1.5f) % 1f;
                int a = (int) ((1f - rp) * energy * (dark ? 135 : 105));
                strokePaint.setStrokeWidth(1.6f * u);
                strokePaint.setColor(Color.argb(Math.max(0, a), Color.red(accent), Color.green(accent), Color.blue(accent)));
                canvas.drawCircle(cx, cy, r + rp * 13f * u, strokePaint);
            }
            fillPaint.setStyle(Paint.Style.FILL);
            fillPaint.setColor(dark ? Color.argb(220, 24, 33, 50) : Color.argb(242, 255, 255, 255));
            canvas.drawCircle(cx, cy, r, fillPaint);
            strokePaint.setStrokeWidth(1.7f * u);
            strokePaint.setColor(Color.argb(dark ? 165 : 145, Color.red(accent), Color.green(accent), Color.blue(accent)));
            canvas.drawCircle(cx, cy, r, strokePaint);

            if (isIphone) {
                rect.set(cx - 6.8f * u, cy - 11.2f * u, cx + 6.8f * u, cy + 11.2f * u);
                strokePaint.setStrokeWidth(1.7f * u);
                strokePaint.setColor(textClr);
                canvas.drawRoundRect(rect, 3f * u, 3f * u, strokePaint);
                fillPaint.setColor(accent);
                rect.set(cx - 2.8f * u, cy - 8.8f * u, cx + 2.8f * u, cy - 6.8f * u);
                canvas.drawRoundRect(rect, 1.3f * u, 1.3f * u, fillPaint);
            } else {
                strokePaint.setStrokeWidth(1.7f * u);
                strokePaint.setColor(textClr);
                canvas.drawCircle(cx, cy - 4f * u, 3.8f * u, strokePaint);
                rect.set(cx - 7.5f * u, cy + 1.8f * u, cx + 7.5f * u, cy + 12.5f * u);
                canvas.drawArc(rect, 195f, 150f, false, strokePaint);
                strokePaint.setColor(accent);
                rect.set(cx + 4.5f * u, cy - 9f * u, cx + 10.2f * u, cy - 1f * u);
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
            canvas.drawCircle(cx, cy, r * 2.0f, fillPaint);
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
     * Compact side-by-side dual-channel Aurora Glass audio meter & waveform graph:
     * iPhone Microphone (TX) and Contact Voice (RX) rendered cleanly in parallel columns.
     */
    static final class DualAudioGraphView extends View {
        private static final int BARS = 18;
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
                    float tTx = liveActive ? rawTx[i] : (5f + 5f * (float) Math.sin(breathPhase * Math.PI * 2.0 + i * 0.55));
                    float tRx = liveActive ? rawRx[i] : (5f + 5f * (float) Math.cos(breathPhase * Math.PI * 2.0 + i * 0.55));
                    float kTx = tTx > smoothTxBars[i] ? 0.44f : 0.18f;
                    float kRx = tRx > smoothRxBars[i] ? 0.44f : 0.18f;
                    smoothTxBars[i] += (tTx - smoothTxBars[i]) * kTx;
                    smoothRxBars[i] += (tRx - smoothRxBars[i]) * kRx;
                    if (smoothTxBars[i] >= peakTxBars[i]) peakTxBars[i] = smoothTxBars[i];
                    else peakTxBars[i] = Math.max(smoothTxBars[i], peakTxBars[i] - 1.4f);
                    if (smoothRxBars[i] >= peakRxBars[i]) peakRxBars[i] = smoothRxBars[i];
                    else peakRxBars[i] = Math.max(smoothRxBars[i], peakRxBars[i] - 1.4f);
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

            float gap = 8f * d;
            float colW = (w - gap) * 0.5f;
            int txStart = dark ? Color.rgb(56, 189, 248) : Color.rgb(2, 132, 199);
            int txEnd = dark ? Color.rgb(129, 140, 248) : Color.rgb(79, 70, 229);
            int rxStart = dark ? Color.rgb(52, 211, 153) : Color.rgb(16, 155, 110);
            int rxEnd = dark ? Color.rgb(45, 212, 191) : Color.rgb(13, 148, 136);

            float txLeft = fa ? (colW + gap) : 0f;
            float rxLeft = fa ? 0f : (colW + gap);

            drawLane(canvas, txLeft, 0f, colW, h, d,
                    fa ? "میکروفون آیفون" : "iPhone Mic (TX)",
                    latestTx, smoothTxBars, peakTxBars, txStart, txEnd, true);

            drawLane(canvas, rxLeft, 0f, colW, h, d,
                    fa ? "صدای مخاطب" : "Contact (RX)",
                    latestRx, smoothRxBars, peakRxBars, rxStart, rxEnd, false);
        }

        private void drawLane(Canvas canvas, float left, float top, float laneW, float laneH, float d,
                              String title, int liveVal, float[] bars, float[] peaks,
                              int colorA, int colorB, boolean isMic) {
            float radius = 14f * d;
            rect.set(left, top, left + laneW, top + laneH);
            fillPaint.setStyle(Paint.Style.FILL);
            fillPaint.setShader(new LinearGradient(left, top, left + laneW, top + laneH,
                    dark ? Color.argb(185, 18, 25, 40) : Color.argb(225, 244, 248, 255),
                    dark ? Color.argb(185, 12, 18, 30) : Color.argb(225, 236, 243, 254),
                    Shader.TileMode.CLAMP));
            canvas.drawRoundRect(rect, radius, radius, fillPaint);
            fillPaint.setShader(null);

            boolean speaking = liveActive && liveVal >= 14;
            strokePaint.setStrokeWidth(1.0f * d);
            strokePaint.setColor(Color.argb(speaking ? (dark ? 155 : 140) : (dark ? 48 : 95),
                    Color.red(colorA), Color.green(colorA), Color.blue(colorA)));
            canvas.drawRoundRect(rect, radius, radius, strokePaint);

            float padX = 9f * d;
            float headerY = top + 17f * d;
            int textClr = dark ? Color.rgb(236, 242, 255) : Color.rgb(30, 41, 66);
            int mutedClr = dark ? Color.rgb(162, 178, 206) : Color.rgb(91, 105, 132);

            float iconCx = fa ? (left + laneW - padX - 6f * d) : (left + padX + 6f * d);
            float iconCy = headerY - 3.5f * d;
            drawChannelIcon(canvas, iconCx, iconCy, d * 0.85f, isMic, colorA, speaking);

            titlePaint.setTextSize(10.5f * d);
            titlePaint.setColor(textClr);
            titlePaint.setTextAlign(fa ? Paint.Align.RIGHT : Paint.Align.LEFT);
            float titleX = fa ? (iconCx - 11f * d) : (iconCx + 11f * d);
            canvas.drawText(title, titleX, headerY, titlePaint);

            String pillText = !liveActive
                    ? (fa ? "آماده" : "Idle")
                    : (speaking ? (liveVal + "%") : (fa ? "سکوت" : "0%"));
            pillPaint.setTextSize(9.5f * d);
            float tw = pillPaint.measureText(pillText);
            float pw = tw + 10f * d;
            float ph = 15f * d;
            float px = fa ? (left + padX) : (left + laneW - padX - pw);
            float py = top + 6f * d;
            rect.set(px, py, px + pw, py + ph);
            fillPaint.setStyle(Paint.Style.FILL);
            fillPaint.setColor(Color.argb(speaking ? (dark ? 64 : 36) : (dark ? 32 : 24),
                    Color.red(speaking ? colorA : mutedClr),
                    Color.green(speaking ? colorA : mutedClr),
                    Color.blue(speaking ? colorA : mutedClr)));
            canvas.drawRoundRect(rect, 999f, 999f, fillPaint);
            pillPaint.setTextAlign(Paint.Align.CENTER);
            pillPaint.setColor(speaking ? colorA : mutedClr);
            canvas.drawText(pillText, px + pw * 0.5f, py + ph * 0.74f, pillPaint);

            float graphLeft = left + padX;
            float graphRight = left + laneW - padX;
            float graphTop = top + 25f * d;
            float graphBottom = top + laneH - 8f * d;
            float graphH = Math.max(12f * d, graphBottom - graphTop);
            float graphW = Math.max(16f * d, graphRight - graphLeft);
            float slotW = graphW / BARS;
            float barW = Math.max(2.2f * d, slotW * 0.58f);

            strokePaint.setStrokeWidth(0.75f * d);
            strokePaint.setColor(Color.argb(dark ? 32 : 45, Color.red(mutedClr), Color.green(mutedClr), Color.blue(mutedClr)));
            canvas.drawLine(graphLeft, graphBottom, graphRight, graphBottom, strokePaint);

            fillPaint.setStyle(Paint.Style.FILL);
            fillPaint.setShader(new LinearGradient(graphLeft, graphBottom, graphRight, graphTop,
                    colorA, colorB, Shader.TileMode.CLAMP));

            wavePath.reset();
            for (int i = 0; i < BARS; i++) {
                float norm = Math.max(0.06f, Math.min(1f, bars[i] / 100f));
                float bh = Math.max(2.6f * d, norm * graphH);
                float bx = graphLeft + i * slotW + (slotW - barW) * 0.5f;
                float by = graphBottom - bh;
                rect.set(bx, by, bx + barW, graphBottom);
                fillPaint.setAlpha(liveActive ? (dark ? 210 : 190) : (dark ? 90 : 80));
                canvas.drawRoundRect(rect, barW * 0.5f, barW * 0.5f, fillPaint);

                float midX = bx + barW * 0.5f;
                if (i == 0) wavePath.moveTo(midX, by);
                else wavePath.lineTo(midX, by);

                if (liveActive && peaks[i] > 12f) {
                    float pkY = graphBottom - Math.min(1f, peaks[i] / 100f) * graphH - 1.8f * d;
                    fillPaint.setAlpha(235);
                    canvas.drawCircle(midX, Math.max(graphTop, pkY), 1.2f * d, fillPaint);
                }
            }
            fillPaint.setShader(null);
            fillPaint.setAlpha(255);

            strokePaint.setStrokeWidth(1.3f * d);
            strokePaint.setColor(Color.argb(liveActive ? 190 : 85, Color.red(colorA), Color.green(colorA), Color.blue(colorA)));
            canvas.drawPath(wavePath, strokePaint);
        }

        private void drawChannelIcon(Canvas canvas, float cx, float cy, float u, boolean isMic, int color, boolean active) {
            if (active) {
                float pulse = (breathPhase * 2f) % 1f;
                fillPaint.setStyle(Paint.Style.FILL);
                fillPaint.setColor(Color.argb((int) ((1f - pulse) * 75), Color.red(color), Color.green(color), Color.blue(color)));
                canvas.drawCircle(cx, cy, (6.5f + pulse * 5f) * u, fillPaint);
            }
            strokePaint.setStrokeWidth(1.6f * u);
            strokePaint.setColor(color);
            if (isMic) {
                rect.set(cx - 2.6f * u, cy - 5.5f * u, cx + 2.6f * u, cy + 1.5f * u);
                canvas.drawRoundRect(rect, 2.6f * u, 2.6f * u, strokePaint);
                rect.set(cx - 5f * u, cy - 2f * u, cx + 5f * u, cy + 4.5f * u);
                canvas.drawArc(rect, 15f, 150f, false, strokePaint);
                canvas.drawLine(cx, cy + 4.5f * u, cx, cy + 6.8f * u, strokePaint);
            } else {
                path.reset();
                path.moveTo(cx - 5.5f * u, cy - 2f * u);
                path.lineTo(cx - 2.5f * u, cy - 2f * u);
                path.lineTo(cx + 1.2f * u, cy - 5f * u);
                path.lineTo(cx + 1.2f * u, cy + 5f * u);
                path.lineTo(cx - 2.5f * u, cy + 2f * u);
                path.lineTo(cx - 5.5f * u, cy + 2f * u);
                path.close();
                canvas.drawPath(path, strokePaint);
                rect.set(cx + 1.8f * u, cy - 3.8f * u, cx + 6.2f * u, cy + 3.8f * u);
                canvas.drawArc(rect, -50f, 100f, false, strokePaint);
            }
        }
    }

    /**
     * Scale-aware animated Aurora Glass vector icon tailored to each route method & action option.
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
            float minDim = Math.min(w, h);
            float r = minDim * 0.45f;
            float u = minDim / 36f; // Auto-scales cleanly from 24dp up to 44dp

            int bgAlpha = badgeState == BADGE_ACTIVE ? (dark ? 78 : 42) : (dark ? 44 : 24);
            fillPaint.setStyle(Paint.Style.FILL);
            fillPaint.setColor(Color.argb(bgAlpha, Color.red(accent), Color.green(accent), Color.blue(accent)));
            rect.set(cx - r, cy - r, cx + r, cy + r);
            canvas.drawRoundRect(rect, r * 0.62f, r * 0.62f, fillPaint);

            strokePaint.setStrokeWidth(Math.max(1f * d, 1.15f * u));
            strokePaint.setColor(Color.argb(badgeState == BADGE_ACTIVE ? 210 : (dark ? 95 : 75),
                    Color.red(accent), Color.green(accent), Color.blue(accent)));
            canvas.drawRoundRect(rect, r * 0.62f, r * 0.62f, strokePaint);

            if (badgeState == BADGE_ACTIVE) {
                strokePaint.setStrokeWidth(Math.max(1.5f * d, 1.9f * u));
                strokePaint.setColor(accent);
                canvas.drawArc(rect, phase * 360f, 110f, false, strokePaint);
            }

            strokePaint.setStrokeWidth(Math.max(1.35f * d, 1.85f * u));
            strokePaint.setColor(accent);
            fillPaint.setColor(accent);

            if (badgeState == BADGE_PASS) {
                path.reset();
                path.moveTo(cx - 5.5f * u, cy + 0.5f * u);
                path.lineTo(cx - 1.5f * u, cy + 4.5f * u);
                path.lineTo(cx + 6f * u, cy - 4.5f * u);
                canvas.drawPath(path, strokePaint);
                return;
            }
            if (badgeState == BADGE_FAIL) {
                canvas.drawLine(cx - 4.8f * u, cy - 4.8f * u, cx + 4.8f * u, cy + 4.8f * u, strokePaint);
                canvas.drawLine(cx + 4.8f * u, cy - 4.8f * u, cx - 4.8f * u, cy + 4.8f * u, strokePaint);
                return;
            }

            float bob = (float) Math.sin(phase * Math.PI * 2.0) * 1.3f * u;
            switch (kind) {
                case ICON_ROUTE_REDIRECT -> {
                    canvas.drawLine(cx - 6 * u, cy - 3 * u, cx + 5 * u, cy - 3 * u, strokePaint);
                    canvas.drawLine(cx + 2 * u, cy - 6 * u, cx + 5.5f * u, cy - 3 * u, strokePaint);
                    canvas.drawLine(cx + 6 * u, cy + 3 * u, cx - 5 * u, cy + 3 * u, strokePaint);
                    canvas.drawLine(cx - 2 * u, cy + 6 * u, cx - 5.5f * u, cy + 3 * u, strokePaint);
                    canvas.drawCircle(cx - 5 * u + (phase * 10 * u), cy - 3 * u, 1.4f * u, fillPaint);
                }
                case ICON_ROUTE_AM_TX -> {
                    canvas.drawLine(cx, cy + 6 * u, cx, cy - 5 * u + bob * 0.5f, strokePaint);
                    canvas.drawLine(cx - 4 * u, cy - 1.5f * u + bob * 0.5f, cx, cy - 5.5f * u + bob * 0.5f, strokePaint);
                    canvas.drawLine(cx + 4 * u, cy - 1.5f * u + bob * 0.5f, cx, cy - 5.5f * u + bob * 0.5f, strokePaint);
                    canvas.drawLine(cx - 5 * u, cy + 6 * u, cx + 5 * u, cy + 6 * u, strokePaint);
                }
                case ICON_ROUTE_SCREENING -> {
                    path.reset();
                    path.moveTo(cx, cy - 7 * u);
                    path.lineTo(cx + 6 * u, cy - 4 * u);
                    path.lineTo(cx + 6 * u, cy + 1 * u);
                    path.quadTo(cx + 6 * u, cy + 6 * u, cx, cy + 7.5f * u);
                    path.quadTo(cx - 6 * u, cy + 6 * u, cx - 6 * u, cy + 1 * u);
                    path.lineTo(cx - 6 * u, cy - 4 * u);
                    path.close();
                    canvas.drawPath(path, strokePaint);
                    canvas.drawCircle(cx, cy, (1.8f + Math.abs(bob) * 0.4f) * u, fillPaint);
                }
                case ICON_ROUTE_AM_FULL -> {
                    for (int i = -1; i <= 1; i++) {
                        float wv = 0.5f + 0.5f * (float) Math.sin(phase * Math.PI * 4.0 + i * 1.4);
                        float lh = (3.5f + 5.5f * wv) * u;
                        canvas.drawLine(cx + i * 4.5f * u, cy - lh * 0.5f, cx + i * 4.5f * u, cy + lh * 0.5f, strokePaint);
                    }
                }
                case ICON_ROUTE_SCREEN_AM -> {
                    path.reset();
                    path.moveTo(cx, cy - 7 * u);
                    path.lineTo(cx + 7 * u, cy);
                    path.lineTo(cx, cy + 7 * u);
                    path.lineTo(cx - 7 * u, cy);
                    path.close();
                    canvas.drawPath(path, strokePaint);
                    canvas.drawCircle(cx, cy, (2.0f + Math.abs(bob) * 0.35f) * u, fillPaint);
                }
                case ICON_ROUTE_TEL_RX -> {
                    canvas.drawCircle(cx, cy + 3 * u, 2f * u, fillPaint);
                    rect.set(cx - 5 * u, cy - 5 * u, cx + 5 * u, cy + 5 * u);
                    canvas.drawArc(rect, 210f, 120f, false, strokePaint);
                    rect.set(cx - 8 * u, cy - 8 * u, cx + 8 * u, cy + 8 * u);
                    strokePaint.setAlpha((int) (130 + 110 * Math.abs(Math.sin(phase * Math.PI * 2.0))));
                    canvas.drawArc(rect, 215f, 110f, false, strokePaint);
                    strokePaint.setAlpha(255);
                }
                case ICON_ROUTE_DIRECT -> {
                    path.reset();
                    path.moveTo(cx + 1.5f * u, cy - 7 * u);
                    path.lineTo(cx - 4.5f * u, cy + 0.5f * u);
                    path.lineTo(cx + 0.5f * u, cy + 0.5f * u);
                    path.lineTo(cx - 1.5f * u, cy + 7 * u);
                    path.lineTo(cx + 4.5f * u, cy - 0.5f * u);
                    path.lineTo(cx - 0.5f * u, cy - 0.5f * u);
                    path.close();
                    canvas.drawPath(path, strokePaint);
                }
                case ICON_ROUTE_SAMSUNG -> {
                    rect.set(cx - 5 * u, cy - 5 * u, cx + 5 * u, cy + 5 * u);
                    canvas.drawRoundRect(rect, 2f * u, 2f * u, strokePaint);
                    canvas.drawCircle(cx, cy, (1.6f + Math.abs(bob) * 0.3f) * u, fillPaint);
                }
                case ICON_RESET -> {
                    rect.set(cx - 6 * u, cy - 6 * u, cx + 6 * u, cy + 6 * u);
                    canvas.save();
                    canvas.rotate(-phase * 180f, cx, cy);
                    canvas.drawArc(rect, 30f, 270f, false, strokePaint);
                    canvas.restore();
                }
                case ICON_SMART_AUTO -> {
                    // Animated sparkle + orbit ring for Smart Automatic mode
                    rect.set(cx - 6.5f * u, cy - 6.5f * u, cx + 6.5f * u, cy + 6.5f * u);
                    canvas.save();
                    canvas.rotate(phase * 360f, cx, cy);
                    canvas.drawArc(rect, 0f, 120f, false, strokePaint);
                    canvas.drawArc(rect, 180f, 120f, false, strokePaint);
                    canvas.restore();
                    float sr = 3.4f * u;
                    path.reset();
                    path.moveTo(cx, cy - sr);
                    path.lineTo(cx + sr * 0.35f, cy - sr * 0.35f);
                    path.lineTo(cx + sr, cy);
                    path.lineTo(cx + sr * 0.35f, cy + sr * 0.35f);
                    path.lineTo(cx, cy + sr);
                    path.lineTo(cx - sr * 0.35f, cy + sr * 0.35f);
                    path.lineTo(cx - sr, cy);
                    path.lineTo(cx - sr * 0.35f, cy - sr * 0.35f);
                    path.close();
                    canvas.drawPath(path, fillPaint);
                }
                case ICON_MANUAL_PICK -> {
                    // Animated dual sliders for Manual selection mode
                    canvas.drawLine(cx - 6 * u, cy - 3 * u, cx + 6 * u, cy - 3 * u, strokePaint);
                    canvas.drawLine(cx - 6 * u, cy + 3 * u, cx + 6 * u, cy + 3 * u, strokePaint);
                    canvas.drawCircle(cx + bob * 1.4f, cy - 3 * u, 2.3f * u, fillPaint);
                    canvas.drawCircle(cx - bob * 1.4f, cy + 3 * u, 2.3f * u, fillPaint);
                }
                case ICON_CONFIRM -> {
                    path.reset();
                    path.moveTo(cx - 5.5f * u, cy + 0.5f * u);
                    path.lineTo(cx - 1.5f * u, cy + 4.5f * u);
                    path.lineTo(cx + 6f * u, cy - 4.5f * u);
                    canvas.drawPath(path, strokePaint);
                }
                case ICON_SKIP_LEAK -> {
                    canvas.drawLine(cx - 4 * u, cy - 4.5f * u, cx + 1.5f * u, cy, strokePaint);
                    canvas.drawLine(cx - 4 * u, cy + 4.5f * u, cx + 1.5f * u, cy, strokePaint);
                    canvas.drawLine(cx + 4.5f * u, cy - 4.5f * u, cx + 4.5f * u, cy + 4.5f * u, strokePaint);
                }
                case ICON_STOP_SAVE -> {
                    rect.set(cx - 4.8f * u, cy - 4.8f * u, cx + 4.8f * u, cy + 4.8f * u);
                    canvas.drawRoundRect(rect, 1.8f * u, 1.8f * u, strokePaint);
                }
                default -> {
                    for (int i = -1; i <= 1; i++) {
                        float wv = 0.5f + 0.5f * (float) Math.sin(phase * Math.PI * 4.0 + i);
                        float lh = (4f + 6f * wv) * u;
                        canvas.drawLine(cx + i * 4.5f * u, cy - lh * 0.5f, cx + i * 4.5f * u, cy + lh * 0.5f, strokePaint);
                    }
                }
            }
        }
    }
}
