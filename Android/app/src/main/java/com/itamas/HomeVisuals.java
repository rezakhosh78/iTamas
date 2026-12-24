package com.itamas;

import android.animation.ValueAnimator;
import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.ColorFilter;
import android.graphics.LinearGradient;
import android.graphics.Outline;
import android.graphics.PixelFormat;
import android.graphics.Rect;
import android.graphics.drawable.Drawable;
import android.graphics.Paint;
import android.graphics.Path;
import android.graphics.RadialGradient;
import android.graphics.RectF;
import android.graphics.Shader;
import android.view.View;
import android.view.animation.LinearInterpolator;
import android.widget.FrameLayout;
import android.widget.ImageView;
import android.widget.TextView;

/**
 * Modern, animated vector & glassmorphic UI primitives for the iTamas Android Home screen.
 * All animators cleanly start on attach and cancel on detach.
 */
public final class HomeVisuals {
    private HomeVisuals() {}

    /** Animated Aurora Glass hero container whose ambient glow orbs react live to bridge state. */
    public static final class AuroraHeroContainer extends FrameLayout {
        private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint strokePaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Path clipPath = new Path();
        private final RectF boundsRect = new RectF();
        private final boolean dark;
        private int mode = BridgeAnimationView.OFFLINE;
        private int transport = BridgeAnimationView.TRANSPORT_NONE;
        private float phase;
        private ValueAnimator animator;

        public AuroraHeroContainer(Context context, boolean dark) {
            super(context);
            this.dark = dark;
            setWillNotDraw(false);
            setClipChildren(true);
            setClipToPadding(false);
        }

        public void setMode(int next) {
            if (mode == next) return;
            mode = next;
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
            animator.setDuration(6800);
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
            if (w <= 0 || h <= 0) { super.onDraw(canvas); return; }
            float radius = 28 * d;
            boundsRect.set(0, 0, w, h);
            clipPath.reset();
            clipPath.addRoundRect(boundsRect, radius, radius, Path.Direction.CW);

            int save = canvas.save();
            canvas.clipPath(clipPath);

            // Base sleek gradient surface
            int bgTop = dark ? Color.rgb(18, 24, 38) : Color.WHITE;
            int bgBot = dark ? Color.rgb(11, 15, 25) : Color.rgb(240, 247, 255);
            paint.setStyle(Paint.Style.FILL);
            paint.setAlpha(255);
            paint.setShader(new LinearGradient(0, 0, w, h, bgTop, bgBot, Shader.TileMode.CLAMP));
            canvas.drawRect(boundsRect, paint);
            paint.setShader(null);

            // State-reactive & transport-reactive aurora colors
            int c1, c2, c3;
            if (mode == BridgeAnimationView.CONNECTED) {
                if (transport == BridgeAnimationView.TRANSPORT_REMOTE) {
                    c1 = Color.rgb(59, 130, 246);  // Electric Blue
                    c2 = Color.rgb(139, 92, 246);  // Violet
                    c3 = Color.rgb(14, 165, 233);  // Sky
                } else if (transport == BridgeAnimationView.TRANSPORT_DUAL) {
                    c1 = Color.rgb(16, 185, 129);  // Emerald
                    c2 = Color.rgb(59, 130, 246);  // Blue
                    c3 = Color.rgb(139, 92, 246);  // Violet
                } else if (transport == BridgeAnimationView.TRANSPORT_WIFI) {
                    c1 = Color.rgb(6, 182, 212);   // Cyan
                    c2 = Color.rgb(16, 185, 129);  // Emerald
                    c3 = Color.rgb(56, 189, 248);  // Sky
                } else {
                    c1 = Color.rgb(16, 185, 129);  // Emerald
                    c2 = Color.rgb(6, 182, 212);   // Cyan
                    c3 = Color.rgb(56, 189, 248);  // Sky
                }
            } else if (mode == BridgeAnimationView.CONNECTING) {
                c1 = Color.rgb(245, 158, 11);  // Amber
                c2 = Color.rgb(99, 102, 241);  // Indigo
                c3 = Color.rgb(56, 189, 248);  // Sky
            } else if (mode == BridgeAnimationView.BLUETOOTH_OFF) {
                c1 = Color.rgb(244, 63, 94);   // Rose
                c2 = Color.rgb(249, 115, 22);  // Orange
                c3 = Color.rgb(139, 92, 246);  // Violet
            } else {
                c1 = Color.rgb(56, 189, 248);  // Soft Sky
                c2 = Color.rgb(99, 102, 241);  // Soft Indigo
                c3 = Color.rgb(20, 184, 166);  // Teal
            }

            double angle = phase * Math.PI * 2.0;
            float orb1X = w * (0.20f + 0.14f * (float) Math.cos(angle));
            float orb1Y = h * (0.18f + 0.09f * (float) Math.sin(angle));
            float orb2X = w * (0.82f + 0.12f * (float) Math.sin(angle + 1.1));
            float orb2Y = h * (0.24f + 0.11f * (float) Math.cos(angle + 1.1));
            float orb3X = w * (0.50f + 0.18f * (float) Math.cos(angle * 0.5 + 2.4));
            float orb3Y = h * (0.86f + 0.07f * (float) Math.sin(angle));

            int a1 = dark ? (mode == BridgeAnimationView.CONNECTED ? 68 : 48) : (mode == BridgeAnimationView.CONNECTED ? 42 : 28);
            int a2 = dark ? (mode == BridgeAnimationView.CONNECTED ? 62 : 44) : (mode == BridgeAnimationView.CONNECTED ? 38 : 26);
            int a3 = dark ? 38 : 22;

            drawOrb(canvas, orb1X, orb1Y, w * 0.54f, c1, a1);
            drawOrb(canvas, orb2X, orb2Y, w * 0.50f, c2, a2);
            drawOrb(canvas, orb3X, orb3Y, w * 0.46f, c3, a3);

            // Subtle dot-matrix grid accent in top half
            paint.setColor(dark ? Color.argb(18, 255, 255, 255) : Color.argb(18, 15, 23, 42));
            float step = 18 * d;
            for (float gx = step; gx < w - step * 0.5f; gx += step) {
                for (float gy = step; gy < h * 0.48f; gy += step) {
                    canvas.drawCircle(gx, gy, 1.0f * d, paint);
                }
            }

            // Soft top glass sheen reflection
            paint.setAlpha(255);
            paint.setShader(new LinearGradient(0, 0, 0, h * 0.28f,
                    dark ? Color.argb(26, 255, 255, 255) : Color.argb(135, 255, 255, 255),
                    Color.TRANSPARENT, Shader.TileMode.CLAMP));
            canvas.drawRect(0, 0, w, h * 0.28f, paint);
            paint.setShader(null);

            canvas.restoreToCount(save);

            // Luminous gradient border stroke
            float sw = 1.15f * d;
            RectF strokeRect = new RectF(sw / 2f, sw / 2f, w - sw / 2f, h - sw / 2f);
            strokePaint.setStyle(Paint.Style.STROKE);
            strokePaint.setStrokeWidth(sw);
            strokePaint.setShader(new LinearGradient(0, 0, w, h,
                    Color.argb(dark ? 115 : 155, Color.red(c1), Color.green(c1), Color.blue(c1)),
                    Color.argb(dark ? 75 : 120, Color.red(c2), Color.green(c2), Color.blue(c2)),
                    Shader.TileMode.CLAMP));
            canvas.drawRoundRect(strokeRect, radius, radius, strokePaint);
            strokePaint.setShader(null);

            super.onDraw(canvas);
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

    /** Breathing live status orb with expanding sonar ring when running/active. */
    public static final class LiveStatusOrbView extends View {
        private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private int color = Color.rgb(16, 185, 129);
        private boolean active;
        private float phase;
        private ValueAnimator animator;

        public LiveStatusOrbView(Context context) {
            super(context);
            setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
        }

        public void setState(boolean isActive, int orbColor) {
            boolean changed = (active != isActive) || (color != orbColor);
            active = isActive;
            color = orbColor;
            if (isAttachedToWindow()) {
                if (active) startPulse();
                else stopPulse();
            }
            if (changed) invalidate();
        }

        @Override protected void onAttachedToWindow() {
            super.onAttachedToWindow();
            if (active) startPulse();
        }

        @Override protected void onDetachedFromWindow() {
            stopPulse();
            super.onDetachedFromWindow();
        }

        private void startPulse() {
            if (!ValueAnimator.areAnimatorsEnabled() || animator != null) return;
            animator = ValueAnimator.ofFloat(0f, 1f);
            animator.setDuration(1650);
            animator.setInterpolator(new LinearInterpolator());
            animator.setRepeatCount(ValueAnimator.INFINITE);
            animator.addUpdateListener(a -> {
                phase = (float) a.getAnimatedValue();
                invalidate();
            });
            animator.start();
        }

        private void stopPulse() {
            if (animator != null) { animator.cancel(); animator = null; }
            phase = 0f;
        }

        @Override protected void onDraw(Canvas canvas) {
            float w = getWidth(), h = getHeight();
            if (w <= 0 || h <= 0) return;
            float cx = w / 2f, cy = h / 2f;
            float maxR = Math.min(w, h) * 0.48f;
            float coreR = maxR * 0.46f;
            paint.setStyle(Paint.Style.FILL);
            if (active) {
                float ringR = coreR + (maxR - coreR) * phase;
                int ringAlpha = (int) ((1f - phase) * 145f);
                paint.setColor(Color.argb(Math.max(0, ringAlpha), Color.red(color), Color.green(color), Color.blue(color)));
                canvas.drawCircle(cx, cy, ringR, paint);
            }
            paint.setColor(color);
            canvas.drawCircle(cx, cy, coreR, paint);
        }
    }

    /**
     * Distinctive primary CTA pill button with guaranteed Light & Dark visibility:
     * Renders its rich gradient, glossy diagonal shimmer, pulsing rim, and animated
     * gliding chevron inside a real Drawable background (100% immune to RTL TextView scrollX!).
     */
    public static final class ShimmerActionButton extends TextView {
        private final ShimmerPillDrawable pillDrawable;
        private boolean connectedStyle;
        private boolean showActionBadge = true;
        private float phase;
        private ValueAnimator animator;

        public ShimmerActionButton(Context context) {
            super(context);
            setHorizontallyScrolling(false);
            setTextColor(Color.WHITE);
            setStateListAnimator(null);
            setElevation(0f);
            setClickable(true);
            setFocusable(true);
            pillDrawable = new ShimmerPillDrawable();
            setBackground(pillDrawable);
        }

        public void setConnectedStyle(boolean connected) {
            if (connectedStyle == connected) return;
            connectedStyle = connected;
            pillDrawable.invalidateSelf();
            invalidate();
        }

        public void setShowActionBadge(boolean show) {
            if (showActionBadge == show) return;
            showActionBadge = show;
            pillDrawable.invalidateSelf();
            invalidate();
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
                phase = (float) a.getAnimatedValue();
                pillDrawable.invalidateSelf();
                invalidate();
            });
            animator.start();
        }

        @Override protected void onDetachedFromWindow() {
            if (animator != null) { animator.cancel(); animator = null; }
            super.onDetachedFromWindow();
        }

        private final class ShimmerPillDrawable extends Drawable {
            private final Paint bgPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
            private final Paint sheenPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
            private final Paint badgePaint = new Paint(Paint.ANTI_ALIAS_FLAG);
            private final Paint shimmerPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
            private final Paint borderPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
            private final Paint chevronPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
            private final Path clipPath = new Path();
            private final Path chevronPath = new Path();
            private final RectF rect = new RectF();
            private final RectF strokeRect = new RectF();

            @Override public void draw(Canvas canvas) {
                Rect b = getBounds();
                float w = b.width(), h = b.height();
                if (w <= 0 || h <= 0) return;
                float d = getResources().getDisplayMetrics().density;
                float r = Math.min(20 * d, h / 2f);
                rect.set(b.left, b.top, b.right, b.bottom);

                double tau = phase * Math.PI * 2.0;
                float pulse = (float) (0.5 + 0.5 * Math.sin(tau));

                clipPath.reset();
                clipPath.addRoundRect(rect, r, r, Path.Direction.CW);
                int save = canvas.save();
                canvas.clipPath(clipPath);

                // 1. 100% Opaque, vibrant jewel-tone 3-stop gradient (rich & lively in Light and Dark mode!)
                int[] colors = connectedStyle
                        ? new int[]{Color.rgb(16, 185, 129), Color.rgb(6, 182, 212), Color.rgb(14, 165, 233)}
                        : new int[]{Color.rgb(14, 165, 233), Color.rgb(37, 99, 235), Color.rgb(99, 102, 241)};
                float shift = (float) Math.sin(tau) * (w * 0.14f);
                bgPaint.setStyle(Paint.Style.FILL);
                bgPaint.setAlpha(255);
                bgPaint.setShader(new LinearGradient(
                        rect.left - shift, rect.top, rect.right + shift, rect.bottom,
                        colors, new float[]{0f, 0.50f, 1f}, Shader.TileMode.CLAMP));
                canvas.drawRect(rect, bgPaint);
                bgPaint.setShader(null);

                // 2. Clean top specular highlight for crisp tactile pill depth
                sheenPaint.setStyle(Paint.Style.FILL);
                sheenPaint.setAlpha(255);
                sheenPaint.setShader(new LinearGradient(
                        rect.left, rect.top, rect.left, rect.top + h * 0.45f,
                        Color.argb(62, 255, 255, 255), Color.TRANSPARENT, Shader.TileMode.CLAMP));
                canvas.drawRect(rect.left, rect.top, rect.right, rect.top + h * 0.45f, sheenPaint);
                sheenPaint.setShader(null);

                // 3. Glossy diagonal light shimmer sweep across the pill
                if (phase < 0.50f) {
                    float t = phase / 0.50f;
                    float bandW = Math.max(36 * d, w * 0.42f);
                    float sx = rect.left - bandW + (w + bandW * 2f) * t;
                    shimmerPaint.setStyle(Paint.Style.FILL);
                    shimmerPaint.setAlpha(255);
                    shimmerPaint.setShader(new LinearGradient(
                            sx, rect.top, sx + bandW, rect.bottom * 0.65f,
                            new int[]{Color.TRANSPARENT, Color.argb(92, 255, 255, 255), Color.TRANSPARENT},
                            new float[]{0f, 0.5f, 1f}, Shader.TileMode.CLAMP));
                    canvas.drawRect(rect, shimmerPaint);
                    shimmerPaint.setShader(null);
                }

                // 4. Animated trailing circular arrow badge (dedicated badgePaint so bgPaint stays 100% opaque!)
                if (showActionBadge && w >= 72 * d && h >= 28 * d) {
                    boolean rtl = getLayoutDirection() == View.LAYOUT_DIRECTION_RTL;
                    float badgeR = Math.min(10.5f * d, h * 0.30f);
                    float badgeCx = rtl ? (rect.left + badgeR + 6.5f * d) : (rect.right - badgeR - 6.5f * d);
                    float badgeCy = rect.centerY();

                    badgePaint.setStyle(Paint.Style.FILL);
                    badgePaint.setColor(Color.argb((int) (54 + 26 * pulse), 255, 255, 255));
                    canvas.drawCircle(badgeCx, badgeCy, badgeR, badgePaint);

                    float glide = (float) Math.sin(tau) * 1.9f * d * (rtl ? -1f : 1f);
                    float ax = badgeCx + glide;
                    float arm = badgeR * 0.38f;
                    chevronPath.reset();
                    if (rtl) {
                        chevronPath.moveTo(ax + arm * 0.45f, badgeCy - arm);
                        chevronPath.lineTo(ax - arm * 0.55f, badgeCy);
                        chevronPath.lineTo(ax + arm * 0.45f, badgeCy + arm);
                    } else {
                        chevronPath.moveTo(ax - arm * 0.45f, badgeCy - arm);
                        chevronPath.lineTo(ax + arm * 0.55f, badgeCy);
                        chevronPath.lineTo(ax - arm * 0.45f, badgeCy + arm);
                    }
                    chevronPaint.setStyle(Paint.Style.STROKE);
                    chevronPaint.setStrokeCap(Paint.Cap.ROUND);
                    chevronPaint.setStrokeJoin(Paint.Join.ROUND);
                    chevronPaint.setStrokeWidth(2.0f * d);
                    chevronPaint.setColor(Color.WHITE);
                    canvas.drawPath(chevronPath, chevronPaint);
                }

                // 5. Subtle crisp rim highlight
                borderPaint.setStyle(Paint.Style.STROKE);
                borderPaint.setStrokeWidth(1.1f * d);
                borderPaint.setColor(Color.argb(72, 255, 255, 255));
                strokeRect.set(rect.left + 0.7f * d, rect.top + 0.7f * d, rect.right - 0.7f * d, rect.bottom - 0.7f * d);
                canvas.drawRoundRect(strokeRect, r, r, borderPaint);

                canvas.restoreToCount(save);
            }

            @Override public void getOutline(Outline outline) {
                Rect b = getBounds();
                if (b.width() > 0 && b.height() > 0) {
                    float d = getResources().getDisplayMetrics().density;
                    float r = Math.min(20 * d, b.height() / 2f);
                    outline.setRoundRect(b, r);
                }
            }

            @Override public void setAlpha(int alpha) { }
            @Override public void setColorFilter(ColorFilter colorFilter) { }
            @Override public int getOpacity() { return PixelFormat.TRANSLUCENT; }
        }
    }

    /** Crisp custom Canvas vector icon badges with live animation for Home & SIM cards. */
    public static final class HomeVectorBadgeView extends View {
        public static final int ICON_CALL = 0;
        public static final int ICON_SMS = 1;
        public static final int ICON_AUDIO_BRIDGE = 2;
        public static final int ICON_SYSTEM_ACCESS = 3;
        public static final int ICON_SIM = 4;

        private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint stroke = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final int kind;
        private final boolean dark;
        private int accent;
        private boolean active;
        private float phase;
        private ValueAnimator animator;

        public HomeVectorBadgeView(Context context, int kind, int accent, boolean dark) {
            super(context);
            this.kind = kind;
            this.accent = accent;
            this.dark = dark;
            setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
        }

        public void setActiveState(boolean isActive, int nextAccent) {
            boolean changed = (active != isActive) || (accent != nextAccent);
            active = isActive;
            accent = nextAccent;
            if (isAttachedToWindow()) {
                if (shouldAnimate()) startAnim();
                else stopAnim();
            }
            if (changed) invalidate();
        }

        private boolean shouldAnimate() {
            return active && (kind == ICON_AUDIO_BRIDGE || kind == ICON_SYSTEM_ACCESS
                    || kind == ICON_CALL || kind == ICON_SMS);
        }

        @Override protected void onAttachedToWindow() {
            super.onAttachedToWindow();
            if (shouldAnimate()) startAnim();
        }

        @Override protected void onDetachedFromWindow() {
            stopAnim();
            super.onDetachedFromWindow();
        }

        private void startAnim() {
            if (!ValueAnimator.areAnimatorsEnabled() || animator != null) return;
            animator = ValueAnimator.ofFloat(0f, 1f);
            animator.setDuration(kind == ICON_AUDIO_BRIDGE ? 1200 : (kind == ICON_SMS ? 1600 : 1900));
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
            float w = getWidth(), h = getHeight();
            if (w <= 0 || h <= 0) return;
            float s = Math.min(w, h);
            float cx = w / 2f, cy = h / 2f;
            float r = s * 0.30f;

            // Tinted glass squircle background
            RectF box = new RectF(0, 0, w, h);
            paint.setStyle(Paint.Style.FILL);
            paint.setShader(new LinearGradient(0, 0, w, h,
                    Color.argb(dark ? 58 : 34, Color.red(accent), Color.green(accent), Color.blue(accent)),
                    Color.argb(dark ? 28 : 14, Color.red(accent), Color.green(accent), Color.blue(accent)),
                    Shader.TileMode.CLAMP));
            canvas.drawRoundRect(box, r, r, paint);
            paint.setShader(null);

            stroke.setStyle(Paint.Style.STROKE);
            stroke.setStrokeWidth(Math.max(1f, s * 0.028f));
            stroke.setColor(Color.argb(dark ? 88 : 56, Color.red(accent), Color.green(accent), Color.blue(accent)));
            canvas.drawRoundRect(new RectF(0.8f, 0.8f, w - 0.8f, h - 0.8f), r, r, stroke);

            stroke.setStrokeCap(Paint.Cap.ROUND);
            stroke.setStrokeJoin(Paint.Join.ROUND);
            stroke.setColor(accent);
            paint.setColor(accent);

            if (kind == ICON_AUDIO_BRIDGE) {
                // Live 4-bar equalizer waveform
                float barW = s * 0.075f;
                float gap = s * 0.055f;
                float totalW = 4 * barW + 3 * gap;
                float startX = cx - totalW / 2f;
                float[] baseH = {0.22f, 0.44f, 0.34f, 0.24f};
                for (int i = 0; i < 4; i++) {
                    float hFrac = active
                            ? (0.16f + 0.34f * (0.5f + 0.5f * (float) Math.sin((phase * 2.0 * Math.PI) + i * 1.45)))
                            : baseH[i] * 0.48f;
                    float bh = s * hFrac;
                    float bx = startX + i * (barW + gap);
                    paint.setAlpha(active ? 255 : 175);
                    canvas.drawRoundRect(new RectF(bx, cy - bh / 2f, bx + barW, cy + bh / 2f),
                            barW / 2f, barW / 2f, paint);
                }
                paint.setAlpha(255);
            } else if (kind == ICON_SYSTEM_ACCESS) {
                // Security Shield + Checkmark (or X when disconnected)
                float pulse = active ? (float) (0.5 + 0.5 * Math.sin(phase * 2.0 * Math.PI)) : 0f;
                if (active) {
                    paint.setColor(Color.argb((int) (24 + 28 * pulse), Color.red(accent), Color.green(accent), Color.blue(accent)));
                    canvas.drawCircle(cx, cy, s * (0.31f + 0.05f * pulse), paint);
                    paint.setColor(accent);
                }
                Path shield = new Path();
                float sw = s * 0.22f, sh = s * 0.25f;
                shield.moveTo(cx, cy - sh);
                shield.lineTo(cx + sw, cy - sh * 0.58f);
                shield.lineTo(cx + sw, cy + sh * 0.08f);
                shield.quadTo(cx + sw * 0.92f, cy + sh * 0.72f, cx, cy + sh);
                shield.quadTo(cx - sw * 0.92f, cy + sh * 0.72f, cx - sw, cy + sh * 0.08f);
                shield.lineTo(cx - sw, cy - sh * 0.58f);
                shield.close();
                stroke.setStrokeWidth(s * 0.055f);
                canvas.drawPath(shield, stroke);

                stroke.setStrokeWidth(s * 0.055f);
                if (active) {
                    canvas.drawLine(cx - s * 0.09f, cy + s * 0.01f, cx - s * 0.02f, cy + s * 0.08f, stroke);
                    canvas.drawLine(cx - s * 0.02f, cy + s * 0.08f, cx + s * 0.10f, cy - s * 0.06f, stroke);
                } else {
                    canvas.drawLine(cx - s * 0.07f, cy - s * 0.06f, cx + s * 0.07f, cy + s * 0.08f, stroke);
                    canvas.drawLine(cx + s * 0.07f, cy - s * 0.06f, cx - s * 0.07f, cy + s * 0.08f, stroke);
                }
            } else if (kind == ICON_CALL) {
                // Sculpted flagship Phone Handset silhouette + live acoustic waves & gentle ringing micro-tilt
                float p = active ? (float) (0.5 + 0.5 * Math.sin(phase * 2.0 * Math.PI)) : 0f;
                if (active) {
                    paint.setStyle(Paint.Style.FILL);
                    paint.setColor(Color.argb((int) (22 + 26 * p), Color.red(accent), Color.green(accent), Color.blue(accent)));
                    canvas.drawCircle(cx, cy, s * (0.30f + 0.05f * p), paint);
                    paint.setColor(accent);
                }
                // Classic modern filled phone receiver sculpted in normalized coordinates (-1..1)
                canvas.save();
                float tilt = active ? (float) Math.sin(phase * 4.0 * Math.PI) * 5.5f : 0f;
                canvas.rotate(tilt, cx - s * 0.02f, cy + s * 0.02f);
                Path receiver = new Path();
                float u = s * 0.25f;
                float ox = cx - s * 0.02f, oy = cy + s * 0.02f;
                receiver.moveTo(ox - 0.82f * u, oy - 0.68f * u);
                receiver.cubicTo(ox - 0.94f * u, oy - 0.56f * u, ox - 0.96f * u, oy - 0.22f * u, ox - 0.72f * u, oy + 0.18f * u);
                receiver.cubicTo(ox - 0.42f * u, oy + 0.66f * u, ox + 0.12f * u, oy + 0.94f * u, ox + 0.56f * u, oy + 0.88f * u);
                receiver.cubicTo(ox + 0.72f * u, oy + 0.86f * u, ox + 0.86f * u, oy + 0.70f * u, ox + 0.88f * u, oy + 0.56f * u);
                receiver.cubicTo(ox + 0.90f * u, oy + 0.44f * u, ox + 0.78f * u, oy + 0.34f * u, ox + 0.62f * u, oy + 0.28f * u);
                receiver.cubicTo(ox + 0.46f * u, oy + 0.22f * u, ox + 0.36f * u, oy + 0.24f * u, ox + 0.26f * u, oy + 0.34f * u);
                receiver.cubicTo(ox + 0.18f * u, oy + 0.42f * u, ox + 0.02f * u, oy + 0.36f * u, ox - 0.18f * u, oy + 0.16f * u);
                receiver.cubicTo(ox - 0.38f * u, oy - 0.04f * u, ox - 0.42f * u, oy - 0.18f * u, ox - 0.34f * u, oy - 0.26f * u);
                receiver.cubicTo(ox - 0.24f * u, oy - 0.36f * u, ox - 0.22f * u, oy - 0.46f * u, ox - 0.28f * u, oy - 0.62f * u);
                receiver.cubicTo(ox - 0.34f * u, oy - 0.78f * u, ox - 0.46f * u, oy - 0.90f * u, ox - 0.58f * u, oy - 0.86f * u);
                receiver.cubicTo(ox - 0.68f * u, oy - 0.83f * u, ox - 0.76f * u, oy - 0.74f * u, ox - 0.82f * u, oy - 0.68f * u);
                receiver.close();
                paint.setStyle(Paint.Style.FILL);
                canvas.drawPath(receiver, paint);
                canvas.restore();

                // 2 staggered expanding live acoustic signal arcs from upper-right when active
                if (active) {
                    stroke.setStyle(Paint.Style.STROKE);
                    stroke.setStrokeWidth(s * 0.044f);
                    for (int wave = 0; wave < 2; wave++) {
                        float wp = (phase + wave * 0.5f) % 1f;
                        float rad = s * (0.10f + 0.19f * wp);
                        int wa = (int) ((1f - wp) * 235f);
                        stroke.setColor(Color.argb(Math.max(0, wa), Color.red(accent), Color.green(accent), Color.blue(accent)));
                        canvas.drawArc(new RectF(cx + s * 0.03f - rad, cy - s * 0.03f - rad,
                                cx + s * 0.03f + rad, cy - s * 0.03f + rad), -82f, 76f, false, stroke);
                    }
                    stroke.setColor(accent);
                }
            } else if (kind == ICON_SMS) {
                // Sleek modern iOS-style speech bubble + 3 lively animated typing-wave dots when active!
                float floatY = active ? (float) Math.sin(phase * 2.0 * Math.PI) * (s * 0.028f) : 0f;
                if (active) {
                    float p = (float) (0.5 + 0.5 * Math.sin(phase * 2.0 * Math.PI));
                    paint.setStyle(Paint.Style.FILL);
                    paint.setColor(Color.argb((int) (20 + 24 * p), Color.red(accent), Color.green(accent), Color.blue(accent)));
                    canvas.drawCircle(cx, cy, s * (0.31f + 0.04f * p), paint);
                }

                float bCy = cy - s * 0.02f + floatY;
                float bw = s * 0.24f, bh = s * 0.18f;
                Path bubble = new Path();
                bubble.addRoundRect(new RectF(cx - bw, bCy - bh, cx + bw, bCy + bh), s * 0.14f, s * 0.14f, Path.Direction.CW);
                // Smooth curved speech tail at bottom-left
                Path tail = new Path();
                tail.moveTo(cx - bw * 0.45f, bCy + bh * 0.78f);
                tail.quadTo(cx - bw * 0.55f, bCy + bh * 1.32f, cx - bw * 0.92f, bCy + bh * 1.36f);
                tail.quadTo(cx - bw * 0.12f, bCy + bh * 1.28f, cx - bw * 0.05f, bCy + bh * 0.88f);
                tail.close();
                bubble.addPath(tail);

                paint.setStyle(Paint.Style.FILL);
                paint.setColor(accent);
                canvas.drawPath(bubble, paint);

                // Inside dots: 3 lively cascading typing-wave dots when active, calm subtle dots when offline
                int dotColor = dark ? Color.rgb(16, 22, 34) : Color.WHITE;
                paint.setColor(dotColor);
                float dotSpacing = s * 0.105f;
                for (int i = 0; i < 3; i++) {
                    float dx = cx + (i - 1) * dotSpacing;
                    float wave = active
                            ? (float) Math.sin(phase * 2.0 * Math.PI - i * 1.15)
                            : 0f;
                    float lift = active ? Math.max(0f, wave) * (s * 0.045f) : 0f;
                    float dotR = s * (active ? (0.030f + Math.max(0f, wave) * 0.012f) : 0.028f);
                    paint.setAlpha(active ? (int) (175 + 80 * Math.max(0f, wave)) : 185);
                    canvas.drawCircle(dx, bCy - lift, dotR, paint);
                }
                paint.setAlpha(255);
            } else {
                // ICON_SIM: beveled SIM card + gold/accent chip
                stroke.setStrokeWidth(s * 0.058f);
                Path sim = new Path();
                float lx = cx - s * 0.19f, rx = cx + s * 0.19f, ty = cy - s * 0.24f, by = cy + s * 0.24f;
                float cut = s * 0.11f;
                sim.moveTo(lx, ty);
                sim.lineTo(rx - cut, ty);
                sim.lineTo(rx, ty + cut);
                sim.lineTo(rx, by);
                sim.lineTo(lx, by);
                sim.close();
                canvas.drawPath(sim, stroke);
                paint.setStyle(Paint.Style.FILL);
                canvas.drawRoundRect(new RectF(cx - s * 0.10f, cy - s * 0.04f, cx + s * 0.10f, cy + s * 0.14f),
                        s * 0.03f, s * 0.03f, paint);
            }
        }
    }

    /** Sleek 4-bar live signal / ping quality meter with gentle breathing animation. */
    public static final class LinkQualityBarsView extends View {
        private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final RectF barRect = new RectF();
        private final boolean dark;
        private int level = 0; // 0..4
        private int activeColor = Color.rgb(16, 185, 129);
        private float phase;
        private ValueAnimator animator;

        public LinkQualityBarsView(Context context, boolean dark) {
            super(context);
            this.dark = dark;
            setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
        }

        public void setQuality(int bars, int color) {
            int clamped = Math.max(0, Math.min(4, bars));
            boolean changed = (level != clamped) || (activeColor != color);
            level = clamped;
            activeColor = color;
            if (isAttachedToWindow()) {
                if (level > 0) startAnim();
                else stopAnim();
            }
            if (changed) invalidate();
        }

        @Override protected void onAttachedToWindow() {
            super.onAttachedToWindow();
            if (level > 0) startAnim();
        }

        @Override protected void onDetachedFromWindow() {
            stopAnim();
            super.onDetachedFromWindow();
        }

        private void startAnim() {
            if (!ValueAnimator.areAnimatorsEnabled() || animator != null) return;
            animator = ValueAnimator.ofFloat(0f, 1f);
            animator.setDuration(1900);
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
            float w = getWidth(), h = getHeight();
            if (w <= 0 || h <= 0) return;
            float gap = w * 0.10f;
            float barW = (w - gap * 3f) / 4f;
            float[] heights = {0.34f, 0.54f, 0.76f, 1.0f};
            int inactive = dark ? Color.argb(62, 255, 255, 255) : Color.argb(46, 15, 23, 42);
            paint.setStyle(Paint.Style.FILL);
            for (int i = 0; i < 4; i++) {
                boolean lit = i < level;
                float bh = h * heights[i];
                float x = i * (barW + gap);
                if (lit) {
                    float shimmer = (float) (0.5 + 0.5 * Math.sin(phase * 2.0 * Math.PI - i * 0.65));
                    paint.setColor(activeColor);
                    paint.setAlpha((int) (195 + 60 * shimmer));
                } else {
                    paint.setColor(inactive);
                }
                barRect.set(x, h - bh, x + barW, h);
                canvas.drawRoundRect(barRect, barW * 0.45f, barW * 0.45f, paint);
            }
            paint.setAlpha(255);
        }
    }

    /** Customizable Aurora Glass card for Settings headers, subsection banners, and Pairing cards. */
    public static final class AuroraAccentBanner extends FrameLayout {
        private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint strokePaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Path clipPath = new Path();
        private final RectF boundsRect = new RectF();
        private final boolean dark;
        private int accentPrimary;
        private int accentSecondary;
        private float cornerDp = 24f;
        private float phase;
        private ValueAnimator animator;

        public AuroraAccentBanner(Context context, boolean dark, int accentPrimary, int accentSecondary) {
            super(context);
            this.dark = dark;
            this.accentPrimary = accentPrimary;
            this.accentSecondary = accentSecondary;
            setWillNotDraw(false);
            setClipChildren(true);
            setClipToPadding(false);
        }

        public void setCornerDp(float dpValue) {
            this.cornerDp = dpValue;
            invalidate();
        }

        public void setAccentColors(int primary, int secondary) {
            if (accentPrimary == primary && accentSecondary == secondary) return;
            accentPrimary = primary;
            accentSecondary = secondary;
            invalidate();
        }

        @Override protected void onAttachedToWindow() {
            super.onAttachedToWindow();
            if (!ValueAnimator.areAnimatorsEnabled()) return;
            if (animator != null) animator.cancel();
            animator = ValueAnimator.ofFloat(0f, 1f);
            animator.setDuration(7200);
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
            if (w <= 0 || h <= 0) { super.onDraw(canvas); return; }
            float radius = cornerDp * d;
            boundsRect.set(0, 0, w, h);
            clipPath.reset();
            clipPath.addRoundRect(boundsRect, radius, radius, Path.Direction.CW);

            int save = canvas.save();
            canvas.clipPath(clipPath);

            int bgTop = dark ? Color.rgb(20, 27, 42) : Color.WHITE;
            int bgBot = dark ? Color.rgb(12, 17, 28) : Color.rgb(242, 248, 255);
            paint.setStyle(Paint.Style.FILL);
            paint.setAlpha(255);
            paint.setShader(new LinearGradient(0, 0, w, h, bgTop, bgBot, Shader.TileMode.CLAMP));
            canvas.drawRect(boundsRect, paint);
            paint.setShader(null);

            double angle = phase * Math.PI * 2.0;
            float orb1X = w * (0.18f + 0.14f * (float) Math.cos(angle));
            float orb1Y = h * (0.22f + 0.14f * (float) Math.sin(angle));
            float orb2X = w * (0.84f + 0.12f * (float) Math.sin(angle + 1.2));
            float orb2Y = h * (0.76f + 0.14f * (float) Math.cos(angle + 1.2));

            int a1 = dark ? 62 : 36;
            int a2 = dark ? 52 : 30;
            drawOrb(canvas, orb1X, orb1Y, Math.max(w, h) * 0.56f, accentPrimary, a1);
            drawOrb(canvas, orb2X, orb2Y, Math.max(w, h) * 0.52f, accentSecondary, a2);

            // Subtle dot-matrix texture
            paint.setColor(dark ? Color.argb(16, 255, 255, 255) : Color.argb(16, 15, 23, 42));
            float step = 18 * d;
            for (float gx = step; gx < w - step * 0.5f; gx += step) {
                for (float gy = step; gy < h - step * 0.4f; gy += step) {
                    canvas.drawCircle(gx, gy, 0.95f * d, paint);
                }
            }

            // Soft top specular glass sheen
            paint.setAlpha(255);
            paint.setShader(new LinearGradient(0, 0, 0, h * 0.34f,
                    dark ? Color.argb(24, 255, 255, 255) : Color.argb(130, 255, 255, 255),
                    Color.TRANSPARENT, Shader.TileMode.CLAMP));
            canvas.drawRect(0, 0, w, h * 0.34f, paint);
            paint.setShader(null);

            canvas.restoreToCount(save);

            float sw = 1.15f * d;
            RectF strokeRect = new RectF(sw / 2f, sw / 2f, w - sw / 2f, h - sw / 2f);
            strokePaint.setStyle(Paint.Style.STROKE);
            strokePaint.setStrokeWidth(sw);
            strokePaint.setShader(new LinearGradient(0, 0, w, h,
                    Color.argb(dark ? 110 : 140, Color.red(accentPrimary), Color.green(accentPrimary), Color.blue(accentPrimary)),
                    Color.argb(dark ? 72 : 105, Color.red(accentSecondary), Color.green(accentSecondary), Color.blue(accentSecondary)),
                    Shader.TileMode.CLAMP));
            canvas.drawRoundRect(strokeRect, radius, radius, strokePaint);
            strokePaint.setShader(null);

            super.onDraw(canvas);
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

    /** Full-screen subtle ambient Aurora backdrop for the Dialer screen. */
    public static final class AmbientAuroraBackdrop extends View {
        private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final boolean dark;
        private float phase;
        private ValueAnimator animator;

        public AmbientAuroraBackdrop(Context context, boolean dark) {
            super(context);
            this.dark = dark;
            setImportantForAccessibility(View.IMPORTANT_FOR_ACCESSIBILITY_NO);
        }

        @Override protected void onAttachedToWindow() {
            super.onAttachedToWindow();
            if (!ValueAnimator.areAnimatorsEnabled()) return;
            if (animator != null) animator.cancel();
            animator = ValueAnimator.ofFloat(0f, 1f);
            animator.setDuration(9000);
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

            paint.setStyle(Paint.Style.FILL);
            if (dark) {
                paint.setShader(null);
                paint.setColor(Color.BLACK);
                canvas.drawRect(0, 0, w, h, paint);
            } else {
                paint.setShader(new LinearGradient(0, 0, 0, h,
                        Color.rgb(246, 250, 255), Color.rgb(234, 242, 254), Shader.TileMode.CLAMP));
                canvas.drawRect(0, 0, w, h, paint);
                paint.setShader(null);
            }

            double ang = phase * Math.PI * 2.0;
            float x1 = w * (0.18f + 0.12f * (float) Math.cos(ang));
            float y1 = h * (0.14f + 0.06f * (float) Math.sin(ang));
            float x2 = w * (0.84f + 0.10f * (float) Math.sin(ang + 1.3));
            float y2 = h * (0.24f + 0.08f * (float) Math.cos(ang + 1.3));
            float x3 = w * (0.50f + 0.16f * (float) Math.cos(ang * 0.5 + 2.2));
            float y3 = h * (0.86f + 0.05f * (float) Math.sin(ang));

            drawOrb(canvas, x1, y1, w * 0.58f, Color.rgb(16, 185, 129), dark ? 34 : 26);
            drawOrb(canvas, x2, y2, w * 0.56f, Color.rgb(56, 189, 248), dark ? 32 : 28);
            drawOrb(canvas, x3, y3, w * 0.62f, Color.rgb(99, 102, 241), dark ? 28 : 22);
        }

        private void drawOrb(Canvas canvas, float cx, float cy, float radius, int color, int alpha) {
            paint.setShader(new RadialGradient(cx, cy, Math.max(1f, radius),
                    Color.argb(alpha, Color.red(color), Color.green(color), Color.blue(color)),
                    Color.TRANSPARENT, Shader.TileMode.CLAMP));
            canvas.drawCircle(cx, cy, radius, paint);
            paint.setShader(null);
        }
    }

    /** Circular luminous call/hangup button with animated shimmer sweep and active glow ring. */
    public static final class ShimmerCallCircleView extends ImageView {
        private final Paint bgPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint shimmerPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Paint borderPaint = new Paint(Paint.ANTI_ALIAS_FLAG);
        private final Path clipPath = new Path();
        private boolean activeCall;
        private boolean hasDigits;
        private float phase;
        private ValueAnimator animator;

        public ShimmerCallCircleView(Context context) {
            super(context);
            setWillNotDraw(false);
            setScaleType(ScaleType.CENTER);
        }

        public void setCallVisualState(boolean isActiveCall, boolean digitsEntered) {
            if (activeCall == isActiveCall && hasDigits == digitsEntered) return;
            activeCall = isActiveCall;
            hasDigits = digitsEntered;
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
            if (w > 0 && h > 0) {
                float cx = w / 2f, cy = h / 2f;
                float r = Math.min(w, h) / 2f - 1.5f * d;

                clipPath.reset();
                clipPath.addCircle(cx, cy, r, Path.Direction.CW);
                int save = canvas.save();
                canvas.clipPath(clipPath);

                int[] colors = activeCall
                        ? new int[]{Color.rgb(244, 63, 94), Color.rgb(220, 38, 38)}
                        : new int[]{Color.rgb(52, 211, 102), Color.rgb(16, 185, 129), Color.rgb(5, 150, 105)};
                bgPaint.setStyle(Paint.Style.FILL);
                bgPaint.setShader(new LinearGradient(cx - r, cy - r, cx + r, cy + r, colors, null, Shader.TileMode.CLAMP));
                canvas.drawCircle(cx, cy, r, bgPaint);
                bgPaint.setShader(null);

                // Top glass sheen
                bgPaint.setShader(new LinearGradient(cx, cy - r, cx, cy,
                        Color.argb(68, 255, 255, 255), Color.TRANSPARENT, Shader.TileMode.CLAMP));
                canvas.drawCircle(cx, cy - r * 0.08f, r * 0.90f, bgPaint);
                bgPaint.setShader(null);

                // Diagonal light shimmer sweep
                if (phase < 0.48f) {
                    float t = phase / 0.48f;
                    float bandW = w * 0.46f;
                    float sx = -bandW + (w + bandW * 2f) * t;
                    shimmerPaint.setStyle(Paint.Style.FILL);
                    shimmerPaint.setShader(new LinearGradient(
                            sx, 0, sx + bandW, h * 0.65f,
                            new int[]{Color.TRANSPARENT, Color.argb(activeCall || hasDigits ? 95 : 64, 255, 255, 255), Color.TRANSPARENT},
                            new float[]{0f, 0.5f, 1f}, Shader.TileMode.CLAMP));
                    canvas.drawRect(0, 0, w, h, shimmerPaint);
                    shimmerPaint.setShader(null);
                }

                // Crisp inner rim highlight
                float pulse = (float) (0.5 + 0.5 * Math.sin(phase * Math.PI * 2.0));
                borderPaint.setStyle(Paint.Style.STROKE);
                borderPaint.setStrokeWidth((activeCall || hasDigits ? (1.5f + 0.6f * pulse) : 1.2f) * d);
                borderPaint.setColor(Color.argb(activeCall || hasDigits ? (int) (110 + 70 * pulse) : 95, 255, 255, 255));
                canvas.drawCircle(cx, cy, r - 0.8f * d, borderPaint);

                canvas.restoreToCount(save);
            }
            super.onDraw(canvas);
        }
    }
}
