package com.itamas;

import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Color;
import android.graphics.Paint;
import android.graphics.RectF;
import android.view.View;

/** Unbadged globe with a locale label; the label changes after selection. */
final class LanguageToggleView extends View {
    private final Paint paint = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final boolean persian;
    private final boolean dark;

    LanguageToggleView(Context context, boolean persian, boolean dark) {
        super(context);
        this.persian = persian;
        this.dark = dark;
        setClickable(true);
    }

    @Override protected void onDraw(Canvas canvas) {
        super.onDraw(canvas);
        float density = getResources().getDisplayMetrics().density;
        float x = getWidth() / 2f, y = getHeight() / 2f - 3f * density;
        paint.setColor(dark ? Color.WHITE : Color.BLACK);
        paint.setStyle(Paint.Style.STROKE);
        paint.setStrokeWidth(1.7f * density);
        float radius = 10f * density;
        canvas.drawCircle(x, y, radius, paint);
        canvas.drawOval(new RectF(x - 4.5f * density, y - radius,
                x + 4.5f * density, y + radius), paint);
        canvas.drawLine(x - radius, y, x + radius, y, paint);
        paint.setStyle(Paint.Style.FILL);
        paint.setTextAlign(Paint.Align.CENTER);
        paint.setTypeface(android.graphics.Typeface.DEFAULT_BOLD);
        paint.setTextSize(9f * density);
        canvas.drawText(persian ? "فا" : "EN", x, y + 17f * density, paint);
    }
}
