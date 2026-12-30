package com.itamas;

import android.app.Activity;
import android.view.*;
import android.widget.*;
import android.graphics.Color;
import android.graphics.drawable.GradientDrawable;

public final class AudioRouteActivity extends Activity {
    private boolean fa, resumed, dark;
    private int ink, accent, muted;
    private AudioPathIllustration illustration;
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
    private Button reset, stopTest;
    private RouteAnswerButton primary,next;
    private LinearLayout choices;
    private CheckBox reinforced;
    private android.graphics.Typeface vazir,bold;
    private LinearLayout meters;
    private ProgressBar rxMeter,txMeter;
    private ProgressBar meter(String label,int color){
        LinearLayout row=add(meters,new LinearLayout(this),5);
        row.setGravity(Gravity.CENTER_VERTICAL);
        TextView name=new TextView(this);
        name.setText(label);name.setTypeface(vazir);name.setTextSize(13);name.setTextColor(ink);
        row.addView(name,new LinearLayout.LayoutParams(dp(102),-2));
        ProgressBar bar=new ProgressBar(this,null,android.R.attr.progressBarStyleHorizontal);
        bar.setMax(100);
        bar.setProgressTintList(android.content.res.ColorStateList.valueOf(color));
        row.addView(bar,new LinearLayout.LayoutParams(0,dp(14),1));
        return bar;
    }
    private String choicesKey="";
    private void updateChoices(){
        int[] routes=AudioCalibration.verified(this);
        int chosen=AudioCalibration.selection(this);
        String signature=java.util.Arrays.toString(routes)+"/"+chosen;
        for(int id:routes)signature+=(AudioCalibration.reinforced(this,id)?"1":"0")+AudioCalibration.savedMute(this,id);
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
                    (i+1)+"   ·   #"+id+"   "+audioRouteLabel(id)+" · "+guardLabel(AudioCalibration.reinforced(this,id))+" · "+muteLabel(AudioCalibration.savedMute(this,id)));
            if(id==chosen)group.check(row.getId());
            row.setOnClickListener(v->{AudioCalibration.select(this,id);render();});
        }
        text(choices,14,muted).setText(chosen==0?
            t("اولویت به ترتیب ذخیره است. در صورت خرابی، مسیر بعدی امتحان می‌شود.","Saved order sets priority. A failed route switches to the next verified one."):
            t("در حالت دستی فقط مسیر انتخابی استفاده می‌شود.","Manual mode uses only the selected route."));
    }
    private ProgressBar progress;
    private String action="";
    private final Runnable tick=new Runnable(){
        private String previous="";
        public void run(){
            if(!resumed)return;
            if(test!=null){
                rxMeter.setProgress(test.level(false),true);
                txMeter.setProgress(test.level(true),true);
                String state=key()+"/"+test.digitalSilence+"/"+test.live()+"/"+test.ended+"/"+test.failed+"/"+
                    (AudioCalibration.session()==test)+"/"+(test.downFrames>=5)+"/"+(test.upFrames>=5);
                if(!state.equals(previous)){previous=state;render();}
            } else previous="";
            title.postDelayed(this,150);
        }
    };
    private String t(String persian,String english){return fa?persian:english;}
    private int dp(int x){return Math.round(getResources().getDisplayMetrics().density*x);}
    private <T extends View> T add(LinearLayout box,T v,int gap){
        LinearLayout.LayoutParams lp=new LinearLayout.LayoutParams(-1,-2);
        if(v instanceof TextView field)field.setTypeface(vazir);
        lp.topMargin=dp(gap); box.addView(v,lp); return v;
    }
    private TextView text(LinearLayout box,int size,int color){
        TextView v=add(box,new TextView(this),14);
        v.setTextSize(size);v.setTextColor(color);v.setLineSpacing(dp(3),1);
        return v;
    }
    private Button button(LinearLayout box,boolean filled){
        return style(add(box,new Button(this),12),filled);
    }
    private <B extends Button> B style(B b, boolean filled){
        b.setTypeface(bold);b.setAllCaps(false); b.setMinHeight(dp(52)); b.setTextSize(16);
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
        vazir=android.graphics.Typeface.createFromAsset(getAssets(),"fonts/Vazirmatn-Regular.ttf");
        bold=android.graphics.Typeface.createFromAsset(getAssets(),"fonts/Vazirmatn-Bold.ttf");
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
        stopTest.setText(t("بستن و ذخیره","Close and save"));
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
        title.setTypeface(bold);
        progress=add(intro,new ProgressBar(this,null,android.R.attr.progressBarStyleHorizontal),2);
        progress.setMax(3);
        progress.setProgressTintList(android.content.res.ColorStateList.valueOf(accent));
        route=text(intro,14,accent);route.setGravity(Gravity.CENTER);
        box=add(outer,new LinearLayout(this),14);glass(box);
        info=text(box,18,ink);info.setTypeface(bold);
        meters=add(box,new LinearLayout(this),6);meters.setOrientation(LinearLayout.VERTICAL);
        rxMeter=meter(t("دریافت از تماس","Call input"),accent);
        txMeter=meter(t("میکروفون آیفون","iPhone mic"),dark?0xff67eaca:0xff00856e);
        number=add(box,new EditText(this),16);
        number.setInputType(android.text.InputType.TYPE_CLASS_PHONE);
        number.setHint(t("شماره مخاطب آزمایش","Test contact number"));
        number.setSingleLine();number.setTextDirection(View.TEXT_DIRECTION_LTR);
        number.setTextColor(ink);number.setHintTextColor(muted);number.setBackgroundTintList(android.content.res.ColorStateList.valueOf(accent));
        status=text(box,15,muted);
        reinforced=add(box,new CheckBox(this),10);
        reinforced.setTextColor(ink);
        reinforced.setText(t("کنترل تقویت‌شدهٔ نشتی · ","Enhanced leak guard · ")+android.os.Build.MODEL);
        reinforced.setChecked(test!=null?test.reinforced:AudioCalibration.deviceDefault(this));
        primary=style(add(box,new RouteAnswerButton(this,true,dark),12),true);
        next=style(add(box,new RouteAnswerButton(this,false,dark),12),false);
        choices=add(outer,new LinearLayout(this),14);glass(choices);
        choices.setOrientation(LinearLayout.VERTICAL);
        reset=button(outer,false);
        reset.setText(t("ریست مسیرهای صوتی","Reset audio routes"));
        reset.setOnClickListener(v->{
            if(!CallRepository.callIDs().isEmpty()){
                Toast.makeText(this,t("ابتدا تماس را پایان دهید","End the call first"),Toast.LENGTH_SHORT).show();return;
            }
            android.app.AlertDialog dialogBox=new android.app.AlertDialog.Builder(this)
                .setMessage(t("همه مسیرهای تأییدشده پاک شوند؟ انتقال تماس تا تأیید مسیر جدید غیرفعال می‌شود.",
                    "Clear all verified routes? Forwarding will require a new verified route."))
                .setPositiveButton(t("پاک کردن","Clear"),(dialog,which)->{
                    if(CallRepository.callIDs().isEmpty()){AudioCalibration.reset(this);render();}
                }).setNegativeButton(android.R.string.cancel,null).show();
            TextView message=dialogBox.findViewById(android.R.id.message);
            if(message!=null)message.setTypeface(vazir);
            dialogBox.getButton(android.content.DialogInterface.BUTTON_POSITIVE).setTypeface(bold);
            dialogBox.getButton(android.content.DialogInterface.BUTTON_NEGATIVE).setTypeface(bold);

        });
        primary.setOnClickListener(v->perform());
        next.setOnClickListener(v->{
            if(test==null || !action.equals(key())) return;
            if(test.reverse)test.reportLeak(this); else test.reject();
            render();
        });
        setContentView(page);
    }
    @Override protected void onResume(){super.onResume();resumed=true;render();tick.run();}
    @Override protected void onPause(){
        resumed=false;title.removeCallbacks(tick);
        super.onPause();
    }
    private void stopTesting(){
        if(test==null)return;
        test.stopKeepingVerified();
        test=null;
        render();
        int n=AudioCalibration.verified(this).length;
        Toast.makeText(this,n==0?t("تست متوقف شد. مسیری تأیید نشده است.","Stopped. No verified routes.") :
                t("تست متوقف شد. تعداد مسیرهای ذخیره‌شده: ","Stopped. Verified routes kept: ")+n,Toast.LENGTH_LONG).show();
        finish();
    }
    @Override protected void onDestroy(){
        if(isFinishing() && test!=null) test.stopKeepingVerified();
        super.onDestroy();
    }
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
        test=AudioCalibration.armForDevice(this,AudioCalibration.testPlan(AutomaticCallRoute.prefersOutgoingScreening(),
                android.os.Build.MANUFACTURER+" "+android.os.Build.MODEL+" "+android.os.Build.HARDWARE+" "+android.os.Build.BOARD+" "+
                (android.os.Build.VERSION.SDK_INT>=31?android.os.Build.SOC_MODEL:""),new java.util.Random()),phone,reinforced.isChecked());
        ((android.view.inputmethod.InputMethodManager)getSystemService(INPUT_METHOD_SERVICE)).hideSoftInputFromWindow(number.getWindowToken(),0);
    }
    private String key(){
        if(test==null)return "setup";
        return test.step+"/"+test.muteMethod+"/"+test.profile+"/"+test.heard+"/"+test.reverse+"/"+test.switching+"/"+test.unavailable;
    }
    private void perform(){
        if(!action.equals(key())){render();return;}
        if(test==null) arm();
        else if(test.failed || AudioCalibration.session()!=test || test.ended){
            if(AudioCalibration.session()==test) AudioCalibration.cancel();
            test=null;
        } else if(test.switching) return;
        else if(test.unavailable){test.retryCurrent();}
        else if(test.reverse){
            if(test.confirmQuiet(this)){
                Toast.makeText(this,t("مسیر تأیید و ذخیره شد","Route verified and saved"),Toast.LENGTH_SHORT).show();
                if(test.accepted){finish();return;}
            }
        } else if(test.heard){
            test.confirmSend();
        } else test.beginReverse();
        render();
    }

    private void render(){
        action=key();
        boolean setup=test==null;
        String question=setup || test.ended || test.failed || !test.live() || test.switching
                || test!=AudioCalibration.session() ? "" :
                test.profile+"/"+test.heard+"/"+test.reverse+"/"+test.muteMethod;
        primary.question(question);
        next.question(question);
        stopTest.setVisibility(setup?View.GONE:View.VISIBLE);
        choices.setVisibility(setup?View.VISIBLE:View.GONE);
        if(setup)updateChoices();
        reinforced.setVisibility(setup?View.VISIBLE:View.GONE);
        meters.setVisibility(!setup && test.live() && !test.switching && !test.unavailable?View.VISIBLE:View.GONE);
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
            route.setText(android.os.Build.MODEL+" · "+t("مسیرهای تأییدشده • ","Verified routes • ")+AudioCalibration.verified(this).length+
                    (chosen==0?t("   |   خودکار","   |   Auto"):"   |   #"+chosen));
            info.setText(t("تست یک تماس دوطرفه است. مخاطب از ابتدا صدای شما را می‌شنود. شماره مخاطب را وارد کنید. اول صدای او را روی آیفون بررسی کنید، بعد با آیفون «۱، ۲، ۳» بگویید و در آخر بی‌صدا بودن اندروید را بررسی کنید.",
                    "The test is a two-way call. Your contact can hear you from the start. Enter a contact’s number. Listen on iPhone, say 1, 2, 3, then check Android for sound leakage."));
            status.setText(t("هر دو حالت خروجی اندروید را می‌بندند. حالت تقویت‌شده هر ۱۰۰ میلی‌ثانیه بررسی می‌کند و باتری بیشتری مصرف می‌کند. تا وقتی پاسخ ندهید مسیر عوض نمی‌شود. گوشی‌ها را دور از هم نگه دارید. اگر وضعیت خروجی اندروید مشخص نشود، مسیر رد می‌شود. تماس با تعرفهٔ عادی است.",
                    "Both modes mute Android. Enhanced checks every 100 ms and uses more battery. The route only changes when you respond. Keep the phones apart. Unverifiable Android output routes are rejected. Normal call charges apply."));
            if(chosen==0 && AudioCalibration.saved(this)==0)
                status.setText(t("اول اینجا تست را آماده کنید، سپس از آیفون با همان شماره تماس بگیرید. تماس عادی بعد از ذخیرهٔ یک مسیر فعال می‌شود.",
                    "Prepare the test here, then dial the same number on iPhone. Regular calls require one saved route."));
            primary.setText(t("آماده‌سازی تماس","Prepare test"));return;
        }
        boolean tx=test.heard;
        int phase=test.reverse?3:tx?2:1;
        illustration.stage(phase);
        progress.setProgress(phase,true);
        title.setText(test.reverse?t("مرحله ۳ · بررسی نشتی صدا","Step 3 · Android sound leakage"):
                tx?t("مرحله ۲ · ارسال صدای آیفون","Step 2 · Send from iPhone"):
                t("مرحله ۱ · دریافت صدا در آیفون","Step 1 · Listen on iPhone"));
        route.setText(android.os.Build.MODEL+" · "+guardLabel(test.reinforced)+"\n"+(test.step+1)+" / "+test.order.length+"   ·   #"+test.profile+" "+audioRouteLabel(test.profile)+"   ·   ✓ "+AudioCalibration.verified(this).length);
        if(test.failed || AudioCalibration.session()!=test || test.ended){
            title.setText(t("تست کامل نشد","Test incomplete"));
            info.setText(t("مسیرهای تأییدشده ذخیره شده‌اند. مسیر ناتمام ذخیره نشد.","Verified routes kept. The unfinished route was not saved."));
            primary.setText(t("شروع دوباره","Start again"));return;
        }
        if(!test.live() && !test.ended){
            progress.setProgress(0);title.setText(t("انتظار برای تماس","Waiting for call"));
            info.setText(t("از iTamas آیفون با شماره زیر تماس بگیرید و به این صفحه برگردید. از مخاطب بخواهید چند عدد دلخواه بگوید. میکروفون آیفون از شروع تماس فعال است.",
                    "Call this number from iTamas on iPhone and return here. Ask your contact to say some numbers. The iPhone microphone is live from the start of the call.")+"\n\n"+test.number);
            primary.setVisibility(View.GONE);return;
        }
        
        if(test.switching){
            info.setText(test.reverse?t("در حال تغییر روش قطع صدا…","Switching mute method…"):tx?t("در حال بررسی اتصال…","Checking connection…"):t("در حال اتصال مسیر…","Connecting route…"));
            primary.setVisibility(View.GONE);return;
        }
        next.setVisibility(View.VISIBLE);
        primary.setText(t("بله","Yes"));
        next.setText(t("خیر","No"));
        if(test.unavailable){
            info.setText(t("مسیر باز نشد یا ارتباط صوتی متوقف شد. همین مسیر دوباره امتحان شود؟",
                    "Audio could not start or stopped. Retry this route?"));
            status.setText(test.reverse?t("«خیر» روش قطع صدای بعدی را امتحان می‌کند.","No tries the next mute method."):
                    t("«خیر» به مسیر بعدی می‌رود. اتصال آیفون و فعال بودن تماس را بررسی کنید.","No skips this route. Check the call and iPhone connection."));return;
        }
        if(test.reverse){
            route.append("\n"+t("روش قطع صدا ","Mute method ")+(test.muteAttempt+1)+" / "+AudioCalibration.MUTE_COUNT+" · "+muteLabel(test.muteMethod));
            primary.setEnabled(test.downFrames>=5 && test.upFrames>=5);
            info.setText(t("آیا اندروید کاملاً بی‌صداست؟","Is the Android phone completely silent?"));
            status.setText(t("دوباره از دو طرف صحبت کنید. فقط اگر مکالمه دوطرفه است و اندروید کاملاً ساکت است «بله» را بزنید. «خیر» روش قطع صدای بعدی را روی همین مسیر امتحان می‌کند. پس از آخرین روش، مسیر عوض می‌شود.",
                "Speak on both ends again. Choose Yes only for clear two-way audio and a silent Android. No tries another mute method before changing routes."));
        } else if(tx){
            info.setText(t("آیا صدای شما از آیفون به مخاطب منتقل می‌شود؟","Can your contact hear you from the iPhone?"));
            status.setText(t("با میکروفون آیفون «۱، ۲، ۳» بگویید و از مخاطب بخواهید عددها را تکرار کند.","Say 1, 2, 3 into the iPhone and ask your contact to repeat them."));
            primary.setEnabled(test.upFrames>=5);
        } else {
            info.setText(t("آیا صدای مخاطب در آیفون شنیده می‌شود؟","Can you hear your contact on the iPhone?"));
            primary.setEnabled(test.downFrames>=5);
            status.setText(test.downFrames<5?t("در انتظار صدای مخاطب…","Waiting for incoming speech…"):
                    t("اگر صدای میکروفون اندروید را به‌جای مخاطب می‌شنوید، «خیر» را بزنید.","Choose No if you hear the Android microphone instead of your contact."));
        }
        if(tx && !primary.isEnabled())status.append(t("\nبرای تأیید، هر دو طرف چند کلمه صحبت کنید.","\nBoth sides should speak before confirming."));
        if(test.digitalSilence){
            status.setText(t("اندروید از تماس فقط سکوت دیجیتال می‌گیرد. از مخاطب بخواهید صحبت کند. اگر نشانگر دریافت حرکت نکرد، «خیر» را بزنید.",
                "Android is receiving all-zero call audio. Ask the other person to speak. If the input stays flat, choose No."));
            primary.setEnabled(false);
        }
        primary.setAlpha(primary.isEnabled()?1f:0.5f);
    }
    private String muteLabel(int method){
        return switch(method){
            case 1 -> t("قطع جریان مکالمه","Voice stream mute");
            case 2 -> t("صفر کردن حجم صدا و قطع جریان","Zero volume and mute");
            default -> t("محافظ خروجی دستگاه","Device output guard");
        };
    }
    private String guardLabel(boolean strong){
        return strong?t("محافظ تقویت‌شده","Enhanced"):t("محافظ استاندارد","Standard");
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
