package com.itamas;

import android.animation.ValueAnimator;
import android.content.Context;
import android.graphics.Canvas;
import android.graphics.Paint;
import android.view.animation.DecelerateInterpolator;
import android.widget.Button;

/** A decorative mark. The native button retains its label, focus and click handling. */
final class RouteAnswerButton extends Button {
    private final Paint pen = new Paint(Paint.ANTI_ALIAS_FLAG);
    private final ValueAnimator reveal = ValueAnimator.ofFloat(0f,1f);
    private final boolean yes;
    private final float unit;
    private final int tint;
    private float fraction=1;
    private String question="";
    RouteAnswerButton(Context context,boolean yes,boolean dark){
        super(context);
        this.yes=yes;
        unit=getResources().getDisplayMetrics().density;
        tint=yes?0xffffffff:dark?0xffffa7ad:0xffae253e;
        pen.setStyle(Paint.Style.STROKE);
        pen.setStrokeCap(Paint.Cap.ROUND);
        reveal.setDuration(330);
        reveal.setInterpolator(new DecelerateInterpolator());
        reveal.addUpdateListener(a->{fraction=(float)a.getAnimatedValue();invalidate();});
    }
    void question(String key){
        if(question.equals(key))return;
        question=key;
        reveal.cancel();
        fraction=1f;
        if(!key.isEmpty() && ValueAnimator.areAnimatorsEnabled())reveal.start();
        invalidate();
    }
    @Override public void setPressed(boolean pressed){
        super.setPressed(pressed);
        if(question==null || question.isEmpty() || !ValueAnimator.areAnimatorsEnabled())return;
        float scale=pressed?.965f:1f;
        animate().scaleX(scale).scaleY(scale).setDuration(pressed?65:135).start();
        if(pressed)reveal.start();
    }
    @Override protected void onDetachedFromWindow(){
        reveal.cancel();animate().cancel();super.onDetachedFromWindow();
    }
    @Override protected void onDraw(Canvas c){
        super.onDraw(c);
        if(question.isEmpty())return;
        c.save();
        float x=getLayoutDirection()==LAYOUT_DIRECTION_RTL?getWidth()-28*unit:28*unit;
        c.translate(x,getHeight()/2f);
        float s=unit*(.85f+.15f*fraction);
        c.scale(s,s);
        pen.setColor(tint);pen.setStrokeWidth(1.7f);
        pen.setAlpha(155);c.drawCircle(0,0,11,pen);
        pen.setAlpha(255);pen.setStrokeWidth(2.4f);
        float a=Math.min(1,2*fraction), b=Math.max(0,2*fraction-1);
        if(yes){
            c.drawLine(-5,0,-5+3.5f*a,3.5f*a,pen);
            if(b>0)c.drawLine(-1.5f,3.5f,-1.5f+7*b,3.5f-7.5f*b,pen);
        }else{
            c.drawLine(-4,-4,-4+8*a,-4+8*a,pen);
            if(b>0)c.drawLine(4,-4,4-8*b,-4+8*b,pen);
        }
        c.restore();
    }
}
