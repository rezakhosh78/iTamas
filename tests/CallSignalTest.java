package com.itamas.bridge;
public class CallSignalTest {
    public static void main(String[] args) {
        var outgoingChip = CallChipset.detect("POCO","mt6878","board","Dimensity");
        assert outgoingChip.deferEarlyCapture(36) && !outgoingChip.deferEarlyCapture(32);
        var otherChip = CallChipset.detect("Samsung","exynos","board","model");
        assert !otherChip.deferEarlyCapture(36);
        for (int attempt=0;attempt<3;attempt++) {
            assert outgoingChip.nextRecoveryFrame(false,attempt)==new int[]{5,35,85}[attempt];
            assert outgoingChip.nextRecoveryFrame(true,attempt)==new int[]{20,55,105}[attempt];
            int retry = attempt + 1;
            assert outgoingChip.recoveryMethod(false,true,retry)==new int[]{4,2,3}[attempt];
            assert outgoingChip.recoveryMethod(false,false,retry)==new int[]{1,3,2}[attempt];
            assert outgoingChip.recoveryMethod(true,true,retry)==new int[]{4,2,3}[attempt];
            assert outgoingChip.recoveryMethod(true,false,retry)==new int[]{1,3,2}[attempt];
            assert otherChip.recoveryMethod(false,true,retry)!=CallChipset.REBIND_PSTN;
            assert otherChip.recoveryMethod(true,true,retry)!=CallChipset.REBIND_PSTN;
            assert otherChip.nextRecoveryFrame(false,attempt)==60+50*attempt;
        }
        assert outgoingChip.nextRecoveryFrame(false,3)==-1;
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
