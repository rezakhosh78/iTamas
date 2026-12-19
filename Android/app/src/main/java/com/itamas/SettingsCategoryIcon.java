package com.itamas;

import android.animation.ValueAnimator;
import android.content.Context;
import android.graphics.Canvas;
import android.view.animation.LinearInterpolator;
import android.graphics.Color;
import android.graphics.LinearGradient;
import android.graphics.Paint;
import android.graphics.Path;
import android.graphics.RectF;
import android.graphics.Shader;
import android.view.View;

/** Modern gradient squircle icons tailored for each Settings category. */
public final class SettingsCategoryIcon extends View {
    private static final String[] DESCRIPTIONS = {
            "Connections", "Calls and Audio", "Messages",
            "Agent and Permissions", "Remote Server",
            "System health", "Diagnostics", "Setup guide", "App updates",
            "Donate", "Support", "About", "GitHub", "Website"
    };

    private static final int[][] GRADIENTS = {
            {Color.rgb(56, 189, 248), Color.rgb(37, 99, 235)},   // 0: Connections (Sky -> Cobalt)
            {Color.rgb(52, 211, 153), Color.rgb(5, 150, 105)},   // 1: Calls & Audio (Mint -> Emerald)
            {Color.rgb(251, 113, 133), Color.rgb(225, 29, 72)},  // 2: Messages (Coral -> Rose)
            {Color.rgb(167, 139, 250), Color.rgb(109, 40, 217)}, // 3: Agent & Permissions (Lavender -> Violet)
            {Color.rgb(34, 211, 238), Color.rgb(37, 99, 235)},   // 4: Remote Server (Cyan -> Cobalt)
            {Color.rgb(251, 191, 36), Color.rgb(234, 88, 12)},   // 5: System Health (Amber -> Sunset Orange)
            {Color.rgb(96, 165, 250), Color.rgb(79, 70, 229)},   // 6: Diagnostics (Periwinkle -> Indigo)
            {Color.rgb(45, 212, 191), Color.rgb(13, 148, 136)},  // 7: Setup Guide (Aqua -> Deep Teal)
            {Color.rgb(56, 189, 248), Color.rgb(79, 70, 229)},   // 8: App Updates (Sky -> Royal Indigo)
            {Color.rgb(251, 113, 133), Color.rgb(219, 39, 119)}, // 9: Donate (Coral -> Magenta Rose)
            {Color.rgb(56, 189, 248), Color.rgb(2, 132, 199)},   // 10: Telegram Support (Sky -> Deep Azure)
            {Color.rgb(129, 140, 248), Color.rgb(79, 70, 229)},  // 11: About (Indigo Glow -> Royal)
            {Color.rgb(71, 85, 105), Color.rgb(30, 41, 59)},     // 12: GitHub (Slate -> Obsidian)
            {Color.rgb(45, 212, 191), Color.rgb(2, 132, 199)}    // 13: Website (Aqua -> Ocean)
    };

    private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint sheenPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Paint borderPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Path path = new Path();
    private final RectF tileRect = new RectF(1.5f, 1.5f, 46.5f, 46.5f);
    private final RectF arcRect = new RectF();
    private final int category;
    private final int startColor;
    private final int endColor;
    private final Paint shimmerPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Path clipTilePath = new Path();
    private LinearGradient tileGradient;
    private LinearGradient sheenGradient;
    private ValueAnimator animator;
    private float phase;

    public SettingsCategoryIcon(Context context, int category, int color) {
        super(context);
        this.category = category;
        if (category >= 0 && category < GRADIENTS.length) {
            this.startColor = GRADIENTS[category][0];
            this.endColor = GRADIENTS[category][1];
            setContentDescription(DESCRIPTIONS[category]);
        } else {
            this.startColor = color;
            this.endColor = color;
            setContentDescription("Settings");
        }
        borderPaint.setStyle(Paint.Style.STROKE);
        borderPaint.setStrokeWidth(1.1f);
        borderPaint.setColor(Color.argb(72, 255, 255, 255));
    }

    @Override protected void onAttachedToWindow() {
        super.onAttachedToWindow();
        if (!ValueAnimator.areAnimatorsEnabled()) return;
        if (animator != null) animator.cancel();
        animator = ValueAnimator.ofFloat(0f, 1f);
        animator.setDuration(4200);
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
        float scale = Math.min(w, h) / 48f;
        canvas.save();
        canvas.translate((w - 48f * scale) / 2f, (h - 48f * scale) / 2f);
        canvas.scale(scale, scale);

        if (tileGradient == null) {
            tileGradient = new LinearGradient(1.5f, 1.5f, 46.5f, 46.5f,
                    startColor, endColor, Shader.TileMode.CLAMP);
            sheenGradient = new LinearGradient(24f, 1.5f, 24f, 28f,
                    Color.argb(68, 255, 255, 255), Color.TRANSPARENT, Shader.TileMode.CLAMP);
        }

        // 1. Vibrant gradient squircle background
        paint.reset();
        paint.setAntiAlias(true);
        paint.setStyle(Paint.Style.FILL);
        paint.setShader(tileGradient);
        canvas.drawRoundRect(tileRect, 14.5f, 14.5f, paint);
        paint.setShader(null);

        // 2. Subtle top specular glass sheen + diagonal light shimmer sweep + crisp border
        float localPhase = (phase + (category * 0.13f)) % 1f;
        sheenPaint.setStyle(Paint.Style.FILL);
        sheenPaint.setShader(sheenGradient);
        canvas.drawRoundRect(tileRect, 14.5f, 14.5f, sheenPaint);

        if (localPhase < 0.34f) {
            float t = localPhase / 0.34f;
            float sx = -18f + 84f * t;
            int shSave = canvas.save();
            clipTilePath.reset();
            clipTilePath.addRoundRect(tileRect, 14.5f, 14.5f, Path.Direction.CW);
            canvas.clipPath(clipTilePath);
            shimmerPaint.setStyle(Paint.Style.FILL);
            shimmerPaint.setShader(new LinearGradient(sx, 0f, sx + 18f, 48f,
                    new int[]{Color.TRANSPARENT, Color.argb(66, 255, 255, 255), Color.TRANSPARENT},
                    new float[]{0f, 0.5f, 1f}, Shader.TileMode.CLAMP));
            canvas.drawRect(tileRect, shimmerPaint);
            shimmerPaint.setShader(null);
            canvas.restoreToCount(shSave);
        }
        canvas.drawRoundRect(tileRect, 14.5f, 14.5f, borderPaint);

        // 3. Organic breathing white vector glyph per section
        double breathWave = Math.sin(localPhase * Math.PI * 2.0);
        float glyphScale = 1.0f + (float) breathWave * 0.032f;
        float glyphFloatY = (float) Math.cos(localPhase * Math.PI * 2.0) * 0.55f;

        // Subtle luminous halo behind glyph
        paint.reset();
        paint.setAntiAlias(true);
        paint.setStyle(Paint.Style.FILL);
        paint.setColor(Color.argb((int) (26 + 18 * (0.5 + 0.5 * breathWave)), 255, 255, 255));
        canvas.drawCircle(24f, 24f, 13.5f, paint);

        canvas.save();
        canvas.translate(0f, glyphFloatY);
        canvas.scale(glyphScale, glyphScale, 24f, 24f);
        paint.setColor(Color.WHITE);
        paint.setStrokeCap(Paint.Cap.ROUND);
        paint.setStrokeJoin(Paint.Join.ROUND);
        path.reset();

        switch (category) {
            case 0 -> drawConnections(canvas);
            case 1 -> drawCallsAndAudio(canvas);
            case 2 -> drawMessages(canvas);
            case 3 -> drawAgentPermissions(canvas);
            case 4 -> drawAppSupport(canvas);
            case 5 -> drawSystemHealth(canvas);
            case 6 -> drawDiagnostics(canvas);
            case 7 -> drawSetupGuide(canvas);
            case 8 -> drawAppUpdates(canvas);
            case 9 -> drawDonateHeart(canvas);
            case 10 -> drawTelegramSupport(canvas);
            case 11 -> drawAboutInfo(canvas);
            case 12 -> drawGitHubMark(canvas);
            case 13 -> drawWebsiteGlobe(canvas);
            default -> {
                paint.setStyle(Paint.Style.FILL);
                canvas.drawCircle(24f, 24f, 8.5f, paint);
            }
        }
        canvas.restore();
        canvas.restore();
    }

    /** 0: Connections — Symmetric wireless antenna waves & central transmitter node. */
    private void drawConnections(Canvas canvas) {
        paint.setStyle(Paint.Style.STROKE);
        paint.setStrokeWidth(2.6f);
        // Outer arcs (left & right)
        arcRect.set(10.5f, 10.5f, 37.5f, 37.5f);
        paint.setAlpha(185);
        canvas.drawArc(arcRect, 140f, 80f, false, paint);
        canvas.drawArc(arcRect, -40f, 80f, false, paint);
        // Inner arcs (left & right)
        arcRect.set(15.5f, 15.5f, 32.5f, 32.5f);
        paint.setAlpha(245);
        canvas.drawArc(arcRect, 142f, 76f, false, paint);
        canvas.drawArc(arcRect, -38f, 76f, false, paint);
        // Center transmitter node & subtle stand
        paint.setAlpha(255);
        paint.setStyle(Paint.Style.FILL);
        canvas.drawCircle(24f, 23.5f, 3.4f, paint);
        paint.setStyle(Paint.Style.STROKE);
        paint.setStrokeWidth(2.6f);
        canvas.drawLine(24f, 27.5f, 24f, 35.5f, paint);
    }

    /** 1: Calls & Audio — Filled modern handset + live audio wave arcs. */
    private void drawCallsAndAudio(Canvas canvas) {
        paint.setStyle(Paint.Style.FILL);
        paint.setAlpha(255);
        // Smooth filled handset silhouette
        path.moveTo(17.1f, 21.8f);
        path.cubicTo(18.6f, 24.8f, 21.0f, 27.2f, 24.0f, 28.7f);
        path.lineTo(26.3f, 26.4f);
        path.cubicTo(26.7f, 26.0f, 27.2f, 25.9f, 27.6f, 26.1f);
        path.cubicTo(28.8f, 26.5f, 30.1f, 26.7f, 31.4f, 26.7f);
        path.cubicTo(32.1f, 26.7f, 32.6f, 27.2f, 32.6f, 27.9f);
        path.lineTo(32.6f, 31.7f);
        path.cubicTo(32.6f, 32.4f, 32.1f, 33.0f, 31.4f, 33.0f);
        path.cubicTo(21.2f, 33.0f, 12.8f, 24.6f, 12.8f, 14.4f);
        path.cubicTo(12.8f, 13.7f, 13.4f, 13.2f, 14.1f, 13.2f);
        path.lineTo(17.9f, 13.2f);
        path.cubicTo(18.6f, 13.2f, 19.1f, 13.7f, 19.1f, 14.4f);
        path.cubicTo(19.1f, 15.7f, 19.3f, 17.0f, 19.7f, 18.2f);
        path.cubicTo(19.9f, 18.6f, 19.8f, 19.1f, 19.4f, 19.5f);
        path.close();
        canvas.drawPath(path, paint);

        // Audio waves top-right
        paint.setStyle(Paint.Style.STROKE);
        paint.setStrokeWidth(2.4f);
        arcRect.set(22.5f, 12.5f, 33.5f, 23.5f);
        paint.setAlpha(245);
        canvas.drawArc(arcRect, -82f, 74f, false, paint);
        arcRect.set(20.0f, 9.0f, 37.0f, 26.0f);
        paint.setAlpha(175);
        canvas.drawArc(arcRect, -82f, 74f, false, paint);
    }

    /** 2: Messages — Filled modern speech bubble with smooth tail & 3 message dots. */
    private void drawMessages(Canvas canvas) {
        paint.setStyle(Paint.Style.FILL);
        paint.setAlpha(255);
        arcRect.set(11.5f, 12.0f, 36.5f, 32.0f);
        canvas.drawRoundRect(arcRect, 9.5f, 9.5f, paint);
        // Smooth curved speech tail
        path.moveTo(16.0f, 30.0f);
        path.lineTo(13.8f, 36.6f);
        path.quadTo(19.5f, 34.8f, 23.2f, 31.6f);
        path.close();
        canvas.drawPath(path, paint);
        // 3 crisp message dots carved in the tile's accent color
        paint.setColor(endColor);
        paint.setAlpha(220);
        canvas.drawCircle(18.5f, 22.0f, 2.1f, paint);
        canvas.drawCircle(24.0f, 22.0f, 2.1f, paint);
        canvas.drawCircle(29.5f, 22.0f, 2.1f, paint);
    }

    /** 3: Agent & Permissions — Filled security shield with crisp keyhole emblem. */
    private void drawAgentPermissions(Canvas canvas) {
        paint.setStyle(Paint.Style.FILL);
        paint.setAlpha(255);
        path.moveTo(24.0f, 10.5f);
        path.lineTo(35.2f, 14.8f);
        path.lineTo(35.2f, 23.2f);
        path.cubicTo(35.2f, 30.4f, 30.4f, 35.6f, 24.0f, 38.0f);
        path.cubicTo(17.6f, 35.6f, 12.8f, 30.4f, 12.8f, 23.2f);
        path.lineTo(12.8f, 14.8f);
        path.close();
        canvas.drawPath(path, paint);

        // Crisp checkmark inside the shield in rich violet
        paint.setStyle(Paint.Style.STROKE);
        paint.setStrokeWidth(3.0f);
        paint.setColor(endColor);
        paint.setAlpha(235);
        path.reset();
        path.moveTo(18.8f, 24.2f);
        path.lineTo(22.4f, 27.8f);
        path.lineTo(29.6f, 19.8f);
        canvas.drawPath(path, paint);
    }

    /** 4: App & Support — Filled badge with crisp 'i' mark. */
    private void drawAppSupport(Canvas canvas) {
        paint.setStyle(Paint.Style.FILL);
        paint.setAlpha(255);
        canvas.drawCircle(24f, 24f, 12.5f, paint);
        paint.setColor(endColor);
        canvas.drawCircle(24f, 18.2f, 1.9f, paint);
        paint.setStyle(Paint.Style.STROKE);
        paint.setStrokeWidth(3.0f);
        canvas.drawLine(24f, 22.8f, 24f, 30.4f, paint);
    }

    /** 5: System Health — Filled modern heart with crisp ECG pulse waveform. */
    private void drawSystemHealth(Canvas canvas) {
        paint.setStyle(Paint.Style.FILL);
        paint.setAlpha(255);
        path.moveTo(24.0f, 36.2f);
        path.cubicTo(14.5f, 29.8f, 10.8f, 24.4f, 10.8f, 19.2f);
        path.cubicTo(10.8f, 14.5f, 14.4f, 11.4f, 18.4f, 11.4f);
        path.cubicTo(20.9f, 11.4f, 22.9f, 12.7f, 24.0f, 14.6f);
        path.cubicTo(25.1f, 12.7f, 27.1f, 11.4f, 29.6f, 11.4f);
        path.cubicTo(33.6f, 11.4f, 37.2f, 14.5f, 37.2f, 19.2f);
        path.cubicTo(37.2f, 24.4f, 33.5f, 29.8f, 24.0f, 36.2f);
        path.close();
        canvas.drawPath(path, paint);

        // ECG pulse line across the heart
        paint.setStyle(Paint.Style.STROKE);
        paint.setStrokeWidth(2.4f);
        paint.setColor(endColor);
        paint.setAlpha(235);
        path.reset();
        path.moveTo(13.6f, 23.0f);
        path.lineTo(18.6f, 23.0f);
        path.lineTo(21.2f, 17.8f);
        path.lineTo(24.6f, 28.0f);
        path.lineTo(27.4f, 21.6f);
        path.lineTo(29.4f, 23.0f);
        path.lineTo(34.4f, 23.0f);
        canvas.drawPath(path, paint);
    }

    /** 6: Diagnostics — Sleek diagnostic terminal / logs window with >_ prompt. */
    private void drawDiagnostics(Canvas canvas) {
        paint.setStyle(Paint.Style.FILL);
        paint.setAlpha(255);
        arcRect.set(10.5f, 12.5f, 37.5f, 35.5f);
        canvas.drawRoundRect(arcRect, 6.2f, 6.2f, paint);

        // Top subtle header divider
        paint.setColor(endColor);
        paint.setAlpha(80);
        canvas.drawRect(10.5f, 17.5f, 37.5f, 18.7f, paint);

        // Prompt chevron '>' and log line '_'
        paint.setAlpha(240);
        paint.setStyle(Paint.Style.STROKE);
        paint.setStrokeWidth(2.5f);
        path.moveTo(15.2f, 22.8f);
        path.lineTo(19.6f, 26.2f);
        path.lineTo(15.2f, 29.6f);
        canvas.drawPath(path, paint);
        canvas.drawLine(22.8f, 29.6f, 32.0f, 29.6f, paint);
        paint.setAlpha(155);
        canvas.drawLine(22.8f, 24.2f, 29.4f, 24.2f, paint);
    }

    /** 7: Setup Guide — Filled modern checklist card with bold check & steps. */
    private void drawSetupGuide(Canvas canvas) {
        paint.setStyle(Paint.Style.FILL);
        paint.setAlpha(255);
        // Clipboard body
        arcRect.set(12.5f, 13.0f, 35.5f, 37.5f);
        canvas.drawRoundRect(arcRect, 5.5f, 5.5f, paint);
        // Top clip pill
        arcRect.set(18.5f, 9.8f, 29.5f, 15.2f);
        canvas.drawRoundRect(arcRect, 2.7f, 2.7f, paint);

        // Step rows inside the clipboard
        paint.setColor(endColor);
        paint.setStyle(Paint.Style.STROKE);
        paint.setStrokeWidth(2.3f);
        // Row 1 check + line
        path.moveTo(16.2f, 21.2f);
        path.lineTo(18.0f, 23.0f);
        path.lineTo(21.2f, 19.4f);
        canvas.drawPath(path, paint);
        canvas.drawLine(24.2f, 21.2f, 31.4f, 21.2f, paint);
        // Row 2 check + line
        path.reset();
        path.moveTo(16.2f, 29.4f);
        path.lineTo(18.0f, 31.2f);
        path.lineTo(21.2f, 27.6f);
        canvas.drawPath(path, paint);
        paint.setAlpha(185);
        canvas.drawLine(24.2f, 29.4f, 31.4f, 29.4f, paint);
    }

    /** 8: App Updates — Modern filled cloud with bold download arrow inside. */
    private void drawAppUpdates(Canvas canvas) {
        paint.setStyle(Paint.Style.FILL);
        paint.setAlpha(255);
        // Cloud silhouette (overlapping circles + flat bottom pill)
        canvas.drawCircle(17.5f, 24.5f, 6.2f, paint);
        canvas.drawCircle(24.2f, 19.5f, 7.6f, paint);
        canvas.drawCircle(31.2f, 24.8f, 5.8f, paint);
        arcRect.set(15.2f, 23.0f, 33.2f, 30.7f);
        canvas.drawRoundRect(arcRect, 3.8f, 3.8f, paint);

        // Bold downward arrow extending below cloud
        paint.setColor(endColor);
        paint.setStyle(Paint.Style.STROKE);
        paint.setStrokeWidth(2.7f);
        canvas.drawLine(24.0f, 19.5f, 24.0f, 29.2f, paint);
        path.moveTo(19.8f, 25.4f);
        path.lineTo(24.0f, 29.6f);
        path.lineTo(28.2f, 25.4f);
        canvas.drawPath(path, paint);

        // Clean white tray line under cloud
        paint.setColor(Color.WHITE);
        paint.setAlpha(225);
        paint.setStrokeWidth(2.6f);
        canvas.drawLine(16.5f, 35.2f, 31.5f, 35.2f, paint);
    }

    /** 9: Donation — Filled vector heart icon. */
    private void drawDonateHeart(Canvas canvas) {
        paint.setStyle(Paint.Style.FILL);
        paint.setAlpha(255);
        path.moveTo(24.0f, 34.8f);
        path.cubicTo(15.5f, 28.6f, 12.2f, 23.8f, 12.2f, 19.6f);
        path.cubicTo(12.2f, 15.8f, 15.1f, 13.4f, 18.6f, 13.4f);
        path.cubicTo(21.0f, 13.4f, 22.9f, 14.7f, 24.0f, 16.6f);
        path.cubicTo(25.1f, 14.7f, 27.0f, 13.4f, 29.4f, 13.4f);
        path.cubicTo(32.9f, 13.4f, 35.8f, 15.8f, 35.8f, 19.6f);
        path.cubicTo(35.8f, 23.8f, 32.5f, 28.6f, 24.0f, 34.8f);
        path.close();
        canvas.drawPath(path, paint);
    }

    /** 10: Telegram Support — Crisp vector paper plane. */
    private void drawTelegramSupport(Canvas canvas) {
        paint.setStyle(Paint.Style.FILL);
        paint.setAlpha(255);
        path.moveTo(35.0f, 14.5f);
        path.lineTo(13.0f, 23.2f);
        path.lineTo(20.6f, 26.2f);
        path.lineTo(31.2f, 18.6f);
        path.lineTo(23.5f, 27.6f);
        path.lineTo(29.8f, 33.4f);
        path.close();
        canvas.drawPath(path, paint);
        path.reset();
        path.moveTo(21.2f, 27.6f);
        path.lineTo(22.0f, 33.5f);
        path.lineTo(25.4f, 30.0f);
        path.close();
        paint.setAlpha(185);
        canvas.drawPath(path, paint);
    }

    /** 11: About — Crisp vector info circle with "i". */
    private void drawAboutInfo(Canvas canvas) {
        paint.setStyle(Paint.Style.STROKE);
        paint.setStrokeWidth(2.6f);
        paint.setAlpha(255);
        canvas.drawCircle(24.0f, 24.0f, 11.2f, paint);
        paint.setStyle(Paint.Style.FILL);
        canvas.drawCircle(24.0f, 18.5f, 1.7f, paint);
        arcRect.set(22.6f, 22.0f, 25.4f, 30.2f);
        canvas.drawRoundRect(arcRect, 1.4f, 1.4f, paint);
    }

    /** 12: GitHub — Crisp minimal Octocat mark silhouette. */
    private void drawGitHubMark(Canvas canvas) {
        paint.setStyle(Paint.Style.FILL);
        paint.setAlpha(255);
        canvas.drawOval(14.8f, 15.8f, 33.2f, 29.8f, paint);
        path.moveTo(16.6f, 20.0f);
        path.lineTo(15.6f, 13.6f);
        path.lineTo(21.4f, 16.4f);
        path.close();
        canvas.drawPath(path, paint);
        path.reset();
        path.moveTo(31.4f, 20.0f);
        path.lineTo(32.4f, 13.6f);
        path.lineTo(26.6f, 16.4f);
        path.close();
        canvas.drawPath(path, paint);
        arcRect.set(19.6f, 27.6f, 28.4f, 35.4f);
        canvas.drawRoundRect(arcRect, 3.2f, 3.2f, paint);
        paint.setStyle(Paint.Style.STROKE);
        paint.setStrokeWidth(2.4f);
        path.reset();
        path.moveTo(19.8f, 32.0f);
        path.cubicTo(16.2f, 32.2f, 15.6f, 29.6f, 13.8f, 29.4f);
        canvas.drawPath(path, paint);
    }

    /** 13: Official Website — Crisp vector globe. */
    private void drawWebsiteGlobe(Canvas canvas) {
        paint.setStyle(Paint.Style.STROKE);
        paint.setStrokeWidth(2.2f);
        paint.setAlpha(255);
        canvas.drawCircle(24.0f, 24.0f, 11.2f, paint);
        arcRect.set(18.6f, 12.8f, 29.4f, 35.2f);
        canvas.drawOval(arcRect, paint);
        canvas.drawLine(13.2f, 20.4f, 34.8f, 20.4f, paint);
        canvas.drawLine(13.2f, 27.6f, 34.8f, 27.6f, paint);
    }
}
