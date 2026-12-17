package com.itamas;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.graphics.Path;
import android.view.View;

/** A compact, balanced Wi-Fi symbol independent of OEM icon packs. */
public final class WifiIconView extends View {
    private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final int color;

    public WifiIconView(Context context, int color) {
        super(context);
        this.color = color;
        setContentDescription("Wi-Fi");
    }

    @Override protected void onDraw(Canvas canvas) {
        float unit = Math.min(getWidth(), getHeight()) / 28f;
        float x = getWidth() / 2f, y = getHeight() / 2f;
        paint.setColor(color);
        paint.setStyle(Paint.Style.STROKE);
        paint.setStrokeWidth(2.8f * unit);
        paint.setStrokeCap(Paint.Cap.ROUND);
        paint.setStrokeJoin(Paint.Join.ROUND);
        Path outer = new Path();
        outer.moveTo(x - 11f * unit, y + 1f * unit);
        outer.cubicTo(x - 5f * unit, y - 6f * unit,
                x + 5f * unit, y - 6f * unit, x + 11f * unit, y + 1f * unit);
        canvas.drawPath(outer, paint);
        Path inner = new Path();
        inner.moveTo(x - 6f * unit, y + 4f * unit);
        inner.cubicTo(x - 2.5f * unit, y + 0f * unit,
                x + 2.5f * unit, y + 0f * unit, x + 6f * unit, y + 4f * unit);
        canvas.drawPath(inner, paint);
        paint.setStyle(Paint.Style.FILL);
        canvas.drawCircle(x, y + 8f * unit, 1.8f * unit, paint);
    }
}
