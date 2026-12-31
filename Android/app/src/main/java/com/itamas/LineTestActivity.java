package com.itamas;

import android.app.*;
import android.content.*;
import android.graphics.*;
import android.graphics.drawable.GradientDrawable;

import android.os.*;

import android.telecom.*;
import android.telephony.*;
import android.view.*;
import android.widget.*;


import java.util.*;


public final class LineTestActivity extends Activity {
    private static volatile LineTrial active;
    private static volatile long expiry;
    private LineTrial mine;
    private TextView status;
    private Button stop,confirm;
    private LinearLayout choices,challenge;
    private EditText number,code;
    private int index;
    private String secret;
    private boolean heard;
    private final int[] modes="samsung".equalsIgnoreCase(Build.MANUFACTURER)?new int[]{5,6,4,7}:new int[]{5,6,4};
    private final boolean fa=AppLocalization.isPersian();
    private final Handler main=new Handler(Looper.getMainLooper());
    private String tr(String f,String e){return fa?f:e;}
    private int dp(int x){return Math.round(x*getResources().getDisplayMetrics().density);}
    private static long now(){return SystemClock.elapsedRealtime();}
    private static String digits(String s){return PhoneNumberUtils.normalizeNumber(s);}
    public static synchronized LineTrial bind(String key){
        LineTrial t=active;
        if(t==null||t.closed||!t.call.isEmpty()||now()>expiry||CallRepository.callIDs().size()!=1
            ||!CallRepository.isOutgoing(key)||!CallRepository.isRemoteOwned(key)
            ||!t.number.equals(digits(CallRepository.number(key))))return null;
        t.call=key;
        return t;
    }
    private <T extends TextView> T add(LinearLayout parent,T v,String s,int size){
        v.setText(s);v.setTextSize(size);v.setTextColor(Color.WHITE);
        v.setGravity(Gravity.CENTER);v.setPadding(dp(12),dp(12),dp(12),dp(12));
        try{v.setTypeface(Typeface.createFromAsset(getAssets(),"fonts/Vazirmatn-Regular.ttf"));}catch(Exception ignored){}
        LinearLayout.LayoutParams lp=new LinearLayout.LayoutParams(-1,-2);lp.topMargin=dp(10);
        parent.addView(v,lp);return v;
    }
    private Button button(LinearLayout p,String text, Runnable action){
        Button b=add(p,new Button(this),text,16);
        GradientDrawable g=new GradientDrawable();g.setColor(0xff136b80);g.setCornerRadius(dp(18));
        b.setBackground(g);b.setAllCaps(false);b.setOnClickListener(v->action.run());return b;
    }
    private LinearLayout box(LinearLayout p){
        LinearLayout b=new LinearLayout(this);b.setOrientation(LinearLayout.VERTICAL);p.addView(b,-1,-2);return b;
    }
    protected void onCreate(Bundle b){
        super.onCreate(b);
        ScrollView scroll=new ScrollView(this);
        scroll.setBackground(new GradientDrawable(GradientDrawable.Orientation.TL_BR,new int[]{0xff173452,0xff121628,0xff103d41}));
        LinearLayout base=new LinearLayout(this);base.setOrientation(LinearLayout.VERTICAL);
        base.setPadding(dp(18),dp(36),dp(18),dp(40));scroll.addView(base);
        setContentView(scroll);
        add(base,new TextView(this),tr("آزمون صدای دوطرفه","Two-way audio test"),23);
        status=add(base,new TextView(this),"",16);
        choices=box(base);
        add(choices,new TextView(this),tr("شماره را وارد کنید. سپس از داخل آی‌تماس آیفون، با بلوتوث و همین شماره تماس بگیرید. هزینه تماس طبق تعرفه سیم‌کارت است.","Enter the number, then dial it in iTamas on iPhone over Bluetooth. Carrier charges apply."),15);
        number=add(choices,new EditText(this),"",19);
        number.setInputType(android.text.InputType.TYPE_CLASS_PHONE);
        number.setHint(tr("شماره دوست یا اپراتور","Friend or operator"));number.setHintTextColor(0xffbccede);
        button(choices,tr("تماس با دوست","Friend check"),()->arm(false));
        button(choices,tr("تلفن گویا • ۷۰۰، ۹۹۹۰، ۲۰۰","Operator • 700, 9990, 200"),()->{
            new AlertDialog.Builder(this).setMessage(tr("حداکثر یک بار در هر مسیر، تا چهار بار کلید ۱ ارسال می‌شود. فقط اگر در همه مراحل منو ایمن است ادامه دهید. برای بررسی دقیق از تماس با دوست استفاده کنید. نتیجه احتمالی است.","Sends key 1 once per route, up to four times. Continue only if you know this menu action. Result is provisional."))
                .setNegativeButton(android.R.string.cancel,null).setPositiveButton(android.R.string.ok,(d,i)->arm(true)).show();
        });
        button(choices,tr("بازنشانی مسیر ذخیره‌شده","Reset saved route"),()->{AutomaticCallRoute.forgetTest();index=0;summary("");});
        button(choices,tr("بستن","Close"),this::finish);
        challenge=box(base);
        code=add(challenge,new EditText(this),"",20);
        code.setInputType(android.text.InputType.TYPE_CLASS_NUMBER);
        code.setHint(tr("پاسخ دوستتان","Friend’s answer"));code.setHintTextColor(0xffbccede);
        confirm=button(challenge,tr("بله، صدا را در آیفون شنیدم","Yes, I heard it on iPhone"),this::accept);
        button(challenge,tr("خیر یا نشتی صدا • مسیر بعدی","No or audio leak • next route"),()->{if(step!=null)advance(false,true);});
        stop=button(base,tr("توقف و ذخیره بهترین نتیجه","Stop and save best"),this::finishSweep);
        summary("");
    }
    private LineTrial step;
    private int best,bestMs;
    private String results="";
    private boolean probing;
    private long checked;
    private String route(int n){return switch(n){
        case 7 -> "Samsung VOICE_TX";
        case 6 -> "AudioManager";
        case 5 -> "PSTN Redirect";
        case 4 -> "Screening";
        default -> tr("خودکار","Automatic");
    };}
    private void clear(){
        main.removeCallbacksAndMessages(null);
        if(mine!=null){
            mine.closed=true;
            if(step!=null)step.closed=true;
            var change=mine.change;
            if(change!=null)change.accept(null);
            step=null;
            if(active==mine){active=null;AutomaticCallRoute.testing(false);}
            mine=null;
        }
        getWindow().clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
    }
    protected void onDestroy(){clear();super.onDestroy();}
    private void summary(String s){
        clear();index=0;choices.setVisibility(View.VISIBLE);challenge.setVisibility(View.GONE);stop.setVisibility(View.GONE);
        status.setText(s+"\n"+tr("آزمون هوشمند • ","Adaptive test • ")+modes.length+tr(" مسیر"," routes")+"\n"+tr("ذخیره‌شده • ","Saved • ")+route(AutomaticCallRoute.selected())
                +(AutomaticCallRoute.evidence()==1?tr(" (احتمالی)"," (provisional)"):""));
    }
    private void arm(boolean menu){
        String n=digits(number.getText().toString());
        if(menu?!Set.of("700","9990","200").contains(n):!n.matches("[+]?\\d{8,15}")){
            summary(tr("شماره را بررسی کنید.","Check the number."));return;
        }
        if(!com.itamas.voble.VoBLEGatewayService.isAuthenticated()||!CallRepository.callIDs().isEmpty()||active!=null){
            summary(tr("ابتدا بلوتوث آیفون را وصل کنید و تماس قبلی را ببندید.","Connect iPhone over Bluetooth and end previous calls."));return;
        }
        index=0;best=0;bestMs=Integer.MAX_VALUE;results="";step=null;probing=false;
        for(int i=1;i<modes.length;i++)for(int j=i;j>0&&AutomaticCallRoute.priority(modes[j])>AutomaticCallRoute.priority(modes[j-1]);j--){
            int v=modes[j];modes[j]=modes[j-1];modes[j-1]=v;
        }
        mine=new LineTrial(n,modes[index],menu);expiry=now()+120000;active=mine;
        AutomaticCallRoute.testing(true);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        choices.setVisibility(View.GONE);stop.setVisibility(View.VISIBLE);
        tick();
    }
    private void finishSweep(){
        boolean saved=best!=0 && AutomaticCallRoute.saveTest(best,mine.menu?1:2);
        summary(results+(saved?tr("ذخیره شد • ","Saved • ")+route(best)+"  "+bestMs+" ms":
            tr("مسیر ذخیره‌شده تغییر نکرد.","Saved route unchanged.")));
    }
    private void beginStep(){
        var change=mine.change;
        if(change==null)return;
        if(index==0)expiry=now()+35000L*modes.length;
        step=new LineTrial(mine.number,modes[index],mine.menu);
        step.call=mine.call;heard=false;checked=0;probing=false;
        code.setText("");code.setVisibility(View.GONE);
        secret=String.valueOf(100+new java.security.SecureRandom().nextInt(900));
        challenge.setVisibility(View.VISIBLE);confirm.setEnabled(false);
        change.accept(step);
    }
    private void advance(boolean passed,boolean learn){
        if(step==null)return;
        main.removeCallbacksAndMessages(null);
        int ms=step.median();
        passed=passed&&step.eligible()&&!step.failed&&ms<Integer.MAX_VALUE;
        if(learn)AutomaticCallRoute.observe(step.mode,passed,ms);
        if(passed && ms<bestMs){bestMs=ms;best=step.mode;}
        results+=route(step.mode)+(passed?" ✓ "+ms+" ms":" ×")+"\n";
        step.closed=true;step=null;probing=false;
        challenge.setVisibility(View.GONE);
        if(++index>=modes.length){finishSweep();return;}
        tick();
    }
    private boolean live(){
        return mine!=null && CallRepository.callIDs().size()==1
            && CallRepository.state(mine.call)==Call.STATE_ACTIVE
            && com.itamas.voble.VoBLEGatewayService.carriesTrial(mine);
    }
    private void tick(){
        if(mine==null)return;
        if(now()>expiry){finishSweep();return;}
        if(mine.call.isEmpty())status.setText(tr("از آی‌تماس آیفون تماس بگیرید","Call via iTamas on iPhone")+"\n"+mine.number);
        else if(!CallRepository.callIDs().contains(mine.call)||CallRepository.callIDs().size()!=1){
            finishSweep();return;
        }else if(!live()){
            if(step!=null){finishSweep();return;}
            status.setText(tr("در انتظار پاسخ و شروع صدا…","Waiting for call audio…"));
        }else{
            if(step==null)beginStep();
            LineTrial t=step;
            if(t!=null){
                long elapsed=(System.nanoTime()-t.started)/1000000L;
                if(t.failed||t.echo||elapsed>30000||(t.opened==0&&elapsed>5500)){
                    advance(false,t.failed||t.echo);return;
                }
                if(elapsed>12000 && (t.rx==0 || !t.played)){
                    advance(false,false);return;
                }
                boolean ready=t.eligible()&&t.median()!=Integer.MAX_VALUE;
                String prompt=t.opened==0?tr("تعویض مسیر…","Switching…"):t.menu?
                    tr("با آیفون صحبت کنید و به تغییر منو گوش دهید.","Speak on iPhone and listen for a menu change."):
                    heard?tr("عددی را که دوستتان تکرار کرد وارد کنید.","Enter the number repeated by your friend."):
                    tr("با آیفون این عدد را بخوانید و از دوستتان بخواهید تکرار کند.","Say this number on iPhone and ask your friend to repeat it.")+"\n"+secret;
                status.setText(results+(index+1)+" / "+modes.length+"  "+route(t.mode)+"\n"+prompt+"\n"+
                    (t.played?"✓ iPhone":"… iPhone")+"   RX "+(t.rx>=18?"✓":"…")+"   TX "+(t.tx>=9?"✓":"…")
                    +"   "+(t.median()==Integer.MAX_VALUE?"…":t.median()+" ms"));
                confirm.setEnabled(ready&&!probing);
                confirm.setText(heard?tr("بررسی پاسخ","Verify answer"):tr("صدا در آیفون شنیده شد و نشتی نبود","Heard on iPhone without leakage"));
                if(!probing&&t.opened!=0&&elapsed>3000&&now()-checked>1800)inspect(t,false);
            }
        }
        main.postDelayed(this::tick,300);
    }
    private void accept(){
        if(step==null||!live()||!step.eligible()||probing)return;
        if(!step.menu&&!heard){heard=true;code.setVisibility(View.VISIBLE);return;}
        if(!step.menu&&!secret.equals(digits(code.getText().toString()))){advance(false,true);return;}
        inspect(step,true);
    }
    private void inspect(LineTrial t,boolean confirmed){
        probing=true;checked=now();
        new Thread(()->{
            boolean fault=false,valid=false,isolated=false;
            try{
                AudioWatchdogSnapshot s=ItamasBridgeManager.get(getApplicationContext()).boundedAudioProbe();
                String e=s.mediaEvidence();
                fault=s.speaker()||e.matches(".*pcm_handset_patch=(mic|output|both).*")||e.contains("pcm_tx_progress=stalled");
                valid=!fault&&s.pcm()&&s.targetSatisfied()&&(t.mode==7||s.mode()==(t.mode==6?5:t.mode));
                isolated=valid&&e.contains("pcm_handset_patch=none_seen")&&e.contains("pcm_tx_progress=advancing");
            }catch(Exception ignored){}
            boolean ok=valid,bad=fault,automatic=isolated&&t.menu;
            main.post(()->{
                if(step!=t)return;
                probing=false;
                if(!live()){finishSweep();return;}
                if(bad)advance(false,true);
                else if(confirmed)advance(ok,ok);
                else if(automatic&&t.eligible()&&t.median()!=Integer.MAX_VALUE)advance(true,true);
            });
        },"LineProof").start();
    }
}
