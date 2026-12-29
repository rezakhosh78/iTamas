package com.itamas;
import static com.itamas.BackgroundAccessPolicy.*;
public final class BackgroundAccessTest {
    static final class Fake implements Shell {
        String mode, bucket = "10";
        int writes, active;
        boolean accepts = true;
        public String run(String... args) {
            String cmd = String.join(" ", args);
            assert cmd.contains("com.itamas");
            if (cmd.startsWith("am get")) return bucket;
            if (cmd.startsWith("am set")) { active++; return ""; }
            if (cmd.startsWith("cmd appops get")) return mode;
            assert cmd.endsWith("com.itamas AUTO_START allow");
            writes++;
            if (accepts) mode = "AUTO_START: allow; time=+20m";
            return "";
        }
    }
    public static void main(String[] args) {
        assert family(" Xiaomi ", "POCO") == Family.XIAOMI;
        assert family("", "Redmi") == Family.XIAOMI;
        assert family("samsung", "") == Family.SAMSUNG;
        assert family("HUAWEI", "") == Family.HUAWEI;
        assert family("HONOR", "") == Family.HUAWEI;
        assert family(null, "unrelated") == Family.OTHER;
        for (Family f : Family.values()) {
            Fake s = new Fake();
            for (String m : new String[]{null, "Unknown operation", "MIUIOP(10008): ignore",
                    "AUTO_START: ignore\nAUTO_START: allow", "No operations."}) {
                s.mode = m;
                assert apply(f,s).equals("unknown") && s.writes == 0;
            }
            s.bucket = "45";
            s.mode = "AUTO_START: ignore";
            String result = apply(f,s);
            assert s.active == 1;
            if (f != Family.XIAOMI) { assert s.writes == 0 && result.equals("unknown"); continue; }
            assert result.equals("allowed") && s.writes == 1;
            assert apply(f,s).equals("allowed") && s.writes == 1;
            s.mode = "AUTO_START: deny"; s.accepts = false;
            assert apply(f,s).equals("unconfirmed");
        }
        System.out.println("PASS manufacturer, restricted standby, unsupported ROM, rejected and verified autostart");
    }
}
