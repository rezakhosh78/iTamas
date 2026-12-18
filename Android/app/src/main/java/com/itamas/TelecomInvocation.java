package com.itamas;

import java.util.concurrent.CountDownLatch;
import java.util.concurrent.Executor;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.atomic.AtomicReference;

final class TelecomInvocation {
    private TelecomInvocation() {}

    static String run(Executor executor, Runnable action, long timeoutMillis) {
        long deadline = System.nanoTime() + TimeUnit.MILLISECONDS.toNanos(timeoutMillis);
        var pending = new java.util.concurrent.atomic.AtomicBoolean(true);
        CountDownLatch finished = new CountDownLatch(1);
        AtomicReference<Throwable> failure = new AtomicReference<>();
        try {
            executor.execute(() -> {
                try {
                    if (!pending.compareAndSet(true, false) || System.nanoTime() - deadline >= 0) {
                        failure.set(new IllegalStateException("Telecom invocation timeout"));
                        return;
                    }
                    action.run();
                }
                catch (Throwable error) { failure.set(error); }
                finally { finished.countDown(); }
            });
        } catch (Throwable error) {
            pending.set(false);
            return describe(error);
        }
        try {
            if (!finished.await(Math.max(0L, deadline - System.nanoTime()), TimeUnit.NANOSECONDS)) {
                pending.set(false);
                return "Telecom invocation timeout";
            }
        } catch (InterruptedException error) {
            pending.set(false);
            Thread.currentThread().interrupt();
            return describe(error);
        }
        Throwable error = failure.get();
        return error == null ? "" : describe(error);
    }

    private static String describe(Throwable error) {
        String message = error.getMessage();
        return error.getClass().getSimpleName()
                + (message == null || message.isBlank() ? "" : ": " + message);
    }
}
