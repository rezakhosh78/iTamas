import com.itamas.voble.VoBLECallController;
import com.itamas.voble.VoBLECallController.Request;
import com.itamas.voble.VoBLECallController.Result;
import java.util.concurrent.*;
import java.util.concurrent.atomic.AtomicInteger;

public class DialBindingTest {
    public static void main(String[] args) throws Exception {
        var placed = new AtomicInteger();
        var entered = new CountDownLatch(1);
        var release = new CountDownLatch(1);
        var calls = new VoBLECallController(request -> {
            placed.incrementAndGet();
            entered.countDown();
            try { if (!release.await(2, TimeUnit.SECONDS)) throw new AssertionError(); }
            catch (InterruptedException ex) { throw new AssertionError(ex); }
            return Result.success("accepted");
        });
        var dial = new Request("req", "dial", "temp", "123", 48);
        var reply = CompletableFuture.supplyAsync(() -> calls.execute(dial, true));
        assert entered.await(1, TimeUnit.SECONDS);
        assert calls.hasPendingDial();
        release.countDown();
        assert reply.get().success();
        assert calls.pendingDialGeneration() == 48;
        assert !calls.execute(new Request("late","end","old","",47),true).success();
        assert calls.pendingDialGeneration() == 48;
        calls.observeCall("tel",48,"dialing");
        assert !calls.hasPendingDial() && calls.pendingDialGeneration() == 0;
        assert calls.dialRequestFor("tel",48).equals("req");
        assert calls.dialRequestFor("other",48).isEmpty();
        calls.observeCall("tel",48,"active");
        assert calls.dialRequestFor("tel",48).equals("req");
        assert calls.execute(dial,true).success() && placed.get() == 1;
        assert !calls.execute(new Request("dup","dial","temp","123",48),true).success();
        assert calls.observeCall("tel",48,"ended");
        assert calls.dialRequestFor("tel",48).isEmpty();
        var rejected = new VoBLECallController(r -> Result.failure("failed"));
        assert !rejected.execute(dial,true).success() && !rejected.hasPendingDial();
        System.out.println("PASS dial binding, main callback, stale commands, duplicate dial, teardown and rejection");
    }
}
