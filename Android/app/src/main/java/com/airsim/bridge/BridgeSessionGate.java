package com.airsim.bridge;

final class BridgeSessionGate {
    private Object owner;
    private Runnable ownerEvict;

    synchronized boolean tryAcquire(Object candidate) {
        if (candidate == null || owner != null) {
            return false;
        }
        owner = candidate;
        ownerEvict = null;
        return true;
    }

    synchronized void registerEvictAction(Object candidate, Runnable evictAction) {
        if (owner == candidate) {
            ownerEvict = evictAction;
        }
    }

    void evictCurrent() {
        Runnable action;
        synchronized (this) {
            action = ownerEvict;
        }
        if (action != null) {
            try {
                action.run();
            } catch (Throwable ignored) {
            }
        }
    }

    synchronized boolean awaitAcquire(Object candidate, long timeoutMillis) {
        if (candidate == null) return false;
        long deadline = System.nanoTime() + Math.max(0L, timeoutMillis) * 1_000_000L;
        while (owner != null) {
            long remainingMs = (deadline - System.nanoTime()) / 1_000_000L;
            if (remainingMs <= 0L) return false;
            try {
                wait(Math.min(remainingMs, 100L));
            } catch (InterruptedException interrupted) {
                Thread.currentThread().interrupt();
                return false;
            }
        }
        owner = candidate;
        ownerEvict = null;
        return true;
    }

    synchronized void release(Object candidate) {
        if (owner == candidate) {
            owner = null;
            ownerEvict = null;
            notifyAll();
        }
    }
}
