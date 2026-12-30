package com.airsim.bridge;
public class CallSignalTest {
    public static void main(String[] args) {
        BridgeStats s = new BridgeStats();
        byte[] pcm = new byte[320];
        for(int i=0;i<320;i+=2) pcm[i]=80;
        s.recordDownlink(pcm,320); s.recordDownlink(pcm,320);
        assert !s.finishWindow().rxActive();
        for(int i=0;i<320;i+=4) { pcm[i]=-80; pcm[i+1]=-1; }
        s.recordUplink(pcm,320);
        assert !s.finishWindow().txActive();
        s.recordUplink(pcm,320); s.recordUplink(pcm,320);
        var w=s.finishWindow();
        assert w.txActive() && w.txRms()==80 && !w.rxActive();
        assert !s.finishWindow().txActive();
        var p=new CallSignal.Progress();
        for(int i=0;i<5;i++) assert p.sample(0,true,true).equals("unknown");
        assert p.sample(10,true,true).equals("advancing");
        assert p.sample(10,true,false).equals("unknown");
        assert p.sample(10,true,true).equals("unknown");
        assert p.sample(10,true,true).equals("stalled");
        assert p.sample(20,true,true).equals("advancing");
        p=new CallSignal.Progress();
        p.sample(0xfffffffeL,true,true);
        assert p.sample(10,true,true).equals("advancing");
        int[] rates={16000,48000}, ch={1,2}, enc={2};
        var m=CallChipset.detect("POCO","mt6878","","");
        assert m.affectedPoco("2409FPCC4G",36);
        assert !m.affectedPoco("Daria Bond 5G",36);
        assert !m.affectedPoco("2409FPCC4G",35);
        assert m.recoveryRx(new int[]{8000,16000},new int[]{1},new int[]{2}).rate()==16000;
        assert m.recoveryRx(new int[]{48000},new int[]{2},new int[]{2}).channels()==2;
        assert m.recoveryRx(new int[]{44100},new int[]{1},new int[]{2})==null;
        assert m.recoveryRx(new int[]{48000},new int[]{1},new int[]{4})==null;
        assert m.recoveryTx(new int[]{8000,16000,48000},new int[]{1,2},new int[]{2}).rate()==16000;
        assert m.recoveryTx(new int[]{48000},new int[]{2},new int[]{2}).channels()==2;
        assert m.recoveryTx(null,null,null).rate()==16000;
        assert m.recoveryTx(new int[]{48000},new int[]{1},new int[]{4})==null;
        BridgeStats observed = new BridgeStats();
        byte[] zero = new byte[320], speech = new byte[320];
        speech[1] = 77;
        for (int i=0;i<110;i++) observed.recordDownlink(zero,320);
        assert !CallChipset.silentReturn(observed.snapshot());
        for (int i=0;i<110;i++) observed.recordUplink(speech,320);
        assert CallChipset.silentReturn(observed.snapshot());
        zero[0] = 1;
        observed.recordDownlink(zero,320);
        assert !CallChipset.silentReturn(observed.snapshot());
        var q=CallChipset.detect("Samsung","","","SM8650");
        var e=CallChipset.detect("Samsung","exynos","","");
        var k=CallChipset.detect("Huawei","","","Kirin 990");
        assert m.family==CallChipset.Family.MTK && m.choose(rates,ch,enc).channels()==2;
        assert q.samsung && q.tryExplicitRx(1) && !m.tryExplicitRx(1);
        assert e.samsung && e.choose(rates,ch,enc).rate()==16000;
        assert k.tryExplicitRx(1) && k.choose(rates,ch,enc).channels()==1;
        assert m.choose(rates,ch,new int[]{3})==null;
        System.out.println("PASS signal, DC, progress, wrap, stall and chipset profiles");
    }
}
