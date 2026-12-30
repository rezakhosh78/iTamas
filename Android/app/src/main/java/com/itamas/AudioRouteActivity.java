package com.itamas;

import android.app.Activity;
import android.media.*;
import android.view.*;
import android.widget.*;
import android.graphics.Color;
import android.graphics.drawable.GradientDrawable;
import android.Manifest;
import android.content.pm.PackageManager;

public final class AudioRouteActivity extends Activity {
    private boolean fa, resumed, dark;
    private int ink, accent, muted;
    private AudioPathIllustration illustration;
    private MicComparison confirming;
    private void glass(LinearLayout card) {
        card.setOrientation(LinearLayout.VERTICAL);
        card.setPadding(dp(16),dp(4),dp(16),dp(16));
        GradientDrawable bg=new GradientDrawable(GradientDrawable.Orientation.TL_BR,
                dark?new int[]{0xd2233048,0xda121c31}:new int[]{0xeaffffff,0xcceaf4ff});
        bg.setStroke(dp(1),dark?0x45ffffff:0xbfffffff);
        bg.setCornerRadius(dp(24));card.setBackground(bg);
    }
    private AudioCalibration test;
    private EditText number;
    private TextView title, info, route, status;
    private Button primary, next, reset, more, stopTest;
    private LinearLayout choices;
    private String choicesKey="";
    private void updateChoices(){
        int[] routes=AudioCalibration.verified(this);
        int chosen=AudioCalibration.selection(this);
        String signature=java.util.Arrays.toString(routes)+"/"+chosen;
        if(signature.equals(choicesKey))return;
        choicesKey=signature;
        choices.removeAllViews();
        if(routes.length==0){
            text(choices,15,dark?0xffffcf86:0xff90420d).setText(t("مسیر تأییدشده‌ای ندارید. برای انتقال تماس ابتدا یک مسیر را تست و ذخیره کنید.",
                    "No verified route. Test and save a route before forwarding calls."));
            return;
        }
        RadioGroup group=add(choices,new RadioGroup(this),8);
        group.setOrientation(RadioGroup.VERTICAL);
        for(int i=-1;i<routes.length;i++){
            int id=i<0?0:routes[i];
            RadioButton row=add(group,new RadioButton(this),4);
            row.setId(View.generateViewId());
            row.setMinHeight(dp(48));row.setTextSize(15);
            row.setTextColor(id==chosen?accent:ink);
            row.setText(id==0?t("خودکار • فقط مسیرهای تأییدشده","Automatic · verified routes only"):
                    (i+1)+"   ·   #"+id+"   "+audioRouteLabel(id));
            if(id==chosen)group.check(row.getId());
            row.setOnClickListener(v->{AudioCalibration.select(this,id);render();});
        }
        text(choices,14,muted).setText(chosen==0?
            t("اولویت به ترتیب ذخیره است. در صورت خرابی، مسیر بعدی امتحان می‌شود.","Saved order sets priority. A failed route switches to the next verified one."):
            t("در حالت دستی فقط مسیر انتخابی استفاده می‌شود.","Manual mode uses only the selected route."));
    }
    private ProgressBar progress;
    private volatile MicComparison recording;
    private volatile boolean unavailable;
    private volatile MicComparison releasing;
    private String action="";
    private final Runnable tick=new Runnable(){
        private String previous="";
        public void run(){
            if(!resumed)return;
            if(test!=null){
                MicComparison mic=test.isolation;
                String state=key()+"/"+test.live()+"/"+test.ended+"/"+test.failed+"/"+
                    (AudioCalibration.session()==test)+"/"+(test.downFrames>=5)+"/"+(test.upFrames>=5)+
                    "/"+(mic!=null&&mic.hasMic)+"/"+unavailable+"/"+(releasing!=null);
                if(!state.equals(previous)){previous=state;render();}
            } else previous="";
            title.postDelayed(this,150);
        }
    };
    private String t(String persian,String english){return fa?persian:english;}
    private int dp(int x){return Math.round(getResources().getDisplayMetrics().density*x);}
    private <T extends View> T add(LinearLayout box,T v,int gap){
        LinearLayout.LayoutParams lp=new LinearLayout.LayoutParams(-1,-2);
        lp.topMargin=dp(gap); box.addView(v,lp); return v;
    }
    private TextView text(LinearLayout box,int size,int color){
        TextView v=add(box,new TextView(this),14);
        v.setTextSize(size);v.setTextColor(color);v.setLineSpacing(dp(3),1);
        return v;
    }
    private Button button(LinearLayout box,boolean filled){
        Button b=add(box,new Button(this),12);
        b.setAllCaps(false); b.setMinHeight(dp(52)); b.setTextSize(16);
        b.setTextColor(filled?Color.WHITE:ink);
        GradientDrawable bg=new GradientDrawable();
        bg.setCornerRadius(dp(18));
        bg.setColors(filled?new int[]{0xff115cca,0xff006e83}:dark?new int[]{0x552c547c,0x44346378}:new int[]{0xbaffffff,0xaad6ecff});
        bg.setOrientation(GradientDrawable.Orientation.LEFT_RIGHT);
        bg.setStroke(dp(1),dark?0x44ffffff:0x552563eb);
        b.setPadding(dp(12),dp(10),dp(12),dp(10));
        b.setBackground(bg);return b;
    }
    @Override protected void onCreate(android.os.Bundle state){
        super.onCreate(state);
        fa=AppLocalization.isPersian();
        dark=getSharedPreferences("itamas_appearance",MODE_PRIVATE).getBoolean("dark",
                (getResources().getConfiguration().uiMode & 48)==32);
        ink=dark?0xfff2f7ff:0xff122443;
        accent=dark?0xff77e3cc:0xff006b68;
        muted=dark?0xffc2d5ee:0xff425674;
        if(!dark)getWindow().getDecorView().setSystemUiVisibility(View.SYSTEM_UI_FLAG_LIGHT_STATUS_BAR|View.SYSTEM_UI_FLAG_LIGHT_NAVIGATION_BAR);
        test=AudioCalibration.session();
        ScrollView scroll=new ScrollView(this);
        FrameLayout page=new FrameLayout(this);
        page.setBackgroundColor(dark?0xff0c1527:0xffedf4ff);
        page.addView(new HomeVisuals.AmbientAuroraBackdrop(this,dark),new FrameLayout.LayoutParams(-1,-1));
        LinearLayout shell=new LinearLayout(this);
        shell.setOrientation(LinearLayout.VERTICAL);
        shell.setLayoutDirection(fa?View.LAYOUT_DIRECTION_RTL:View.LAYOUT_DIRECTION_LTR);
        page.addView(shell,new FrameLayout.LayoutParams(-1,-1));
        stopTest=button(shell,false);
        stopTest.setText(t("توقف تست و حفظ مسیرهای تأییدشده","Stop test and keep verified routes"));
        stopTest.setOnClickListener(v->stopTesting());
        shell.addView(scroll,new LinearLayout.LayoutParams(-1,0,1));
        scroll.setLayoutDirection(fa?View.LAYOUT_DIRECTION_RTL:View.LAYOUT_DIRECTION_LTR);
        shell.setOnApplyWindowInsetsListener((v,in)->{
            v.setPadding(in.getSystemWindowInsetLeft(),in.getSystemWindowInsetTop(),
                         in.getSystemWindowInsetRight(),in.getSystemWindowInsetBottom());
            return in;
        });
        LinearLayout box=new LinearLayout(this);
        box.setOrientation(LinearLayout.VERTICAL); box.setPadding(dp(22),dp(16),dp(22),dp(28));
        scroll.addView(box);
        TextView back=text(box,16,accent);
        back.setText(t("بازگشت به تنظیمات","Back to settings"));
        back.setMinHeight(dp(44));back.setOnClickListener(v->finish());
        LinearLayout outer=box;
        HomeVisuals.AuroraAccentBanner hero=add(outer,new HomeVisuals.AuroraAccentBanner(this,dark,0xff3477ff,0xff14b8a6),6);
        hero.setCornerDp(26);hero.setElevation(dp(3));
        LinearLayout intro=new LinearLayout(this);
        intro.setOrientation(LinearLayout.VERTICAL);intro.setPadding(dp(16),0,dp(16),dp(14));
        hero.addView(intro,new FrameLayout.LayoutParams(-1,-2));
        title=text(intro,22,ink);title.setGravity(Gravity.CENTER);
        illustration=new AudioPathIllustration(this,dark);
        intro.addView(illustration,new LinearLayout.LayoutParams(-1,dp(96)));
        title.setTypeface(null,android.graphics.Typeface.BOLD);
        progress=add(intro,new ProgressBar(this,null,android.R.attr.progressBarStyleHorizontal),2);
        progress.setMax(2);
        progress.setProgressTintList(android.content.res.ColorStateList.valueOf(accent));
        route=text(intro,14,accent);route.setGravity(Gravity.CENTER);
        box=add(outer,new LinearLayout(this),14);glass(box);
        info=text(box,18,ink);
        number=add(box,new EditText(this),16);
        number.setInputType(android.text.InputType.TYPE_CLASS_PHONE);
        number.setHint(t("شماره مخاطب آزمایش","Test contact number"));
        number.setSingleLine();number.setTextDirection(View.TEXT_DIRECTION_LTR);
        number.setTextColor(ink);number.setHintTextColor(muted);number.setBackgroundTintList(android.content.res.ColorStateList.valueOf(accent));
        status=text(box,15,muted);
        primary=button(box,true);
        next=button(box,false);
        more=button(box,false);
        more.setText(t("ذخیره و تست بعدی","Save and test next"));
        more.setOnClickListener(v->{
            if(test==null || !action.equals(key()) || !test.heard || test.upFrames<5)return;
            test.reverse=true;
            if(test.save(this,true)){
                Toast.makeText(this,t("مسیر ذخیره شد","Route saved"),Toast.LENGTH_SHORT).show();
                render();
            }
        });
        choices=add(outer,new LinearLayout(this),14);glass(choices);
        choices.setOrientation(LinearLayout.VERTICAL);
        reset=button(outer,false);
        reset.setText(t("ریست مسیرهای صوتی","Reset audio routes"));
        reset.setOnClickListener(v->{
            if(!CallRepository.callIDs().isEmpty()){
                Toast.makeText(this,t("ابتدا تماس را پایان دهید","End the call first"),Toast.LENGTH_SHORT).show();return;
            }
            new android.app.AlertDialog.Builder(this)
                .setMessage(t("همه مسیرهای تأییدشده پاک شوند؟ انتقال تماس تا تأیید مسیر جدید غیرفعال می‌شود.",
                    "Clear all verified routes? Forwarding will require a new verified route."))
                .setPositiveButton(t("پاک کردن","Clear"),(dialog,which)->{
                    if(CallRepository.callIDs().isEmpty()){AudioCalibration.reset(this);render();}
                }).setNegativeButton(android.R.string.cancel,null).show();
        });
        primary.setOnClickListener(v->perform());
        next.setOnClickListener(v->{
            if(test==null || !action.equals(key())) return;
            test.reject();
            recording=null;render();
        });
        setContentView(page);
    }
    @Override protected void onResume(){super.onResume();resumed=true;render();tick.run();}
    @Override protected void onPause(){
        resumed=false;title.removeCallbacks(tick);
        recording=null;
        if(test!=null) test.interruptIsolation(test.isolation);
        super.onPause();
    }
    private void stopTesting(){
        if(test==null)return;
        recording=null;
        confirming=null;
        test.stopKeepingVerified();
        test=null;
        render();
        int n=AudioCalibration.verified(this).length;
        Toast.makeText(this,n==0?t("تست متوقف شد. مسیری تأیید نشده است.","Stopped. No verified routes.") :
                t("تست متوقف شد. تعداد مسیرهای ذخیره‌شده: ","Stopped. Verified routes kept: ")+n,Toast.LENGTH_LONG).show();
    }
    @Override protected void onDestroy(){
        if(isFinishing() && test!=null) test.stopKeepingVerified();
        super.onDestroy();
    }
    private boolean permission(){return checkSelfPermission(Manifest.permission.RECORD_AUDIO)==PackageManager.PERMISSION_GRANTED;}
    private void arm(){
            String phone = android.telephony.PhoneNumberUtils.normalizeNumber(number.getText().toString());
            if (!phone.matches("[+]?[0-9]{7,15}") || android.telephony.PhoneNumberUtils.isEmergencyNumber(phone)) {
                number.setError(fa ? "شماره عادی مخاطب را وارد کنید" : "Enter a regular phone number");
                return;
            }
            if (!CallRepository.callIDs().isEmpty()) {
                number.setError(fa ? "اول تماس قبلی را پایان دهید" : "End the previous call first");
                return;
            }
            if (!ItamasBridgeManager.get(this).bridgeRunning() || !com.itamas.voble.VoBLEGatewayService.isPeerReady()) {
                number.setError(fa ? "پل صوتی و اتصال بلوتوث آیفون را بررسی کنید" : "Check the audio bridge and iPhone Bluetooth link");
                return;
            }
        test=AudioCalibration.arm(AudioCalibration.candidates(AutomaticCallRoute.prefersOutgoingScreening()),phone);
        ((android.view.inputmethod.InputMethodManager)getSystemService(INPUT_METHOD_SERVICE)).hideSoftInputFromWindow(number.getWindowToken(),0);
        if(!permission()) requestPermissions(new String[]{Manifest.permission.RECORD_AUDIO},18);
    }
    private String key(){
        if(test==null)return "setup";
        return test.step+"/"+test.profile+"/"+test.heard+"/"+test.isolated+"/"+(test.isolation!=null)+"/"+test.switching+"/"+test.exhaustedTx;
    }
    private void perform(){
        if(!action.equals(key())){render();return;}
        if(test==null) arm();
        else if(test.failed || AudioCalibration.session()!=test || (test.ended && (!test.heard || test.upFrames<5))){
            if(AudioCalibration.session()==test) AudioCalibration.cancel();
            test=null;
        } else if(test.switching) return;
        else if(test.heard){
            if(test.upFrames<5 || !(test.live()||test.ended))return;
            test.reverse=true;
            if(test.save(this)){
                Toast.makeText(this,t("مسیر دوطرفه ذخیره شد","Two-way route saved"),Toast.LENGTH_LONG).show();
                finish();return;
            }
        } else if(test.isolation!=null){
            if(confirming!=null || test.downFrames<5)return;
            confirming=test.isolation;
            MicComparison check=test.isolation;
            recording=null;
            if(releasing!=check) test.finishIsolation(check,false);
            else waitForRelease(test,check);
        }
        render();
    }

    private void waitForRelease(AudioCalibration owner, MicComparison check){
        if(!resumed || owner.isolation!=check)return;
        if(releasing==check) {
            primary.setEnabled(false);
            title.postDelayed(()->waitForRelease(owner,check),40);
        } else {
            owner.finishIsolation(check,false);
            render();
        }
    }

    private void monitor(AudioCalibration owner, MicComparison check){
        unavailable=!permission();
        if(unavailable)return;
        recording=check;
        releasing=check;
        new Thread(()->{
            AudioRecord recorder=null;
            try {
                int min=AudioRecord.getMinBufferSize(8000,AudioFormat.CHANNEL_IN_MONO,AudioFormat.ENCODING_PCM_16BIT);
                if(min<=0)return;
                recorder=new AudioRecord(MediaRecorder.AudioSource.MIC,8000,AudioFormat.CHANNEL_IN_MONO,
                        AudioFormat.ENCODING_PCM_16BIT,Math.max(min,3200));
                if(recorder.getState()!=AudioRecord.STATE_INITIALIZED || recording!=check)return;
                recorder.startRecording();
                if(recorder.getRecordingState()!=AudioRecord.RECORDSTATE_RECORDING)return;
                AudioDeviceInfo device=recorder.getRoutedDevice();
                if(device!=null && device.getType()!=AudioDeviceInfo.TYPE_BUILTIN_MIC)return;
                short[] samples=new short[160];
                while(recording==check && owner.isolation==check && owner.live() && !owner.switching){
                    int n=recorder.read(samples,0,samples.length,AudioRecord.READ_NON_BLOCKING);
                    if(n<0)return;
                    if(n==0){android.os.SystemClock.sleep(8);continue;}
                    if(check.microphone(samples,n)){
                        if(recording==check)owner.finishIsolation(check,true);
                        return;
                    }
                }
            } catch(RuntimeException ignored){
                // Some phones reserve the microphone for cellular calls.
            } finally {
                try { if(recorder!=null)recorder.release(); } finally { if(releasing==check)releasing=null; }
                if(recording==check)unavailable=true;
            }
        },"route-mic-check").start();
    }
    private void render(){
        if(test!=null && !test.heard && test.isolation==null && test.downFrames>=5
                && !test.switching && test.live() && releasing==null){
            test.startIsolation();
            if(test.isolation!=null)monitor(test,test.isolation);
        }
        if(test==null || confirming!=test.isolation)confirming=null;
        action=key();
        boolean setup=test==null;
        stopTest.setVisibility(setup?View.GONE:View.VISIBLE);
        choices.setVisibility(setup?View.VISIBLE:View.GONE);
        if(setup)updateChoices();
        boolean canContinue=!setup && test.heard && test.upFrames>=5 && !test.switching
                && !test.exhaustedTx && test.live() && test.hasNext();
        more.setVisibility(canContinue?View.VISIBLE:View.GONE);
        number.setVisibility(setup?View.VISIBLE:View.GONE);
        reset.setVisibility(setup && AudioCalibration.saved(this)!=0?View.VISIBLE:View.GONE);
        next.setVisibility(View.GONE);
        primary.setVisibility(View.VISIBLE);
        primary.setEnabled(true);primary.setAlpha(1f);
        status.setText("");
        if(setup){
            illustration.stage(0);title.setText(t("انتخاب مسیر صدا","Choose audio route"));
            progress.setProgress(0);
            int chosen=AudioCalibration.selection(this);
            route.setText(t("مسیرهای تأییدشده • ","Verified routes • ")+AudioCalibration.verified(this).length+
                    (chosen==0?t("   |   خودکار","   |   Auto"):"   |   #"+chosen));
            info.setText(t("شماره مخاطب را وارد کنید. اول صدای او را روی آیفون بررسی کنید، بعد با میکروفون آیفون «۱، ۲، ۳» بگویید.",
                    "Enter a contact’s number. Listen on iPhone, then say 1, 2, 3 into its microphone."));
            status.setText(t("تماس با تعرفه عادی است. گوشی‌ها را دور از هم نگه دارید. با مجوز میکروفون، نشت صدا هم‌زمان بررسی می‌شود. صدا ذخیره نمی‌شود.",
                    "Normal call charges apply. Keep the phones apart. Microphone permission enables a simultaneous leak check. No audio is saved."));
            primary.setText(t("آماده‌سازی تماس","Prepare test"));return;
        }
        MicComparison check=test.isolation;
        boolean tx=test.heard;
        int phase=tx?2:1;
        illustration.stage(phase);
        progress.setProgress(phase,true);
        title.setText(tx?t("۲  ·  ارسال از آیفون","2  ·  Send from iPhone"):t("۱  ·  دریافت روی آیفون","1  ·  Listen on iPhone"));
        route.setText((test.step+1)+" / "+test.order.length+"   ·   #"+test.profile+" "+audioRouteLabel(test.profile)+"   ·   ✓ "+AudioCalibration.verified(this).length);
        if(test.failed || AudioCalibration.session()!=test || (test.ended && (!tx || test.upFrames<5))){
            title.setText(t("تست کامل نشد","Test incomplete"));
            info.setText(t("مسیر دوطرفه تأیید نشد. تنظیم قبلی حفظ شد.","No two-way route confirmed. Previous settings kept."));
            primary.setText(t("شروع دوباره","Start again"));return;
        }
        if(!test.live() && !test.ended){
            progress.setProgress(0);title.setText(t("انتظار برای تماس","Waiting for call"));
            info.setText(t("از iTamas آیفون با شماره زیر تماس بگیرید و به این صفحه برگردید. از مخاطب بخواهید چند عدد دلخواه بگوید. صدای شما تا مرحله ارسال قطع است.",
                    "Call this number from iTamas on iPhone and return here. Ask your contact to say some numbers. Your microphone stays muted until the send test.")+"\n\n"+test.number);
            primary.setVisibility(View.GONE);return;
        }
        if(test.rejectedMicProfile!=0)status.setText(t("آخرین مسیر ردشده به دلیل نشت صدا • ","Last route rejected for mic leakage • ")+audioRouteLabel(test.rejectedMicProfile));
        if(test.switching){
            info.setText(tx?t("در حال تغییر مسیر ارسال…","Changing send route…"):t("در حال اتصال مسیر…","Connecting route…"));
            primary.setVisibility(View.GONE);return;
        }
        next.setVisibility(test.ended?View.GONE:View.VISIBLE);
        next.setText(tx&&!test.exhaustedTx?t("ارسال بعدی","Next send route"):t("مسیر بعدی","Next route"));
        if(test.exhaustedTx){
            info.setText(t("همه حالت‌های ارسال این مسیر بررسی شدند.","All send options for this route have been tried."));
            primary.setVisibility(View.GONE);return;
        }
        if(tx){
            info.setText(t("با میکروفون آیفون چند بار بگویید «۱، ۲، ۳». آیا مخاطب هر سه عدد را واضح شنید؟",
                    "Repeat 1, 2, 3 into the iPhone microphone. Did your contact hear all three clearly?"));
            primary.setText(t("بله، ذخیره و پایان","Yes, save and finish"));primary.setEnabled(test.upFrames>=5);
            next.setText(t("نه، ارسال بعدی","No, try next send route"));
        } else {
            info.setText(t("صدای مخاطب را واضح از آیفون می‌شنوید؟ اگر صدای خودتان را از میکروفون اندروید شنیدید، «نه» را بزنید.",
                    "Can you hear your contact clearly on iPhone? Choose No if you hear the Android microphone."));
            primary.setText(t("بله، تست میکروفون","Yes, test microphone"));
            primary.setEnabled(check!=null && confirming==null && test.downFrames>=5);
            next.setText(t("نه، روش بعدی","No, next method"));
            if(check==null && test.rejectedMicProfile==0)status.setText(t("در انتظار صدای مخاطب…","Waiting for incoming speech…"));
            if(check!=null)status.setText(unavailable || !check.hasMic ?
                    t("بررسی نشت صدا با گوش دادن","Check for microphone leakage by listening") :
                    t("بررسی هم‌زمان نشت صدا","Checking microphone leakage"));
        }
        primary.setAlpha(primary.isEnabled()?1f:0.5f);
    }
    private String audioRouteLabel(int id) {
        if (id == 0) return AppLocalization.isPersian() ? "خودکار" : "Automatic";
        if (id == 7) return "Direct Telephony";
        int base = AudioCalibration.base(id);
        int rx = AudioCalibration.rx(id);
        int tx = AudioCalibration.tx(id);
        int[] rates = {8, 16, 48};
        return ((base >= 4 && base <= 6) || base >= 14 ? "Screening" : "Redirect")
                + (AudioCalibration.explicit(id) ? " + RX" : "") + (id>37 ? " Stereo" : "") + " · " + rates[rx] + "/" + rates[tx] + " kHz";
    }

}
