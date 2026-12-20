package com.itamas;

import java.io.IOException;
import java.util.concurrent.Callable;
import java.util.concurrent.ExecutorService;
import java.util.concurrent.Executors;
import java.util.concurrent.Future;
import java.util.concurrent.TimeUnit;
import java.util.concurrent.locks.ReentrantLock;

/** Timeout releases policy locks, not a promise to cancel an already running system Binder call. */
final class BoundedAudioOperation implements AutoCloseable {
    private final ReentrantLock gate = new ReentrantLock(true);
    private final ExecutorService worker = Executors.newSingleThreadExecutor(task -> {
        Thread thread = new Thread(task, "iTamas-OEM-audio"); thread.setDaemon(true); return thread;
    });
    private final long timeoutMillis;
    BoundedAudioOperation(long timeoutMillis) { this.timeoutMillis = timeoutMillis; }
    <T> T run(Callable<T> action) throws Exception {
        if (!gate.tryLock(timeoutMillis, TimeUnit.MILLISECONDS)) {
            throw new IOException("OEM audio operation still pending");
        }
        try {
            Future<T> result = worker.submit(action);
            try { return result.get(timeoutMillis, TimeUnit.MILLISECONDS); }
            catch (java.util.concurrent.ExecutionException error) {
                if (error.getCause() instanceof Exception cause) throw cause;
                throw error;
            }
        } finally {
            gate.unlock();
        }
    }
    @Override public void close() { worker.shutdownNow(); }
}
