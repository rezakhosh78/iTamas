package com.itamas;

import android.animation.ValueAnimator;
import android.content.Context;
import android.graphics.*;
import android.view.View;
import android.view.animation.LinearInterpolator;

/** Direction follows the physical endpoints, independent of the UI language. */
final class AudioPathIllustration extends View {
    private final Paint p=new Paint(Paint.ANTI_ALIAS_FLAG);
    private final int ink,teal,blue;
    private final ValueAnimator wave=ValueAnimator.ofFloat(0,1);
    private float phase;
    private int mode;
    private final String[] digits;
    private final int direction;
    private final Paint numeral=new Paint(Paint.ANTI_ALIAS_FLAG);
    AudioPathIllustration(Context c,boolean dark){
        super(c);
        direction=AppLocalization.isPersian()?1:-1;
        digits=direction==1?new String[]{"۱","۲","۳"}:new String[]{"1","2","3"};
        numeral.setTextAlign(Paint.Align.CENTER);
        numeral.setTypeface(Typeface.createFromAsset(c.getAssets(),"fonts/Vazirmatn-Bold.ttf"));
        numeral.setTextSize(15);
        ink=dark?0xfff0f9ff:0xff152c50;
        teal=dark?0xff6af6dd:0xff007568;
        blue=dark?0xffaacaff:0xff344fbd;
        setImportantForAccessibility(IMPORTANT_FOR_ACCESSIBILITY_NO);
        wave.setDuration(1600);
        wave.setRepeatCount(ValueAnimator.INFINITE);
        wave.setInterpolator(new LinearInterpolator());
        wave.addUpdateListener(v->{phase=(float)v.getAnimatedValue();invalidate();});
    }
    void stage(int value){
        if(mode==value)return;
        mode=value;
        if(ValueAnimator.areAnimatorsEnabled()){animate().cancel();setAlpha(.55f);animate().alpha(1f).setDuration(220).start();}
        invalidate();
    }
    @Override protected void onAttachedToWindow(){super.onAttachedToWindow();runWave();}
    @Override protected void onDetachedFromWindow(){wave.cancel();super.onDetachedFromWindow();}
    @Override public void onVisibilityAggregated(boolean visible){
        super.onVisibilityAggregated(visible);
        if(visible)runWave();else wave.cancel();
    }
    private void runWave(){if(isShown() && !wave.isStarted() && ValueAnimator.areAnimatorsEnabled())wave.start();}
    @Override protected void onDraw(Canvas c){
        super.onDraw(c);
        float scale=Math.min(getWidth()/306f,getHeight()/96f);
        c.save();c.translate(getWidth()/2f,getHeight()/2f);c.scale(scale,scale);
        p.setStyle(Paint.Style.FILL);
        for(int i=0;i<2;i++){
            int x=i==0?-111:111;
            p.setColor(i==0?blue:teal);p.setAlpha(28);c.drawCircle(x,0,38,p);
            p.setColor(ink);p.setAlpha(24);c.drawCircle(x,0,31,p);
        }
        if(mode==3){
            // A muted Android handset between two banks of fading sound waves.
            p.setStyle(Paint.Style.STROKE);p.setStrokeCap(Paint.Cap.ROUND);p.setStrokeWidth(2.6f);
            p.setColor(ink);c.drawRoundRect(-21,-37,21,37,8,8,p);
            c.drawLine(-5,31,5,31,p);
            p.setColor(teal);c.drawArc(-11,-25,11,-7,180,180,false,p);
            c.drawLine(-7,-23,-10,-28,p);c.drawLine(7,-23,10,-28,p);
            c.drawLine(-10,-16,10,-16,p);
            for(int side=-1;side<=1;side+=2){
                c.save();c.scale(side,1);
                for(int i=0;i<3;i++){
                    float t=(phase+i/3f)%1f;
                    float r=13+27*t;
                    p.setColor(teal);p.setAlpha(40+(int)(165*(1-t)));
                    c.drawArc(26-r,-r,26+r,r,-34,68,false,p);
                }
                p.setColor(blue);p.setStrokeWidth(3.2f);
                c.drawLine(101,-10,121,10,p);c.drawLine(121,-10,101,10,p);
                p.setStrokeWidth(2.6f);c.restore();
            }
            p.setColor(ink);c.drawLine(-10,5,-4,5,p);c.drawLine(-10,5,-10,13,p);
            c.drawLine(-10,13,-4,13,p);c.drawLine(-4,5,4,-1,p);
            c.drawLine(-4,13,4,19,p);c.drawLine(4,-1,4,19,p);
            p.setColor(blue);p.setStrokeWidth(3);c.drawLine(-13,22,13,-4,p);
            c.restore();return;
        }
        p.setColor(blue);
        c.drawCircle(-111,-9,10,p);
        c.drawRoundRect(-130,5,-92,21,10,10,p);
        p.setColor(ink);p.setStyle(Paint.Style.STROKE);p.setStrokeWidth(2.6f);p.setStrokeCap(Paint.Cap.ROUND);
        c.drawRoundRect(96,-26,126,26,7,7,p);
        c.drawLine(107,-21,115,-21,p);
        c.drawLine(107,21,115,21,p);
        p.setColor(teal);c.drawRoundRect(108,-8,114,4,3,3,p);
        c.drawArc(104,-5,118,9,0,180,false,p);c.drawLine(111,9,111,13,p);
        if(mode==1 || mode==2){
            float origin=mode==1?-111:111;
            p.setColor(mode==1?blue:teal);
            p.setAlpha((int)(180*(1-phase)));
            c.drawCircle(origin,0,31+14*phase,p);
            p.setAlpha(255);
            if(mode==2){
                for(int i=0;i<3;i++){
                    float x=direction*(26-i*26);
                    boolean active=i==(int)(phase*3)%3;
                    p.setStyle(Paint.Style.FILL);p.setColor(teal);p.setAlpha(active?240:30);
                    c.drawCircle(x,-25,active?11:9,p);
                    numeral.setColor(active?0xffffffff:ink);
                    if(active && teal==0xff6af6dd)numeral.setColor(0xff10293e);
                    c.drawText(digits[i],x,-20,numeral);
                }
                c.translate(0,9);
            }
            p.setStyle(Paint.Style.FILL);p.setColor(mode==2?blue:teal);
            c.drawCircle((mode==2?-1:1)*(-68+136*phase),21,3.3f,p);
            p.setStyle(Paint.Style.STROKE);
        }
        if(mode==2)c.scale(-1,1);
        for(int i=0;i<19;i++){
            float x=-63+i*6;
            float pulse=(float)(.5+.5*Math.cos(2*Math.PI*(phase-i/19f)));
            float h=2+((i*7)%13+3)*(.32f+.68f*pulse);
            p.setColor((mode==2)^(i<9)?blue:teal);p.setStrokeWidth(3.4f);
            c.drawLine(x,-h,x,h,p);
        }
        p.setColor(mode==2?blue:teal);
        c.drawLine(55,-6,61,0,p);c.drawLine(55,6,61,0,p);
        c.restore();
    }
}
