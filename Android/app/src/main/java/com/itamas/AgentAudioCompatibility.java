package com.itamas;

import java.util.ArrayList;
import java.util.HashMap;
import java.util.List;
import java.util.Map;

/** Presentation policy for bounded privileged evidence. No audio, network or device actions. */
final class AgentAudioCompatibility {
    enum Level { PENDING, ATTENTION, INCOMPATIBLE, OBSERVED }
    record Result(Level level, String title, List<String> points) {
        String details() { return "• " + String.join("\n• ", points); }
    }

    static Result evaluate(String report, boolean carrierActive) {
        Map<String, String> fields = parse(report);
        List<String> points = new ArrayList<>();
        if ("timeout".equals(fields.get("privileged_startup"))) {
            return result(Level.ATTENTION, "iTamas User service is not started · Not yet in audio detection",
                "iTamas Master Service Online does not represent iTamas Privileged service started; currently no two-way verification Audio Bridge The service connection.",
                "true".equals(fields.get("itamas_mtk_startup_risk"))
                    ? "detected the MediaTek platform with iTamas 13.6.0: Application context initialization failure upstream. Can use authorized Root channel, or change to an official compatible version and reauthorize."
                    : "Please check iTamas Authorize and User Services start logs; can retry manually, or use authorized Root Channel.",
                "Start timeout is not equal to audio hardware incompatibility. After service start, you also need to verify call downlink acquisition and uplink injection.");
        }
        if (fields.isEmpty()) return result(Level.PENDING, "Waiting for Audio Bridge Detection",
            "Please confirm iTamas / Root Run and authorized iTamas, Wait for the user service to return to the latest status.",
            "Failure to obtain detection data does not mean device incompatibility.Agent Online also does not equal two-way calls normal.");
        String tx = fields.getOrDefault("pcm_cap_tx", "unknown");
        if ("ok".equals(fields.get("pcm_cap_query")) && "missing".equals(tx)) {
            return result(Level.INCOMPATIBLE, "Current device is not compatible iTamas · Need to fit",
                "Pending: call audio uplink injection. Privilege query not found Telephony Tx, No Samsung either. VOICE_TX Interfaces.",
                "Pairing with SMS is not restricted by this detection; a usable call sending backend is required for the current system.");
        }
        if (!"running".equals(fields.get("pcm"))) return result(Level.ATTENTION, "Audio Bridge not running yet",
            "Check permission channel, user service and native first Audio Bridge Listen to start up situation.", "Process not started cannot be judged directly as chip incompatible.");

        String failure = fields.getOrDefault("pcm_failure", "none");
        if (!failure.equals("none")) {
            String code = fields.getOrDefault("pcm_error_code", "unknown");
            if (code.equals("permission_denied")) return result(Level.ATTENTION, "Call audio permission denied by system",
                "Check iTamas / Root Authorize and system call audio acquisition permission; normal microphone permissions cannot replace call acquisition permissions.",
                "If the system is still rejected, it needs to be adapted. ROM privileged audio access path.");
            if (code.equals("telephony_tx_unavailable") || code.equals("platform_api_unavailable")) {
                return result(Level.INCOMPATIBLE, "Current device is not compatible iTamas · Need to fit",
                    code.equals("telephony_tx_unavailable") ? "To be adapted: call uplink injection backend, system not providing the send port available to existing bridge."
                        : "Ready to Fit: Current Android / Missing audio interface for vendor systems.",
                    "This is a failure of the most recent audio session, re-detection or update after successfully establishing a new session.");
            }
            points.add(failurePoint(code, failure));
            points.add("This is a failure record for the most recent session; it requires a combination of permissions, call status, and device routing.");
            return new Result(Level.ATTENTION, "Audio Bridge Anomaly · To be checked or fit", List.copyOf(points));
        }
        if (!"ok".equals(fields.get("pcm_cap_query"))) {
            points.add("Audio port capability not yet achieved: Check privileged query permissions or update audio bridge; do not treat query failure as port missing.");
        } else {
            points.add(tx.equals("samsung_tag") ? "Discover Samsung VOICE_TX interface; interface presence does not represent the actual route verified."
                : "Discover the system call sending port Telephony Tx.");
            if ("conversion".equals(fields.get("pcm_cap_format"))) points.add(
                "redmi9_mtk_experimental".equals(fields.get("pcm_profile"))
                    ? "Enabled Redmi 9 experimental format fit, network protocol still 8 kHz Mono; based on actual two-way aural acceptance."
                    : "Format To Be Verified: Send Port Declared Format With Bridge's 8 kHz Mono PCM16 different and may require sampling rate / Sound channel adaption; the system may also convert automatically.");
            if ("not_exposed".equals(fields.get("pcm_cap_rx"))) points.add(
                "Downside to be verified: system not open call receiving port, still needs to be verified VOICE_DOWNLINK No collection can be determined accordingly.");
        }
        if (!"true".equals(fields.get("pcm_initialized"))) {
            points.add("There is no remote audio session currently in initialization. No active acquisition of sound when idle, unpaired, or only native calls.");
            points.add("Two-way call to be verified: One call is made manually after pairing, detection automatically observes the actual data and routing.");
            return new Result(Level.PENDING, "ok".equals(fields.get("pcm_cap_query"))
                ? "Foundation check done · Two-way call to be verified" : "Incomplete detection information · Two-way call to be verified", List.copyOf(points));
        }
        if (!carrierActive) {
            points.add("Wait for carrier calls to connect; no audio or one-way reception is not rated as faulty.");
            return new Result(Level.PENDING, "Waiting for call audio verification", List.copyOf(points));
        }
        if ("stalled".equals(fields.get("pcm_tx_progress"))) {
            points.add("Audio reaches Android but its playback counter stopped. The route has not been validated.");
            return new Result(Level.ATTENTION, "Android call playback stalled", List.copyOf(points));
        }
        String handset = fields.getOrDefault("pcm_handset_patch", "unknown");
        if ("mic".equals(handset) || "output".equals(handset) || "both".equals(handset)) {
            points.add("Android still reports a direct call path to the handset. Test both directions before a private call.");
            return new Result(Level.ATTENTION, "Check Android microphone and earpiece", List.copyOf(points));
        }
        if ("unknown".equals(handset)) {
            points.add("This device does not expose the modem audio path. Verify handset isolation with another caller.");
        }
        if ("yes".equals(fields.get("pcm_capture_silenced"))) {
            points.add("The system is muted call acquisition: check call recording occupancy, privilege acquisition permissions and ROM Audio policy; network transmission normal may also receive only muted data.");
            return new Result(Level.ATTENTION, "Call Downline Is Muted By System", List.copyOf(points));
        }
        if ("other".equals(fields.get("pcm_capture_route"))) {
            points.add("To adapt: the actual input is not the call reception port, and should not replace the call sound with the phone microphone or external recording.");
            return new Result(Level.ATTENTION, "Call Downline Routing Anomalies", List.copyOf(points));
        }
        if ("other".equals(fields.get("pcm_route_observed")) && !tx.equals("samsung_tag")) {
            points.add("To be adapted: The actual playback device is not a call sending port, and the remote sound may not be injected into the cellular call.");
            return new Result(Level.ATTENTION, "Call uplink routing exception · Need to fit", List.copyOf(points));
        }
        if (number(fields, "pcm_session_age_ms") < 0) {
            points.add("The current audio bridge does not return session time information, please update and reconnect the permissions service; do not use old statistics to judge the current call.");
            return new Result(Level.PENDING, "Audio bridge detection information to be updated", List.copyOf(points));
        }
        if (number(fields, "pcm_session_age_ms") < 10_000) {
            points.add("Audio session just established and is waiting for bi-directional frame with sender routing evidence.");
            return new Result(Level.PENDING, "Is verifying both ways Audio Bridge Link", List.copyOf(points));
        }
        if (number(fields, "pcm_stats_age_ms") < 0 || number(fields, "pcm_stats_age_ms") > 4_000) {
            points.add("Audio Bridge Stats are not updated and cannot tell if two-way data is still being transmitted; check the audio bridge thread with current connection.");
            return new Result(Level.ATTENTION, "Audio link detection data has expired", List.copyOf(points));
        }
        boolean downStalled = number(fields, "pcm_down_bytes") <= 0 || number(fields, "pcm_down_idle_ms") >= 8_000;
        boolean upStalled = number(fields, "pcm_up_bytes") <= 0 || number(fields, "pcm_up_idle_ms") >= 8_000;
        if (downStalled) points.add("Downside not advanced: check VOICE_DOWNLINK collection, system read errors and mobile phone to iPhone The media link.");
        if (upStalled) points.add("On the upside not advancing: check iPhone Audio session, network / Bluetooth transmission and Telephony Tx Write; can't be attributed directly to chip incompatibility.");
        if (downStalled || upStalled) return new Result(Level.ATTENTION, "Both ways Audio Bridge Link Anomalies", List.copyOf(points));
        if (!"verified".equals(fields.get("pcm_route"))) {
            points.add("Two-way data in transit, but uplink routing has not been verified; needs to be checked Telephony Tx / Manufacturer routing. Hidden routes require manual confirmation.");
            return new Result(Level.ATTENTION, "Uplink call routing to be verified", List.copyOf(points));
        }
        if ("redmi9_mtk_experimental".equals(fields.get("pcm_profile"))
                && !"telephony".equals(fields.get("pcm_capture_route"))) {
            points.add("Redmi 9 Experimental adaptation has not confirmed the actual downlink route; initialization success cannot be considered iPhone A voice can be heard.");
            return new Result(Level.PENDING, "Redmi 9 Downlink route to be verified", List.copyOf(points));
        }
        if (number(fields, "pcm_down_peak") <= 1 || number(fields, "pcm_up_peak") <= 1) {
            points.add("Two-way data and sender routing are observed, but no visible sound is observed on one side. Silent, no one speaks; ask both sides to verify.");
            return new Result(Level.PENDING, "Audio content to be manually verified", List.copyOf(points));
        }
        points.add("Two-way has been observed Audio Bridge Data advance and call sender routing; still need to confirm that both parties can actually hear sound.");
        return new Result(Level.OBSERVED, "Two-way has been observed Audio Bridge Link", List.copyOf(points));
    }

    static boolean knownItamasMtkStartupRisk(String hardware, String version) {
        if (hardware == null || version == null) return false;
        return hardware.toLowerCase(java.util.Locale.ROOT).matches("mt[0-9]+[a-z0-9_]*")
            && (version.equals("13.6.0") || version.startsWith("13.6.0."));
    }

    private static String failurePoint(String code, String event) {
        if (code.startsWith("capture_") || event.equals("downlink_error")) return "To be checked out / Adapt: Call Downlink Acquisition Source, Sampling Format and System AudioRecord Read.";
        if (code.startsWith("playback_") || code.equals("telephony_tx_rejected") || event.equals("uplink_error"))
            return "To be checked out / Adaptable:Telephony Tx Uplink injection, sampling rate / Sound channel conversion and AudioTrack Write in.";
        if (code.startsWith("telephony_query")) return "To be checked out / Adapt: Privileged audio port query interface and access rights.";
        if (code.startsWith("handshake")) return "To be checked out:Audio Bridge Handshake or connection interruption; check permission service and transmission link, not directly judged audio hardware incompatibility.";
        return "To be checked: Audio initialization or media session failed, check local Audio Bridge Error stage in the details.";
    }
    private static Result result(Level level, String title, String... points) { return new Result(level, title, List.of(points)); }
    private static Map<String, String> parse(String report) {
        Map<String, String> result = new HashMap<>();
        if (report == null || report.length() > 8192) return result;
        for (String field : report.split("\\s+")) {
            int at = field.indexOf('=');
            if (at > 0 && at < field.length() - 1) result.put(field.substring(0, at), field.substring(at + 1));
        }
        return result;
    }
    private static long number(Map<String, String> fields, String key) {
        try { return Long.parseLong(fields.get(key)); } catch (NumberFormatException ignored) { return -1; }
    }
}
