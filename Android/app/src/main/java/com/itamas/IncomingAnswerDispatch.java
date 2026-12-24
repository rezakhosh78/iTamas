package com.itamas;

import java.util.concurrent.atomic.AtomicBoolean;

/** Either the output worker or the deadline releases Telecom, never both. */
final class IncomingAnswerDispatch {
    static final long MAX_WAIT_MS = 150L;
    private final AtomicBoolean pending = new AtomicBoolean(true);
    private final Runnable answer;
    IncomingAnswerDispatch(Runnable answer) { this.answer = answer; }

    void release() {
        if (pending.compareAndSet(true, false)) answer.run();
    }
    void cancel() { pending.set(false); }
}
