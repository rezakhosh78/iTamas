package com.itamas;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.Path;
import android.view.View;

/** Clean, minimal sun/crescent-moon theme toggle drawn crisply at any density. */
final class ThemeToggleView extends View {
    private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final Path outerMoon = new Path();
    private final Path innerCutout = new Path();
    private final Path crescent = new Path();
    private final boolean dark;

    ThemeToggleView(Context context, boolean dark) {
        super(context);
        this.dark = dark;
        setClickable(true);
    }

    @Override protected void onDraw(Canvas canvas) {
        super.onDraw(canvas);
        float d = getResources().getDisplayMetrics().density;
        float cx = getWidth() / 2f;
        float cy = getHeight() / 2f;
        paint.setColor(dark ? Color.WHITE : Color.rgb(15, 23, 42));
        paint.setStrokeCap(Paint.Cap.ROUND);
        paint.setStrokeJoin(Paint.Join.ROUND);

        if (dark) {
            // Geometrically exact, smooth filled crescent moon (outer circle minus offset inner circle)
            outerMoon.reset();
            innerCutout.reset();
            crescent.reset();
            float r = 9.2f * d;
            outerMoon.addCircle(cx, cy, r, Path.Direction.CW);
            innerCutout.addCircle(cx + 4.3f * d, cy - 3.3f * d, r * 0.86f, Path.Direction.CW);
            crescent.op(outerMoon, innerCutout, Path.Op.DIFFERENCE);
            paint.setStyle(Paint.Style.FILL);
            canvas.drawPath(crescent, paint);
        } else {
            // Minimal crisp sun: filled core + 8 short rounded rays
            paint.setStyle(Paint.Style.FILL);
            canvas.drawCircle(cx, cy, 4.4f * d, paint);
            paint.setStyle(Paint.Style.STROKE);
            paint.setStrokeWidth(2.0f * d);
            for (int i = 0; i < 8; i++) {
                double angle = Math.PI * i / 4.0;
                float dx = (float) Math.cos(angle);
                float dy = (float) Math.sin(angle);
                canvas.drawLine(cx + dx * 7.6f * d, cy + dy * 7.6f * d,
                        cx + dx * 10.3f * d, cy + dy * 10.3f * d, paint);
            }
        }
    }
}
