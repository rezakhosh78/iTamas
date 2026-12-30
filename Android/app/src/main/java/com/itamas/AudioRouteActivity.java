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
    private boolean fa, resumed;
    private AudioCalibration test;
    private EditText number;
    private TextView title, info, route, status;
    private Button primary, next, reset, more;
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
            text(choices,15,0xffffcf86).setText(t("مسیر تأییدشده‌ای ندارید. برای انتقال تماس ابتدا یک مسیر را تست و ذخیره کنید.",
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
            row.setTextColor(id==chosen?0xff77e3cc:Color.WHITE);
            row.setText(id==0?t("خودکار • فقط مسیرهای تأییدشده","Automatic · verified routes only"):
                    (i+1)+"   ·   #"+id+"   "+audioRouteLabel(id));
            if(id==chosen)group.check(row.getId());
            row.setOnClickListener(v->{AudioCalibration.select(this,id);render();});
        }
        text(choices,14,0xffbdcddd).setText(chosen==0?
            t("اولویت به ترتیب ذخیره است. در صورت خرابی، مسیر بعدی امتحان می‌شود.","Saved order sets priority. A failed route switches to the next verified one."):
            t("در حالت دستی فقط مسیر انتخابی استفاده می‌شود.","Manual mode uses only the selected route."));
    }
    private ProgressBar progress;
    private volatile MicComparison recording;
    private volatile boolean unavailable;
    private volatile MicComparison releasing;
    private String action="";
    private final Runnable tick=new Runnable(){
        public void run(){ if(resumed){render();title.postDelayed(this,250);} }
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
        b.setTextColor(filled?Color.BLACK:Color.WHITE);
        GradientDrawable bg=new GradientDrawable();
        bg.setCornerRadius(dp(18));bg.setColor(filled?0xff77e3cc:0xff243345);
        b.setBackground(bg);return b;
    }
    @Override protected void onCreate(android.os.Bundle state){
        super.onCreate(state);
        fa=AppLocalization.isPersian();
        test=AudioCalibration.session();
        ScrollView scroll=new ScrollView(this);
        scroll.setBackgroundColor(0xff101923);
        scroll.setLayoutDirection(fa?View.LAYOUT_DIRECTION_RTL:View.LAYOUT_DIRECTION_LTR);
        scroll.setOnApplyWindowInsetsListener((v,in)->{
            v.setPadding(in.getSystemWindowInsetLeft(),in.getSystemWindowInsetTop(),
                         in.getSystemWindowInsetRight(),in.getSystemWindowInsetBottom());
            return in;
        });
        LinearLayout box=new LinearLayout(this);
        box.setOrientation(LinearLayout.VERTICAL); box.setPadding(dp(22),dp(16),dp(22),dp(28));
        scroll.addView(box);
        TextView back=text(box,16,0xff77e3cc);
        back.setText(t("بازگشت به تنظیمات","Back to settings"));
        back.setMinHeight(dp(44));back.setOnClickListener(v->finish());
        title=text(box,26,Color.WHITE);
        title.setTypeface(null,android.graphics.Typeface.BOLD);
        progress=add(box,new ProgressBar(this,null,android.R.attr.progressBarStyleHorizontal),18);
        progress.setMax(3);
        progress.setProgressTintList(android.content.res.ColorStateList.valueOf(0xff77e3cc));
        route=text(box,14,0xff77e3cc);
        info=text(box,18,Color.WHITE);
        number=add(box,new EditText(this),16);
        number.setInputType(android.text.InputType.TYPE_CLASS_PHONE);
        number.setHint(t("شماره مخاطب آزمایش","Test contact number"));
        number.setSingleLine();number.setTextDirection(View.TEXT_DIRECTION_LTR);
        number.setTextColor(Color.WHITE);number.setHintTextColor(0xffafbfcd);
        status=text(box,15,0xffbdcddd);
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
        choices=add(box,new LinearLayout(this),6);
        choices.setOrientation(LinearLayout.VERTICAL);
        reset=button(box,false);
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
            MicComparison check=test.isolation;
            if(check!=null) test.finishIsolation(check,true);
            else test.reject();
            recording=null;render();
        });
        setContentView(scroll);
    }
    @Override protected void onResume(){super.onResume();resumed=true;tick.run();}
    @Override protected void onPause(){
        resumed=false;title.removeCallbacks(tick);
        recording=null;
        if(test!=null) test.interruptIsolation(test.isolation);
        super.onPause();
    }
    @Override protected void onDestroy(){
        if(isFinishing() && test!=null && AudioCalibration.session()==test) AudioCalibration.cancel();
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
            if(!test.canConfirmIsolation())return;
            MicComparison check=test.isolation;
            recording=null;
            if(releasing!=check) test.finishIsolation(check,false);
            else waitForRelease(test,check);
        } else if(test.isolated) test.beginReverse();
        else {
            test.startIsolation();
            if(test.isolation!=null) monitor(test,test.isolation);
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
        action=key();
        boolean setup=test==null;
        choices.setVisibility(setup?View.VISIBLE:View.GONE);
        if(setup)updateChoices();
        boolean canContinue=!setup && test.heard && test.upFrames>=5 && !test.switching
                && !test.exhaustedTx && test.live() && test.step+1<test.order.length;
        more.setVisibility(canContinue?View.VISIBLE:View.GONE);
        number.setVisibility(setup?View.VISIBLE:View.GONE);
        reset.setVisibility(setup && AudioCalibration.saved(this)!=0?View.VISIBLE:View.GONE);
        next.setVisibility(View.GONE);
        primary.setVisibility(View.VISIBLE);
        primary.setEnabled(true);primary.setAlpha(1f);
        status.setText("");
        if(setup){
            title.setText(t("مسیریابی صدای تماس","Call audio routing"));
            progress.setProgress(0);
            int chosen=AudioCalibration.selection(this);
            route.setText(t("مسیرهای تأییدشده • ","Verified routes • ")+AudioCalibration.verified(this).length+
                    (chosen==0?t("   |   خودکار","   |   Auto"):"   |   #"+chosen));
            info.setText(t("شماره یک نفر مورداعتماد را وارد کنید. در یک تماس عادی ابتدا صدای مخاطب و بعد میکروفون آیفون را جداگانه تست می‌کنیم. گوشی‌ها را از هم دور نگه دارید. از قبل هماهنگ کنید مخاطب چند عدد بگوید، ۱۰ ثانیه سکوت کند و دوباره عدد بگوید.",
                    "Enter a trusted contact’s number. In one regular call, test incoming speech and the iPhone microphone separately. Keep the phones apart. Agree beforehand that your contact will say numbers, pause for 10 seconds, then repeat."));
            status.setText(t("هزینه تماس عادی است. اجازه میکروفون برای مقایسه موقت صداست. صدا ذخیره نمی‌شود. بدون مجوز، بررسی دستی است.",
                    "Normal call charges apply. Microphone access enables temporary comparison without saving audio. Otherwise check manually."));
            primary.setText(t("آماده‌سازی تماس","Prepare test"));return;
        }
        MicComparison check=test.isolation;
        boolean tx=test.heard;
        int phase=tx?3:check!=null?2:1;
        progress.setProgress(phase);
        title.setText(tx?t("۳  ·  ارسال از آیفون","3  ·  Send from iPhone"):check!=null?t("۲  ·  بررسی میکروفون اندروید","2  ·  Android microphone check"):t("۱  ·  دریافت روی آیفون","1  ·  Receive on iPhone"));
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
            info.setText(t("عدد زیر را فقط نزدیک آیفون بخوانید. اگر مخاطب آن را درست تکرار کرد و صدای اندروید را نشنید، ذخیره کنید.",
                    "Read this number into the iPhone only. Save if your contact repeats it correctly and cannot hear the Android mic.")+"\n\n"+test.challenge);
            primary.setText(t("ذخیره و پایان","Save and finish"));primary.setEnabled(test.upFrames>=5);
        } else if(check!=null){
            info.setText(t("مخاطب ساکت بماند. کنار میکروفون اندروید چند ثانیه صحبت کنید. با هدفون آیفون گوش کنید. اگر صدایتان را شنیدید مسیر را رد کنید.",
                    "Keep your contact silent. Speak near Android for several seconds. Listen through iPhone headphones. Reject if you hear yourself."));
            status.setText(unavailable||!check.hasMic?t("مرجع میکروفون در دسترس نیست یا ساکت است. حتماً دستی بررسی کنید.","Mic reference unavailable or silent. Check manually."):t("در حال مقایسه صداها. شنیدن صدای خودتان را هم بررسی کنید.","Comparing audio. Also listen for your own voice."));
            primary.setText(t("صدای خودم را نشنیدم","I did not hear myself"));primary.setEnabled(test.canConfirmIsolation() && (recording==check || releasing!=check));
            next.setText(t("صدای خودم را شنیدم، رد مسیر","Heard myself · Reject"));
        } else {
            info.setText(test.isolated?t("دوباره صدای مخاطب را روی آیفون بررسی کنید. اگر واضح است، تست ارسال را شروع کنید.","Check your contact’s voice again on iPhone. If clear, start the send test."):
                t("فقط مخاطب صحبت کند. اگر عددهایی را که می‌گوید روی آیفون واضح می‌شنوید، تأیید کنید. با شروع سکوت مخاطب دکمه را بزنید.",
                "Only your contact should speak. Confirm if you hear their numbers clearly on iPhone. Tap when they pause."));
            primary.setText(test.isolated?t("تأیید دریافت و شروع ارسال","Confirm receive · Test send"):t("شنیدم، بررسی میکروفون","Heard clearly · Check mic"));
            primary.setEnabled(test.downFrames>=5);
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
                + (id >= 20 ? " + RX" : "") + " · " + rates[rx] + "/" + rates[tx] + " kHz";
    }

}
