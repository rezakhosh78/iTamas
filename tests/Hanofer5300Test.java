package com.itamas.bridge;

import com.itamas.Hanofer;
import java.util.Arrays;

public final class Hanofer5300Test {
    public static void main(String[] args) {
        String model = "hanofer 5300 4G";
        String rom = "alps/full_k37mv1_64_bsp/k37mv1_64_bsp:12/O11019/1721448493:user/test-keys";
        assert Hanofer.matches(27,model,rom,true);
        assert !Hanofer.matches(27,model,rom,false);
        assert !Hanofer.matches(27,model,rom+"x",true);
        assert !Hanofer.matches(27,"other",rom,true);
        for(int sdk=28;sdk<=37;sdk++) assert !Hanofer.matches(sdk,model,rom,true);
        byte[] frame = new byte[BridgeProtocol.FRAME_BYTES];
        short[] hw = new short[320];
        assert frame.length==320;
        Pcm5300 p = new Pcm5300();
        for(short value : new short[]{0,32767,Short.MIN_VALUE,-123,321}) {
            Arrays.fill(hw,value);
            Pcm5300.reduce(hw,frame);
            Arrays.fill(hw,(short)0);
            p.expand(frame,hw);
            for(int i=1;i<hw.length;i++) assert hw[i]==value;
            p.expand(frame,hw);
            assert hw[0]==value;
        }
        System.out.println("5300 profile and PCM tests passed");
    }
}
