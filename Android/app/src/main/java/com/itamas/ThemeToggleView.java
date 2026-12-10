package com.itamas;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.Path;
import android.view.View;

/** Sun/moon control drawn at any density, without a surrounding badge. */
final class ThemeToggleView extends View {
    private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final boolean dark;

    ThemeToggleView(Context context, boolean dark) {
        super(context);
        this.dark = dark;
        setClickable(true);
    }

    @Override protected void onDraw(Canvas canvas) {
        super.onDraw(canvas);
        float unit = getResources().getDisplayMetrics().density;
        float x = getWidth() / 2f, y = getHeight() / 2f;
        paint.setColor(dark ? Color.WHITE : Color.BLACK);
        paint.setStrokeWidth(2.2f * unit);
        paint.setStrokeCap(Paint.Cap.ROUND);
        paint.setStyle(Paint.Style.STROKE);
        if (dark) {
            Path crescent = new Path();
            crescent.moveTo(x + 6 * unit, y + 7 * unit);
            crescent.cubicTo(x - 2 * unit, y + 10 * unit, x - 11 * unit, y + 2 * unit, x - 7 * unit, y - 7 * unit);
            crescent.cubicTo(x - 5 * unit, y - 11 * unit, x - 1 * unit, y - 12 * unit, x + 2 * unit, y - 11 * unit);
            crescent.cubicTo(x - 5 * unit, y - 5 * unit, x - 2 * unit, y + 4 * unit, x + 6 * unit, y + 7 * unit);
            crescent.close();
            canvas.drawPath(crescent, paint);
        } else {
            canvas.drawCircle(x, y, 5 * unit, paint);
            for (int i = 0; i < 8; i++) {
                double angle = Math.PI * i / 4;
                float dx = (float) Math.cos(angle), dy = (float) Math.sin(angle);
                canvas.drawLine(x + dx * 9 * unit, y + dy * 9 * unit,
                        x + dx * 12 * unit, y + dy * 12 * unit, paint);
            }
        }
    }
}
