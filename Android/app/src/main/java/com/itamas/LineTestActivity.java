package com.itamas;

import android.app.*;
import android.content.*;
import android.graphics.*;
import android.graphics.drawable.GradientDrawable;
import android.net.Uri;
import android.os.*;
import android.speech.tts.*;
import android.telecom.*;
import android.telephony.*;
import android.view.*;
import android.widget.*;
import com.itamas.voble.VoBLEPCMBridgeSession;
import java.io.*;
import java.util.*;
import java.util.concurrent.*;

public final class LineTestActivity extends Activity {
    private static volatile LineTestActivity current;
    private volatile String pending="", id="", answer="";
    private volatile boolean stopped, held, visible;
    private volatile long expires;
    private volatile int holds;
    private volatile PhoneAccountHandle account;
    private TextView status;
    private Button hold,stop;
    private LinearLayout choices,challenge;
    private EditText number,code;
    private final boolean fa=AppLocalization.isPersian();
    private final Handler main=new Handler(Looper.getMainLooper());
    private String tr(String f,String e){return fa?f:e;}
    private int dp(int x){return Math.round(x*getResources().getDisplayMetrics().density);}
    private static long now(){return SystemClock.elapsedRealtime();}
    private static String digits(String s){return PhoneNumberUtils.normalizeNumber(s);}
    static synchronized boolean claim(String key,Call call){
        LineTestActivity a=current;
        if(a==null || call.getDetails()==null || !java.util.Objects.equals(call.getDetails().getAccountHandle(),a.account) || a.pending.isEmpty() || !a.id.isEmpty() || now()>a.expires
                || !CallRepository.isOutgoing(key) || !a.pending.equals(digits(CallRepository.number(key)))
                || CallRepository.callIDs().size()!=1)return false;
        a.id=key;
        a.pending="";
        iTamasInCallService.refreshAudioPolicy();
        if(a.stopped)CallRepository.disconnect(key);
        return true;
    }
    static boolean owns(String key){
        LineTestActivity a=current;
        return a!=null && key!=null && !key.isEmpty() && key.equals(a.id);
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
        add(choices,new TextView(this),tr("۱  •  تلفن گویای اپراتور\nواکنش منو به کلید ۱ تخمینی از انتقال صداست. این آزمون به آیفون نیاز ندارد.","1  •  Operator menu\nA response to key 1 is indirect evidence only. No iPhone required."),15);
        button(choices,tr("انتخاب سیم‌کارت و تأیید تماس","Choose SIM and review call"),()->accounts(true));
        add(choices,new TextView(this),tr("۲  •  تماس با دوست\nبا رضایت دوستتان، از او بخواهید هنگام شنیدن بوق علامت بدهد و سه رقم را از طریق پیام برایتان بفرستد. گوشی‌ها را از هم دور نگه دارید.","2  •  Call a friend\nGet their consent. Ask them to signal during the tone and text back three digits. Keep phones apart."),15);
        number=add(choices,new EditText(this),"",19);number.setHint(tr("شماره دوست","Friend’s number"));
        number.setHintTextColor(0xffacbfd3);number.setInputType(android.text.InputType.TYPE_CLASS_PHONE);
        button(choices,tr("آزمون با دوست","Test with friend"),()->accounts(false));
        button(choices,tr("بازگشت به انتخاب خودکار","Reset to automatic"),()->{AutomaticCallRoute.forgetTest();summary("");});
        button(choices,tr("بستن","Close"),this::finish);
        hold=button(base,tr("هنگام شنیدن بوق نگه دارید","Hold during tone"),()->{});
        hold.setOnTouchListener((v,e)->{
            if(e.getActionMasked()==MotionEvent.ACTION_DOWN)held=true;
            if(e.getActionMasked()==MotionEvent.ACTION_CANCEL||e.getActionMasked()==MotionEvent.ACTION_UP)held=false;
            v.setAlpha(held?.55f:1f);return true;
        });
        challenge=box(base);
        code=add(challenge,new EditText(this),"",21);code.setInputType(android.text.InputType.TYPE_CLASS_NUMBER);
        button(challenge,tr("بررسی سه رقم","Check digits"),()->answer=digits(code.getText().toString()));
        button(challenge,tr("نشنید یا اکو داشت","Not heard or echo"),()->answer="fail");
        stop=button(base,tr("توقف و قطع تماس آزمایشی","Stop and end test call"),this::cancel);
        summary("");
    }
    private void summary(String s){
        choices.setVisibility(View.VISIBLE);stop.setVisibility(View.GONE);hold.setVisibility(View.GONE);challenge.setVisibility(View.GONE);
        int mode=AutomaticCallRoute.selected();
        status.setText(s+"\n"+(mode==0?tr("انتخاب خودکار فعال است","Automatic selection active"):
            tr("مسیر ذخیره‌شده ","Saved route ")+mode+(AutomaticCallRoute.evidence()==2?tr(" • تأیید عدد"," • digits verified"):tr(" • احتمالی"," • provisional"))));
    }
    protected void onResume(){super.onResume();visible=true;}
    protected void onPause(){visible=false;super.onPause();}
    protected void onDestroy(){cancel();super.onDestroy();}
    private void cancel(){stopped=true;endCall();}
    private void endCall(){
        String key=id;
        if(!key.isEmpty() && CallRepository.isLocallyOwnedOnAndroid(key))CallRepository.disconnect(key);
    }
    private void accounts(boolean auto){
        try{
            TelecomManager tm=getSystemService(TelecomManager.class);
            if(!getPackageName().equals(tm.getDefaultDialerPackage()))throw new IllegalStateException();
            List<PhoneAccountHandle> sims=new ArrayList<>();List<String> labels=new ArrayList<>();
            for(PhoneAccountHandle h:tm.getCallCapablePhoneAccounts()){
                PhoneAccount p=tm.getPhoneAccount(h);
                if(p!=null && p.hasCapabilities(PhoneAccount.CAPABILITY_SIM_SUBSCRIPTION)){sims.add(h);labels.add(p.getLabel().toString());}
            }
            if(sims.isEmpty())throw new IllegalStateException();
            new AlertDialog.Builder(this).setTitle(tr("انتخاب سیم‌کارت","Choose SIM")).setItems(labels.toArray(new String[0]),
                (d,i)->confirm(auto,sims.get(i),labels.get(i))).show();
        }catch(Exception e){summary(tr("سیم‌کارت، مجوز تماس و تلفن پیش‌فرض را بررسی کنید.","Check SIM, phone permissions and default dialer."));}
    }
    private void confirm(boolean auto,PhoneAccountHandle sim,String label){
        try {
        TelephonyManager tel=getSystemService(TelephonyManager.class).createForPhoneAccountHandle(sim);
        String n=digits(number.getText().toString());
        if(auto){
            String op=tel==null?"":tel.getSimOperator();
            n="43211".equals(op)?"9990":"43235".equals(op)?"700":"43220".equals(op)?"200":"";
            if(n.isEmpty() || tel.isNetworkRoaming()){summary(tr("این اپراتور پشتیبانی نمی‌شود یا در رومینگ هستید.","Unsupported carrier or roaming."));return;}
        }else if(!n.matches("[+]?\\d{8,15}") || getSystemService(TelephonyManager.class).isEmergencyNumber(n)){
            summary(tr("شماره عادی وارد کنید.","Enter a regular phone number."));return;
        }
        final String target=n;
        new AlertDialog.Builder(this).setTitle(label+"  •  "+target)
            .setMessage(tr("هزینه تماس طبق تعرفه سیم‌کارت است. ","Carrier charges may apply. ")+(auto?
                tr("حداکثر ۳ تماس، هر بار تا ۶۰ ثانیه. یک بار کلید ۱ در هر تماس ارسال می‌شود. فقط اگر عملکرد این کلید را می‌دانید ادامه دهید.","Up to 3 calls, 60s each. Sends key 1 once per call. Continue only if you know this menu action."):
                tr("یک تماس تا ۳ دقیقه. بوق و اعداد آزمایشی برای مخاطب ارسال می‌شود.","One call up to 3 minutes. Sends tones and digits.")))
            .setNegativeButton(android.R.string.cancel,null).setPositiveButton(tr("شروع تماس","Call"),(d,i)->start(auto,sim,target)).show();
        } catch(RuntimeException denied){summary(tr("سیم‌کارت و مجوزها را بررسی کنید.","Check SIM and permissions."));}
    }
    private void start(boolean auto,PhoneAccountHandle sim,String target){
        if(current!=null || !CallRepository.callIDs().isEmpty()){summary(tr("تماس دیگری فعال است.","Another call is active."));return;}
        current=this;stopped=false;choices.setVisibility(View.GONE);stop.setVisibility(View.VISIBLE);
        getWindow().addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);
        new Thread(()->runTests(auto,sim,target),"LineCheck").start();
    }
    private void message(String s){main.post(()->status.setText(s));}
    private void guard() throws IOException{
        if(stopped || current!=this)throw new IOException();
    }
    private void live() throws IOException{
        guard();
        if(id.isEmpty()||CallRepository.callIDs().size()!=1||!CallRepository.isLocallyOwnedOnAndroid(id)
           ||CallRepository.state(id)!=Call.STATE_ACTIVE||now()>=expires)throw new IOException();
    }
    private void dial(PhoneAccountHandle sim,String target,boolean auto)throws Exception{
        guard();
        if(!visible||!CallRepository.callIDs().isEmpty() || getSystemService(TelecomManager.class).isInCall())throw new IOException();
        Bundle extras=new Bundle();extras.putParcelable(TelecomManager.EXTRA_PHONE_ACCOUNT_HANDLE,sim);
        account=sim;expires=now()+30000;pending=target;
        getSystemService(TelecomManager.class).placeCall(Uri.fromParts("tel",target,null),extras);
        while(now()<expires){
            if(!id.isEmpty()){
                guard();
                if(CallRepository.callIDs().size()!=1||CallRepository.state(id)<0)throw new IOException();
                if(CallRepository.state(id)==Call.STATE_ACTIVE){
                    expires=now()+(auto?60000:180000);
                    String bound=id;
                    main.postDelayed(()->{if(owns(bound)&&bound.equals(id))endCall();},auto?60000:180000);
                    Thread.sleep(950);live();return;
                }
            }else if(!CallRepository.callIDs().isEmpty() && !stopped) {
                Thread.sleep(150);if(id.isEmpty())throw new IOException();
            }
            if(stopped && now()+28000<expires)expires=now()+2000;
            Thread.sleep(100);
        }
        throw new IOException();
    }
    private void release(){
        pending="";endCall();
        long limit=now()+3500;
        while(!id.isEmpty() && CallRepository.callIDs().contains(id) && now()<limit)
            try{Thread.sleep(100);}catch(InterruptedException ignored){break;}
        id="";iTamasInCallService.refreshAudioPolicy();
    }
    private void runTests(boolean auto,PhoneAccountHandle sim,String target){
        String result=tr("نتیجه قطعی نبود. مسیر قبلی حفظ شد.","Inconclusive. Previous selection retained.");
        AutomaticCallRoute.testing(true);
        try{
            message(tr("آماده‌سازی پل صوتی…","Preparing audio bridge…"));
            if(!ItamasBridgeManager.ensureAudioBridgeReady(this)){
                result=tr("پل صوتی آماده نیست. اتصال ADB یا روت را بررسی کنید.","Bridge unavailable. Check ADB or root.");
                return;
            }
            if(!auto) {
                try {prepareSpeech();}
                catch(Exception error){result=tr("صدای آفلاین فارسی یا انگلیسی را در موتور گفتار اندروید نصب کنید.","Install an offline English or Persian TTS voice.");return;}
            }
            int best=0,score=0;
            int[] modes={5,6,4};
            for(int i=0;i<3;i++){
                guard();
                int mode=modes[i];
                message(tr("آزمون مسیر ","Testing route ")+mode+"   ("+(i+1)+"/3)");
                if(auto||i==0)dial(sim,target,auto);
                if(!auto){
                    message(tr("از دوستتان بخواهید چند ثانیه پیوسته صحبت کند.","Ask your friend to speak continuously for a few seconds."));
                    Thread.sleep(1500);
                }
                try{
                    int points=probe(mode,auto,i);
                    if(points>score){best=mode;score=points;}
                }catch(IOException failure){live();}
                finally{if(auto)release();}
                if(!auto && best!=0)break;
                if(i<2)Thread.sleep(auto?2300:900);
            }
            guard();
            if(auto && best!=0 && AutomaticCallRoute.evidence()>1)
                result=tr("نتیجه تأییدشده با دوست حفظ شد.","Retained the stronger friend verification.");
            if(best!=0 && AutomaticCallRoute.saveTest(best,auto?1:2))
                result=auto?tr("واکنش منو ثبت شد. برای تأیید گفتار با دوست تست کنید.","Menu reacted. Verify speech with a friend."):
                    tr("انتقال عدد و دریافت صدا تأیید شد.","Digits and incoming audio confirmed.");
        }catch(Exception e){BridgeLog.info("line_test_incomplete "+e.getClass().getSimpleName());}
        finally{
            release();AutomaticCallRoute.testing(false);current=null;
            String text=stopped?tr("متوقف شد.","Stopped."):result;
            main.post(()->{getWindow().clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON);summary(text);});
        }
    }
    private final String[] secrets=new String[3];
    private final byte[][] spoken=new byte[3][];
    private void prepareSpeech()throws Exception{
        ArrayBlockingQueue<Integer> ready=new ArrayBlockingQueue<>(1);
        TextToSpeech t=new TextToSpeech(this,v->ready.offer(v));
        try{
            if(!Integer.valueOf(TextToSpeech.SUCCESS).equals(ready.poll(6,TimeUnit.SECONDS)))throw new IOException();
            if(!choose(t,fa?new Locale("fa","IR"):Locale.US)&&!choose(t,Locale.US))throw new IOException();
            ArrayBlockingQueue<String> done=new ArrayBlockingQueue<>(4);
            t.setOnUtteranceProgressListener(new UtteranceProgressListener(){
                public void onStart(String s){}
                public void onDone(String s){done.offer(s);}
                public void onError(String s){done.offer("error");}
            });
            java.security.SecureRandom r=new java.security.SecureRandom();
            for(int i=0;i<3;i++){
                guard();
                String key="line"+i;
                String secret=""+(1+r.nextInt(9))+(1+r.nextInt(9))+(1+r.nextInt(9));
                secrets[i]=secret;
                File file=File.createTempFile("digits",".wav",getCacheDir());
                try{
                    String words=secret.charAt(0)+", "+secret.charAt(1)+", "+secret.charAt(2)+".";
                    if(t.synthesizeToFile(words,new Bundle(),file,key)!=TextToSpeech.SUCCESS
                        || !key.equals(done.poll(6,TimeUnit.SECONDS)) || file.length()>1600000)throw new IOException();
                    spoken[i]=LineSignal.wav(java.nio.file.Files.readAllBytes(file.toPath()));
                }finally{file.delete();}
            }
        }finally{t.shutdown();}
    }
    private boolean choose(TextToSpeech t,Locale locale){
        if(t.setLanguage(locale)<0)return false;
        android.speech.tts.Voice v=t.getVoice();
        return v!=null&&!v.isNetworkConnectionRequired();
    }
    private int probe(int mode,boolean auto,int index)throws Exception{
        live();
        try(VoBLEPCMBridgeSession link=VoBLEPCMBridgeSession.testLine(mode)){

            DataInputStream rx=new DataInputStream(link.input());
            OutputStream tx=link.output();
            int[] before=pump(rx,tx,null,160,0);
            if(LineSignal.speech(before,0,160)<22||!valid(mode))return 0;
            if(auto){
                for(int n=0;n<12 && LineSignal.speech(before,before.length-20,before.length)<15;n++)
                    before=pump(rx,tx,null,25,0);
                if(LineSignal.speech(before,before.length-20,before.length)<15)return 0;
                int[] after=pump(rx,tx,LineSignal.tone(697,1209,9),155,697);
                return LineSignal.reaction(before,after)&&valid(mode)?LineSignal.speech(after,65,155):0;
            }
            message(tr("دوستتان صحبت کند. هنگام شنیدن بوق توسط او دکمه را نگه دارید، سپس رها کنید.","Have your friend speak. Hold while they hear the tone, then release."));
            main.post(()->hold.setVisibility(View.VISIBLE));held=false;
            pump(rx,tx,null,80,0);
            if(held)return 0;
            holds=0;
            pump(rx,tx,LineSignal.tone(830,0,150),150,830);
            int hit=holds;holds=0;
            pump(rx,tx,null,85,0);
            main.post(()->hold.setVisibility(View.GONE));
            if(hit<18||held)return 0;
            answer="";
            message(tr("سه رقمی را که دوستتان شنید وارد کنید.","Enter the three digits your friend heard."));
            main.post(()->{code.setText("");challenge.setVisibility(View.VISIBLE);});
            for(int n=0;n<2;n++)pump(rx,tx,spoken[index],spoken[index].length/320+30,0);
            for(int n=0;n<120&&answer.isEmpty();n++)pump(rx,tx,null,10,0);
            return secrets[index].equals(answer)&&valid(mode)?100:0;
        }finally{
            main.post(()->{challenge.setVisibility(View.GONE);hold.setVisibility(View.GONE);});
        }
    }
    private boolean valid(int mode)throws Exception{
        live();
        AudioWatchdogSnapshot s=ItamasBridgeManager.get(this).boundedAudioProbe();
        String e=s.mediaEvidence();
        return s.pcm() && s.targetSatisfied() && !s.speaker()&&s.mode()==(mode==6?5:mode)&&e!=null
            && !e.matches(".*pcm_handset_patch=(mic|output|both).*")&&!e.contains("pcm_tx_progress=stalled");
    }
    private int[] pump(DataInputStream rx,OutputStream tx,byte[] sound,int frames,int tone)throws IOException{
        byte[] frame=new byte[320],zero=new byte[320];
        int[] energy=new int[frames];int echoes=0;
        for(int i=0;i<frames;i++){
            live();
            if(sound!=null&&i*320<sound.length)tx.write(sound,i*320,320);else tx.write(zero);
            rx.readFully(frame);energy[i]=LineSignal.rms(frame);
            if(held)holds++;
            if(tone!=0&&LineSignal.echo(frame,tone)&&++echoes>=5)throw new IOException("echo");
        }
        return energy;
    }
}
