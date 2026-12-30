package com.itamas.voble;

import java.util.LinkedHashMap;
import java.util.Map;
import java.util.Set;
import java.util.HashSet;

public final class VoBLECallController {
    public interface Gateway {
        Result execute(Request request);
    }

    public record Request(
            String requestId, String action, String callId, String number, long generation,
            String simAccount) {
        public Request(String requestId, String action, String callId, String number, long generation) {
            this(requestId, action, callId, number, generation, "");
        }
    }

    public record Result(boolean success, String code, String detail) {
        public static Result success(String detail) { return new Result(true, "ok", detail); }
        public static Result failure(String code) { return new Result(false, code, ""); }
        public static Result failure(String code, String detail) { return new Result(false, code, detail); }
    }

    private static final int MAX_CACHED_RESULTS = 256;
    private static final Set<String> ACTIONS = Set.of("dial", "answer", "reject", "end", "dtmf");
    private final Gateway gateway;
    private final LinkedHashMap<String, Result> results = new LinkedHashMap<>();
    private final Set<String> terminalEvents = new HashSet<>();
    private volatile long dialDeadlineNanos;
    private long pendingDialGeneration;
    private String acceptedDialRequest = "";
    private String currentCallId = "";
    private long currentGeneration;
    private long currentCallAssignedAtMs;

    public VoBLECallController(Gateway gateway) {
        this.gateway = gateway;
    }

    private final Set<String> mediaRequests = new HashSet<>();

    // Never hold the call-state monitor across a blocking PCM handshake.
    public Result executeMediaOnce(Request request, boolean authenticated, Gateway operation) {
        if (!authenticated) return Result.failure("authentication_failed");
        if (request == null || request.requestId == null || request.requestId.isBlank()
                || operation == null) return Result.failure("invalid_request");
        synchronized (this) {
            Result cached = results.get(request.requestId);
            if (cached != null) return cached;
            if (!mediaRequests.add(request.requestId)) return Result.failure("request_in_progress");
        }
        Result result;
        try {
            result = operation.execute(request);
            if (result == null) result = Result.failure("gateway_failed");
        } catch (RuntimeException error) {
            result = Result.failure("gateway_failed", error.getClass().getSimpleName());
        }
        synchronized (this) {
            mediaRequests.remove(request.requestId);
            return remember(request.requestId, result);
        }
    }

    public synchronized Result execute(Request request, boolean authenticated) {
        if (!authenticated) return Result.failure("authentication_failed");
        if (request == null || request.requestId == null || request.requestId.isBlank()
                || request.action == null || !ACTIONS.contains(request.action)) {
            return Result.failure("invalid_request");
        }
        Result cached = results.get(request.requestId);
        if (cached != null) return cached;
        if (mediaRequests.contains(request.requestId)) return Result.failure("request_in_progress");
        // Telecom may publish the terminal event before the BLE hangup arrives.
        // A known ended identity is already satisfied. Never invoke Telecom or
        // use the current call as a fallback for this delayed request.
        if (("end".equals(request.action) || "reject".equals(request.action))
                && terminalEvents.contains(request.callId + ":" + request.generation)) {
            return remember(request.requestId, Result.success("already_ended"));
        }
        boolean nextDial = "dial".equals(request.action)
                && currentCallId.isEmpty()
                && request.generation > currentGeneration;
        // Cached request IDs are handled above. A fresh request must never
        // place another carrier call using an active or already-ended epoch.
        if ("dial".equals(request.action) && !nextDial) return remember(
                request.requestId, Result.failure("stale_generation"));
        if (request.generation != currentGeneration && !nextDial) return remember(
                request.requestId, Result.failure("stale_generation"));
        if (!"dial".equals(request.action) && !currentCallId.equals(request.callId)) {
            return remember(request.requestId, Result.failure("call_mismatch"));
        }
        // Telecom invokes onCallAdded on main while this monitor can be held by
        // executeRemote waiting for main. Give that callback a lock-free reservation.
        if (nextDial) dialDeadlineNanos = System.nanoTime() + 15_000_000_000L;
        Result result;
        try {
            result = gateway.execute(request);
            if (result == null) result = Result.failure("gateway_failed");
        } catch (RuntimeException error) {
            result = Result.failure("gateway_failed", error.getClass().getSimpleName());
        }
        if (nextDial && !result.success) dialDeadlineNanos = 0L;
        if (nextDial && result.success) {
            // Own the provisional iOS call immediately. The first Telecom event
            // will replace this ID with Android's authoritative call ID while
            // retaining the same generation.
            pendingDialGeneration = request.generation;
            acceptedDialRequest = request.requestId;
            currentCallId = request.callId;
            currentGeneration = request.generation;
            currentCallAssignedAtMs = System.currentTimeMillis();
        }
        return remember(request.requestId, result);
    }

    public synchronized Result executeOnce(
            Request request, boolean authenticated, Gateway operation) {
        if (!authenticated) return Result.failure("authentication_failed");
        if (request == null || request.requestId == null || request.requestId.isBlank()
                || operation == null) return Result.failure("invalid_request");
        Result cached = results.get(request.requestId);
        if (cached != null) return cached;
        if (mediaRequests.contains(request.requestId)) return Result.failure("request_in_progress");
        Result result;
        try {
            result = operation.execute(request);
            if (result == null) result = Result.failure("gateway_failed");
        } catch (RuntimeException error) {
            result = Result.failure("gateway_failed", error.getClass().getSimpleName());
        }
        return remember(request.requestId, result);
    }

    public synchronized String dialRequestFor(String id, long generation) {
        return pendingDialGeneration == 0L && ownsCall(id, generation) ? acceptedDialRequest : "";
    }

    // The BLE session also carries unrelated or delayed control packets. Bind
    // Telecom to the accepted dial once, independently of the last envelope.
    public boolean hasPendingDial() {
        long deadline = dialDeadlineNanos;
        return deadline != 0L && deadline - System.nanoTime() > 0L;
    }

    public synchronized long pendingDialGeneration() {
        return hasPendingDial() ? pendingDialGeneration : 0L;
    }

    /** Returns true only for the first matching terminal event. */
    public synchronized boolean observeCall(String callId, long generation, String state) {
        if (callId == null || callId.isBlank() || generation <= 0) return false;
        if (terminalEvents.contains(callId + ":" + generation)) return false;
        if (!"ended".equals(state)) {
            if (generation >= currentGeneration) {
                if (generation != pendingDialGeneration &&
                        (generation != currentGeneration || !callId.equals(currentCallId))) acceptedDialRequest = "";
                dialDeadlineNanos = 0L;
                pendingDialGeneration = 0L;
                currentCallId = callId;
                currentGeneration = generation;
                currentCallAssignedAtMs = System.currentTimeMillis();
            }
            return false;
        }
        if (!currentCallId.equals(callId) || currentGeneration != generation) {
            // Call waiting can temporarily occupy the newer control slot.
            // Retire the older identity without clearing the other call.
            if (generation < currentGeneration) terminalEvents.add(callId + ":" + generation);
            return false;
        }
        String key = callId + ":" + generation;
        if (!terminalEvents.add(key)) return false;
        currentCallId = "";
        dialDeadlineNanos = 0L;
        acceptedDialRequest = "";
        pendingDialGeneration = 0L;
        currentCallAssignedAtMs = 0L;
        return true;
    }

    /** Clear an abandoned slot only when Telecom is empty and no dial is pending. */
    public synchronized boolean releaseOrphanedCallIfIdle(boolean telecomHasNoActiveCalls, long nowMs) {
        if (!telecomHasNoActiveCalls || currentCallId.isEmpty()) return false;
        // Only a provisional dial needs time for Telecom to assign its ID.
        if (hasPendingDial()) return false;
        terminalEvents.add(currentCallId + ":" + currentGeneration);
        currentCallId = "";
        dialDeadlineNanos = 0L;
        acceptedDialRequest = "";
        pendingDialGeneration = 0L;
        currentCallAssignedAtMs = 0L;
        return true;
    }

    public synchronized long currentGeneration() { return currentGeneration; }

    public synchronized boolean ownsCall(String callId, long generation) {
        return callId != null && !callId.isBlank() && generation > 0
                && callId.equals(currentCallId) && generation == currentGeneration;
    }

    private Result remember(String requestId, Result result) {
        results.put(requestId, result);
        while (results.size() > MAX_CACHED_RESULTS) {
            Map.Entry<String, Result> oldest = results.entrySet().iterator().next();
            results.remove(oldest.getKey());
        }
        return result;
    }
}
