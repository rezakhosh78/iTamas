import CryptoKit
import Foundation

enum VoBLEMediaDirection: UInt8, Sendable {
    case uplink = 1
    case downlink = 2
}

struct VoBLESealedAudio: Equatable, Sendable {
    let payload: Data
    let authenticationTag: Data
}

enum VoBLEMediaCipher {
    static func seal(
        _ plaintext: Data, key: Data, direction: VoBLEMediaDirection,
        codec: VoBLEAudioCodec = .g711MuLaw,
        streamID: UInt8, sequence: UInt32, timestamp: UInt32
    ) throws -> VoBLESealedAudio {
        let box = try AES.GCM.seal(
            plaintext, using: try symmetricKey(key),
            nonce: try AES.GCM.Nonce(data: nonce(
                direction: direction, streamID: streamID,
                sequence: sequence, timestamp: timestamp)),
            authenticating: aad(direction: direction, codec: codec, streamID: streamID,
                                sequence: sequence, timestamp: timestamp)
        )
        return VoBLESealedAudio(payload: box.ciphertext, authenticationTag: box.tag)
    }

    static func open(
        _ value: VoBLESealedAudio, key: Data, direction: VoBLEMediaDirection,
        codec: VoBLEAudioCodec = .g711MuLaw,
        streamID: UInt8, sequence: UInt32, timestamp: UInt32
    ) throws -> Data {
        let box = try AES.GCM.SealedBox(
            nonce: AES.GCM.Nonce(data: nonce(
                direction: direction, streamID: streamID,
                sequence: sequence, timestamp: timestamp)),
            ciphertext: value.payload, tag: value.authenticationTag)
        return try AES.GCM.open(
            box, using: try symmetricKey(key),
            authenticating: aad(direction: direction, codec: codec, streamID: streamID,
                                sequence: sequence, timestamp: timestamp))
    }

    private static func symmetricKey(_ data: Data) throws -> SymmetricKey {
        guard data.count == 32 else { throw VoBLEPairingError.invalidKey }
        return SymmetricKey(data: data)
    }

    private static func nonce(
        direction: VoBLEMediaDirection, streamID: UInt8,
        sequence: UInt32, timestamp: UInt32
    ) -> Data {
        var value = Data([direction.rawValue, streamID, 0, 0])
        append(timestamp, to: &value)
        append(sequence, to: &value)
        return value
    }

    private static func aad(
        direction: VoBLEMediaDirection, codec: VoBLEAudioCodec, streamID: UInt8,
        sequence: UInt32, timestamp: UInt32
    ) -> Data {
        var value = Data([direction.rawValue, codec.rawValue, streamID])
        append(sequence, to: &value)
        append(timestamp, to: &value)
        return value
    }

    private static func append(_ number: UInt32, to data: inout Data) {
        data.append(UInt8(truncatingIfNeeded: number >> 24))
        data.append(UInt8(truncatingIfNeeded: number >> 16))
        data.append(UInt8(truncatingIfNeeded: number >> 8))
        data.append(UInt8(truncatingIfNeeded: number))
    }
}

enum VoBLEMULaw {
    static func encode(_ pcm: Data) -> Data {
        guard pcm.count.isMultiple(of: 2) else { return Data() }
        var output = Data(capacity: pcm.count / 2)
        pcm.withUnsafeBytes { bytes in
            let input = bytes.bindMemory(to: UInt8.self)
            for offset in stride(from: 0, to: input.count, by: 2) {
                let bits = UInt16(input[offset]) | UInt16(input[offset + 1]) << 8
                output.append(linearToMuLaw(Int(Int16(bitPattern: bits))))
            }
        }
        return output
    }

    static func decode(_ encoded: Data) -> Data {
        var output = Data(capacity: encoded.count * 2)
        for byte in encoded {
            let sample = muLawToLinear(byte)
            output.append(UInt8(truncatingIfNeeded: sample))
            output.append(UInt8(truncatingIfNeeded: sample >> 8))
        }
        return output
    }

    private static func linearToMuLaw(_ input: Int) -> UInt8 {
        let bias = 0x84
        var sample = input
        let sign = (sample >> 8) & 0x80
        if sign != 0 { sample = -sample }
        sample = min(32_635, sample) + bias
        var exponent = 7
        var mask = 0x4000
        while exponent > 0, sample & mask == 0 { exponent -= 1; mask >>= 1 }
        let mantissa = (sample >> (exponent + 3)) & 0x0f
        return UInt8(truncatingIfNeeded: ~(sign | exponent << 4 | mantissa))
    }

    private static func muLawToLinear(_ input: UInt8) -> Int16 {
        let value = Int(~input)
        let sign = value & 0x80
        let exponent = (value >> 4) & 0x07
        let mantissa = value & 0x0f
        let magnitude = (((mantissa << 3) + 0x84) << exponent) - 0x84
        return Int16(sign == 0 ? magnitude : -magnitude)
    }
}

/// 4-bit IMA-ADPCM codec for BluetoothHFP coexistence mode (40ms / 320 samples -> 164 bytes).
/// Each packet carries its own initial predictor and step index so packet loss never propagates.
struct VoBLEIMAADPCMEncoder: Sendable {
    fileprivate static let indexTable: [Int] = [
        -1, -1, -1, -1, 2, 4, 6, 8,
        -1, -1, -1, -1, 2, 4, 6, 8
    ]
    fileprivate static let stepTable: [Int] = [
        7, 8, 9, 10, 11, 12, 13, 14, 16, 17,
        19, 21, 23, 25, 28, 31, 34, 37, 41, 45,
        50, 55, 60, 66, 73, 80, 88, 97, 107, 118,
        130, 143, 157, 173, 190, 209, 230, 253, 279, 307,
        337, 371, 408, 449, 494, 544, 598, 658, 724, 796,
        876, 963, 1060, 1166, 1282, 1411, 1552, 1707, 1878, 2066,
        2272, 2499, 2749, 3024, 3327, 3660, 4026, 4428, 4871, 5358,
        5894, 6484, 7132, 7845, 8630, 9493, 10442, 11487, 12635, 13899,
        15289, 16818, 18500, 20350, 22385, 24623, 27086, 29794, 32767
    ]

    private var predictor = 0
    private var stepIndex = 0

    mutating func reset() {
        predictor = 0
        stepIndex = 0
    }

    mutating func encode(_ pcm: Data) -> Data {
        guard !pcm.isEmpty, pcm.count.isMultiple(of: 4) else { return Data() }
        let sampleCount = pcm.count / 2
        var out = Data(capacity: 4 + sampleCount / 2)
        let p16 = Int16(clamping: predictor)
        out.append(UInt8(truncatingIfNeeded: p16))
        out.append(UInt8(truncatingIfNeeded: p16 >> 8))
        out.append(UInt8(stepIndex))
        out.append(0)
        pcm.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for idx in stride(from: 0, to: sampleCount, by: 2) {
                let s0 = Int(Int16(bitPattern: UInt16(bytes[idx * 2]) | (UInt16(bytes[idx * 2 + 1]) << 8)))
                let s1 = Int(Int16(bitPattern: UInt16(bytes[(idx + 1) * 2]) | (UInt16(bytes[(idx + 1) * 2 + 1]) << 8)))
                let n0 = encodeSample(s0)
                let n1 = encodeSample(s1)
                out.append(UInt8((n0 & 0x0f) | ((n1 & 0x0f) << 4)))
            }
        }
        return out
    }

    private mutating func encodeSample(_ sample: Int) -> Int {
        var step = Self.stepTable[stepIndex]
        var diff = sample - predictor
        var code = 0
        if diff < 0 {
            code = 8
            diff = -diff
        }
        var vpdiff = step >> 3
        if diff >= step {
            code |= 4
            diff -= step
            vpdiff += step
        }
        step >>= 1
        if diff >= step {
            code |= 2
            diff -= step
            vpdiff += step
        }
        step >>= 1
        if diff >= step {
            code |= 1
            vpdiff += step
        }
        predictor = max(-32_768, min(32_767, (code & 8) != 0 ? predictor - vpdiff : predictor + vpdiff))
        stepIndex = max(0, min(88, stepIndex + Self.indexTable[code]))
        return code
    }
}

enum VoBLEIMAADPCM {
    static func decode(_ encoded: Data) -> Data {
        guard encoded.count >= 4 else { return Data() }
        let bytes = Data(encoded)
        var predictor = Int(Int16(bitPattern: UInt16(bytes[0]) | (UInt16(bytes[1]) << 8)))
        var stepIndex = min(88, Int(bytes[2]))
        let nibbleBytes = bytes.count - 4
        var pcm = Data(capacity: nibbleBytes * 4)
        for idx in 0..<nibbleBytes {
            let packed = Int(bytes[4 + idx])
            for shift in stride(from: 0, through: 4, by: 4) {
                let code = (packed >> shift) & 0x0f
                let step = VoBLEIMAADPCMEncoder.stepTable[stepIndex]
                var vpdiff = step >> 3
                if (code & 4) != 0 { vpdiff += step }
                if (code & 2) != 0 { vpdiff += (step >> 1) }
                if (code & 1) != 0 { vpdiff += (step >> 2) }
                predictor = max(-32_768, min(32_767, (code & 8) != 0 ? predictor - vpdiff : predictor + vpdiff))
                stepIndex = max(0, min(88, stepIndex + VoBLEIMAADPCMEncoder.indexTable[code]))
                let sample = Int16(clamping: predictor)
                pcm.append(UInt8(truncatingIfNeeded: sample))
                pcm.append(UInt8(truncatingIfNeeded: sample >> 8))
            }
        }
        return pcm
    }
}

struct VoBLEPlaybackFrame: Equatable, Sendable {
    let sequence: UInt32
    let pcm: Data
    let concealed: Bool
    var resumed: Bool = false
}

struct VoBLEJitterBuffer: Sendable {
    private(set) var targetFrames: Int
    private var frames: [UInt32: Data] = [:]
    private var expected: UInt32?
    private var started = false
    private var hasDequeued = false
    private var lastPCM: Data?
    private var seen: Set<UInt32> = []
    private var stableFrameCount = 0
    private var consecutiveConcealed = 0
    private(set) var skippedFrames = 0
    private var recoveringGap = false
    private var hfpMode = false

    init(targetFrames: Int = 2) {
        self.targetFrames = min(5, max(2, targetFrames))
    }

    mutating func setHfpMode(_ enabled: Bool) {
        hfpMode = enabled
    }

    mutating func insert(sequence: UInt32, pcm: Data) -> Bool {
        guard (pcm.count == 320 || pcm.count == 640), !seen.contains(sequence) else { return false }
        if let expected, sequence < expected { return false }
        let maxQueued = hfpMode ? 16 : 24
        if frames.count >= maxQueued, let oldest = frames.keys.min() {
            guard sequence > oldest else { return false }
            frames.removeValue(forKey: oldest)
            skippedFrames += 1
            // Keep latency bounded. Pre-startup frames arriving while AVAudioEngine is still
            // warming up are trimmed to the freshest live voice without inflating targetFrames.
            expected = frames.keys.min()
            if hasDequeued { noteDiscontinuity() }
        }
        seen.insert(sequence); frames[sequence] = pcm
        if seen.count > 256, let oldest = seen.min() { seen.remove(oldest) }
        if expected == nil { expected = frames.keys.min() }
        if frames.count >= targetFrames { started = true }
        return true
    }

    mutating func noteDiscontinuity() {
        targetFrames = min(5, targetFrames + 1)
        stableFrameCount = 0
    }

    mutating func dequeue(liveStart: Bool = false) -> VoBLEPlaybackFrame? {
        // Only bypass initial buffering on a clean live stream. Keep the
        // learned cushion after loss, reconnects and explicit discontinuities.
        if liveStart && !hasDequeued && targetFrames == 2 && frames.count == 1 && skippedFrames == 0 {
            started = true
        }
        guard started, var sequence = expected else { return nil }
        // Never fabricate fake concealed frames or reset `started = false` while waiting for
        // the next real 20ms BLE packet: AVAudioPlayerNode already holds queued real audio!
        // Real hardware underrun PLC is handled directly at the output player only when empty.
        guard let next = frames.keys.min() else {
            return nil
        }
        // Long-call clock-drift guard: if Android 8kHz AudioRecord runs slightly faster than
        // iPhone's 48kHz AVAudioEngine over many minutes, gently trim 1 single frame when
        // backlog reaches >= 14 frames (280ms) instead of slamming into maxQueued!
        if hasDequeued && frames.count >= 14 && next == sequence {
            frames.removeValue(forKey: sequence)
            skippedFrames += 1
            sequence = sequence &+ 1
            expected = sequence
        }
        // Avoid stretching old syllables across a burst loss. Conceal at most
        // 40 ms, then resume at the next real packet without waiting.
        let maxMissing: UInt32 = (lastPCM?.count == 640 || hfpMode) ? 1 : 2
        if next > sequence, next - sequence > maxMissing {
            skippedFrames += Int(next - sequence)
            recoveringGap = true
            sequence = next
            if hasDequeued { noteDiscontinuity() }
        }
        hasDequeued = true
        expected = sequence &+ 1
        if let pcm = frames.removeValue(forKey: sequence) {
            lastPCM = pcm
            consecutiveConcealed = 0
            stableFrameCount += 1
            if stableFrameCount >= 200, targetFrames > 2 {
                targetFrames -= 1
                stableFrameCount = 0
            }
            let frame = VoBLEPlaybackFrame(sequence: sequence, pcm: pcm, concealed: false, resumed: recoveringGap)
            recoveringGap = false
            return frame
        }
        guard let previous = lastPCM, frames.keys.contains(where: { $0 > sequence }) else { return nil }
        consecutiveConcealed += 1
        var faded = Data(capacity: previous.count)
        let totalSamples = max(1, previous.count / 2)
        let isLongFrame = previous.count >= 640
        previous.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for index in 0..<totalSamples {
                let offset = index * 2
                let bits = UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
                let sample = Int16(bitPattern: bits)
                let gain: Float = isLongFrame
                    ? (0.85 - 0.35 * (Float(index) / Float(totalSamples)))
                    : 0.85
                let attenuated = Int16(Float(sample) * gain)
                faded.append(UInt8(truncatingIfNeeded: attenuated))
                faded.append(UInt8(truncatingIfNeeded: attenuated >> 8))
            }
        }
        lastPCM = faded
        noteDiscontinuity()
        return VoBLEPlaybackFrame(sequence: sequence, pcm: faded, concealed: true)
    }

    private static func attenuateFrame(_ previous: Data, factor: Float) -> Data {
        var faded = Data(capacity: previous.count)
        let totalSamples = max(1, previous.count / 2)
        previous.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for index in 0..<totalSamples {
                let offset = index * 2
                let bits = UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
                let sample = Int16(bitPattern: bits)
                let attenuated = Int16(Float(sample) * factor)
                faded.append(UInt8(truncatingIfNeeded: attenuated))
                faded.append(UInt8(truncatingIfNeeded: attenuated >> 8))
            }
        }
        return faded
    }

    mutating func reset() { self = VoBLEJitterBuffer(targetFrames: targetFrames) }
}

struct VoBLEMediaSessionIdentity: Equatable, Sendable {
    let callID: String
    let generation: UInt64
}

@MainActor
protocol VoBLEMediaWriting: AnyObject {
    var canSendWriteWithoutResponse: Bool { get }
    var maximumWriteLength: Int { get }
    func writeWithoutResponse(_ data: Data)
}

/// Crypto, G.711 and jitter-buffer work runs on a dedicated serial queue. BLE
/// callbacks arrive on the main actor, but a 20 ms media cadence must never make
/// SwiftUI and CallKit process every audio frame synchronously.
private final class VoBLEMediaCodecWorker: @unchecked Sendable {
    struct Snapshot: Sendable {
        var received = 0
        var dropped = 0
        var summary = "received=0 replay=0 late=0 invalid=0 skipped=0 concealed=0"
        var jitterTarget = 2
    }

    struct ReceivedFragment: Sendable {
        let data: Data
        let now: Date
    }

    private let queue: DispatchQueue
    private var identity: VoBLEMediaSessionIdentity?
    private var epoch: UInt64 = 0
    private var mediaKey = Data()
    private var sequence: UInt32 = 0
    private var timestamp: UInt32 = 0
    private var downlink = VoBLEAudioReassembler()
    private var jitter = VoBLEJitterBuffer()
    private var lastBufferOwner: VoBLEMediaSessionIdentity?
    private var adpcmEncoder = VoBLEIMAADPCMEncoder()
    private var hfpMode = false
    private var receivedSequences: Set<UInt32> = []
    private var dropped = 0
    private var received = 0
    private var replayDrops = 0
    private var jitterDrops = 0
    private var invalidDrops = 0
    private var concealed = 0

    init(queue: DispatchQueue) { self.queue = queue }

    func start(identity: VoBLEMediaSessionIdentity, epoch: UInt64, mediaKey: Data) {
        queue.async { [self] in
            self.identity = identity; self.epoch = epoch; self.mediaKey = mediaKey
            sequence = 0; timestamp = 0; downlink = VoBLEAudioReassembler()
            adpcmEncoder.reset(); hfpMode = false
            // Preserve adaptivity across a reconnect, not across unrelated calls.
            if lastBufferOwner == identity { jitter.reset() }
            else { jitter = VoBLEJitterBuffer(); lastBufferOwner = identity }
            jitter.setHfpMode(false); receivedSequences.removeAll(); dropped = 0
            received = 0; replayDrops = 0; jitterDrops = 0; invalidDrops = 0; concealed = 0
        }
    }

    func setHfpMode(_ enabled: Bool, identity candidate: VoBLEMediaSessionIdentity, epoch: UInt64) {
        queue.async { [self] in
            guard candidate == identity, self.epoch == epoch else { return }
            if hfpMode != enabled {
                hfpMode = enabled
                adpcmEncoder.reset()
                jitter.setHfpMode(enabled)
            }
        }
    }

    func stop(identity candidate: VoBLEMediaSessionIdentity, epoch: UInt64) {
        queue.async { [self] in
            guard candidate == identity, self.epoch == epoch else { return }
            identity = nil; mediaKey.removeAll(); jitter.reset(); receivedSequences.removeAll()
        }
    }

    func encode(
        identity candidate: VoBLEMediaSessionIdentity, epoch: UInt64,
        pcm: Data, discontinuity: Bool, maximumPacketLength: Int, keepalive: Bool = false,
        completion: @escaping @Sendable ([Data]?, Snapshot?) -> Void
    ) {
        queue.async { [self] in
            guard candidate == identity, self.epoch == epoch else { completion(nil, nil); return }
            guard keepalive ? pcm.isEmpty : (pcm.count == 320 || pcm.count == 640) else { completion(nil, snapshot); return }
            do {
                let useAdpcm = !keepalive && pcm.count == 640
                let codec: VoBLEAudioCodec = useAdpcm ? .imaAdpcm : .g711MuLaw
                let compressed = keepalive ? Data() : (useAdpcm ? adpcmEncoder.encode(pcm) : VoBLEMULaw.encode(pcm))
                let streamID: UInt8 = keepalive ? 2 : 1
                let sealed = try VoBLEMediaCipher.seal(
                    compressed, key: mediaKey, direction: .uplink, codec: codec, streamID: streamID,
                    sequence: sequence, timestamp: timestamp)
                let packet = VoBLEAudioPacket(
                    flags: discontinuity ? [.discontinuity] : [],
                    codec: codec, streamID: streamID, sequence: sequence,
                    sampleTimestamp: timestamp, payload: sealed.payload,
                    authenticationTag: sealed.authenticationTag)
                sequence &+= 1; timestamp &+= useAdpcm ? 320 : 160
                completion(try packet.encodedFragments(maximumPacketLength: maximumPacketLength), snapshot)
            } catch {
                dropped += 1
                completion(nil, snapshot)
            }
        }
    }

    func receive(
        _ fragments: [ReceivedFragment], identity candidate: VoBLEMediaSessionIdentity, epoch: UInt64,
        completion: @escaping @Sendable (Snapshot?) -> Void
    ) {
        queue.async { [self] in
            guard candidate == identity, self.epoch == epoch else { completion(nil); return }
            for fragment in fragments { receive(fragment.data, now: fragment.now) }
            completion(snapshot)
        }
    }

    private func receive(_ fragment: Data, now: Date) {
        do {
            guard let packet = try downlink.append(fragment, now: now) else { return }
            guard !receivedSequences.contains(packet.sequence) else {
                dropped += 1; replayDrops += 1; return
            }
            let compressed = try VoBLEMediaCipher.open(
                .init(payload: packet.payload, authenticationTag: packet.authenticationTag),
                key: mediaKey, direction: .downlink, codec: packet.codec, streamID: packet.streamID,
                sequence: packet.sequence, timestamp: packet.sampleTimestamp)
            receivedSequences.insert(packet.sequence)
            received += 1
            if receivedSequences.count > 256, let oldest = receivedSequences.min() {
                receivedSequences.remove(oldest)
            }
            if packet.flags.contains(.discontinuity) { jitter.noteDiscontinuity() }
            let decodedPCM: Data = packet.codec == .imaAdpcm
                ? VoBLEIMAADPCM.decode(compressed)
                : VoBLEMULaw.decode(compressed)
            if !jitter.insert(sequence: packet.sequence, pcm: decodedPCM) {
                dropped += 1; jitterDrops += 1
            }
        } catch { dropped += 1; invalidDrops += 1 }
    }

    func dequeue(
        maximumFrames: Int, liveStart: Bool, identity candidate: VoBLEMediaSessionIdentity, epoch: UInt64,
        completion: @escaping @Sendable ([VoBLEPlaybackFrame], Snapshot?) -> Void
    ) {
        queue.async { [self] in
            guard candidate == identity, self.epoch == epoch else { completion([], nil); return }
            var frames: [VoBLEPlaybackFrame] = []
            for _ in 0..<maximumFrames {
                guard let frame = jitter.dequeue(liveStart: liveStart) else { break }
                if frame.concealed { concealed += 1 }
                frames.append(frame)
            }
            completion(frames, snapshot)
        }
    }

    private var snapshot: Snapshot {
        Snapshot(received: received, dropped: dropped,
                 summary: "received=\(received) replay=\(replayDrops) late=\(jitterDrops) invalid=\(invalidDrops) skipped=\(jitter.skippedFrames) concealed=\(concealed)",
                 jitterTarget: jitter.targetFrames)
    }
}

@MainActor
final class VoBLEGATTMediaTransport {
    private struct QueuedFrame { var fragments: [Data]; var keepalive = false }
    private struct CapturedFrame {
        let pcm: Data
        let discontinuity: Bool
    }
    private let writer: any VoBLEMediaWriting
    private var identity: VoBLEMediaSessionIdentity?
    private var epoch: UInt64 = 0
    private var receiveOnly = false
    private var awaitingBridge = false
    private(set) var hfpCoexistenceMode = false
    private var hfpUplinkAccumulator = Data()
    private var lastAcceptedCount = 0
    private var lastValidDownlink: TimeInterval?

    func isArmed(for candidate: VoBLEMediaSessionIdentity) -> Bool {
        identity == candidate && !receiveOnly
    }

    func hasLiveDownlink(for candidate: VoBLEMediaSessionIdentity) -> Bool {
        guard identity == candidate, !receiveOnly, !awaitingBridge,
              let lastValidDownlink else { return false }
        return ProcessInfo.processInfo.systemUptime - lastValidDownlink < 0.35
    }
    private var keepaliveTask: Task<Void, Never>?
    private var keepaliveCount = 0
    private var queued: [QueuedFrame] = []
    private var captured: [CapturedFrame] = []
    private var downlink: [VoBLEMediaCodecWorker.ReceivedFragment] = []
    private var playback: [VoBLEPlaybackFrame] = []
    // These flags span session replacements: a blocked old request must not
    // allow every new session to enqueue another unbounded batch of work.
    private var encoding = false
    private var receiving = false
    private var requestingPlayback = false
    private var downlinkWhileRequesting = false
    private var encodingEpoch: UInt64?
    private var diagnostics = VoBLEMediaCodecWorker.Snapshot()
    private var localDroppedFrameCount = 0
    private var notificationCount = 0
    private var batchedNotificationCount = 0
    private let codec: VoBLEMediaCodecWorker
    var onPlaybackReady: (() -> Void)?

    init(writer: any VoBLEMediaWriting,
         codecQueue: DispatchQueue = DispatchQueue(label: "com.example.itamas.voble.media-codec", qos: .userInteractive)) {
        self.writer = writer
        codec = VoBLEMediaCodecWorker(queue: codecQueue)
    }
    var queuedFrameCount: Int { queued.count }
    var isRunning: Bool { identity != nil }
    var droppedFrameCount: Int { localDroppedFrameCount + diagnostics.dropped }
    var diagnosticSummary: String {
        diagnostics.summary + " notifications=\(notificationCount) batched_notifications=\(batchedNotificationCount) early_keepalives=\(keepaliveCount)"
    }
    var jitterTargetFrames: Int { diagnostics.jitterTarget }

    static func earlyMediaKey(_ key: Data, nonce: String) -> Data {
        Data(HMAC<SHA256>.authenticationCode(for: Data(("itamas-early-media-v1:" + nonce).utf8), using: SymmetricKey(data: key)))
    }

    func start(identity: VoBLEMediaSessionIdentity, mediaKey: Data, receiveOnly: Bool = false, earlyKeepalive: Bool = false, waitForBridge: Bool = false) throws {
        guard !identity.callID.isEmpty, identity.generation > 0, mediaKey.count == 32 else {
            throw VoBLEPairingError.invalidKey
        }
        keepaliveTask?.cancel(); keepaliveTask = nil
        epoch &+= 1
        self.identity = identity
        self.receiveOnly = receiveOnly
        lastAcceptedCount = 0
        lastValidDownlink = nil
        awaitingBridge = waitForBridge && !receiveOnly
        hfpCoexistenceMode = false
        hfpUplinkAccumulator.removeAll(keepingCapacity: true)
        queued.removeAll(); captured.removeAll(); downlink.removeAll(); playback.removeAll()
        localDroppedFrameCount = 0; diagnostics = .init()
        notificationCount = 0; batchedNotificationCount = 0; keepaliveCount = 0
        codec.start(identity: identity, epoch: epoch, mediaKey: mediaKey)
        if receiveOnly && earlyKeepalive {
            let sessionEpoch = epoch
            keepaliveTask = Task { [weak self] in
                // Match the normal 20 ms duplex cadence, but send authenticated
                // empty metadata only. No microphone, audio samples or call state change.
                for _ in 0..<6_000 {
                    do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
                    guard !Task.isCancelled, let self,
                          self.identity == identity, self.epoch == sessionEpoch else { return }
                    self.sendEarlyKeepalive()
                }
            }
        }
    }

    private func sendEarlyKeepalive() {
        guard receiveOnly, let identity, !encoding, queued.isEmpty,
              writer.canSendWriteWithoutResponse else { return }
        let epoch = epoch
        encoding = true; encodingEpoch = epoch
        codec.encode(identity: identity, epoch: epoch, pcm: Data(), discontinuity: false,
                     maximumPacketLength: writer.maximumWriteLength, keepalive: true) { [weak self] fragments, _ in
            Task { @MainActor in
                guard let self else { return }
                self.encoding = false; self.encodingEpoch = nil
                if self.identity == identity, self.epoch == epoch, self.receiveOnly, let fragments {
                    self.queued.append(QueuedFrame(fragments: fragments, keepalive: true))
                    self.drain()
                }
                self.encodeNext()
            }
        }
    }

    func stop(identity candidate: VoBLEMediaSessionIdentity) {
        guard candidate == identity else { return }
        keepaliveTask?.cancel(); keepaliveTask = nil
        codec.stop(identity: candidate, epoch: epoch)
        epoch &+= 1
        lastAcceptedCount = 0
        lastValidDownlink = nil
        hfpCoexistenceMode = false
        hfpUplinkAccumulator.removeAll(keepingCapacity: false)
        identity = nil; queued.removeAll(); captured.removeAll(); downlink.removeAll(); playback.removeAll()
    }

    func setHfpCoexistenceMode(_ enabled: Bool) {
        let effective = enabled && !receiveOnly
        guard hfpCoexistenceMode != effective else { return }
        hfpCoexistenceMode = effective
        hfpUplinkAccumulator.removeAll(keepingCapacity: true)
        if let identity {
            codec.setHfpMode(effective, identity: identity, epoch: epoch)
        }
    }

    func enqueueCapturedPCM(_ pcm: Data) {
        guard !receiveOnly, identity != nil, pcm.count == 320 else { return }
        let payloadPCM: Data
        if hfpCoexistenceMode {
            hfpUplinkAccumulator.append(pcm)
            guard hfpUplinkAccumulator.count >= 640 else { return }
            payloadPCM = Data(hfpUplinkAccumulator.prefix(640))
            hfpUplinkAccumulator.removeFirst(640)
        } else {
            payloadPCM = pcm
        }
        // While awaiting Android PCM bridge, keep only the freshest 3 frames (60ms) so
        // pre-answer silence/audio never bursts 400ms into Android's AudioTrack & TCP socket.
        // During live calls, bound uplink backpressure to 8 frames (160ms max).
        let maxUplinkBuffered = awaitingBridge ? 3 : 8
        let discontinuity = queued.count + captured.count + (encodingEpoch == epoch ? 1 : 0) >= maxUplinkBuffered
        if discontinuity {
            if !queued.isEmpty { queued.removeFirst() }
            else if !captured.isEmpty { captured.removeFirst() }
            if !awaitingBridge {
                localDroppedFrameCount += 1
            }
        }
        captured.append(CapturedFrame(pcm: payloadPCM, discontinuity: discontinuity && !awaitingBridge))
        encodeNext()
    }

    // Keep at most the 2 freshest frames (40ms) when transitioning from pre-answer to live uplink
    // so iPhone->caller voice starts instantaneously with zero accumulated backlog!
    func confirmBridge(_ candidate: VoBLEMediaSessionIdentity) {
        guard identity == candidate, awaitingBridge else { return }
        awaitingBridge = false
        if captured.count > 2 {
            captured.removeFirst(captured.count - 2)
        }
        encodeNext()
    }

    private func encodeNext() {
        guard !awaitingBridge else { return }
        guard !encoding, let identity, !captured.isEmpty else { return }
        let frame = captured.removeFirst()
        let epoch = epoch
        encoding = true; encodingEpoch = epoch
        let maximumLength = writer.maximumWriteLength
        codec.encode(identity: identity, epoch: epoch, pcm: frame.pcm,
                     discontinuity: frame.discontinuity, maximumPacketLength: maximumLength) {
            [weak self] fragments, snapshot in
            Task { @MainActor in
                guard let self else { return }
                self.encoding = false; self.encodingEpoch = nil
                if self.identity == identity, self.epoch == epoch {
                    if let snapshot { self.diagnostics = snapshot }
                    if let fragments {
                        self.queued.append(QueuedFrame(fragments: fragments))
                        self.drain()
                    }
                }
                self.encodeNext()
            }
        }
    }

    func peripheralIsReadyToSend() { drain() }

    func receiveDownlinkFragment(_ fragment: Data, now: Date = Date()) {
        guard identity != nil else { return }
        do {
            let parts = try VoBLEAudioNotification.fragments(fragment)
            notificationCount += 1
            if parts.count > 1 { batchedNotificationCount += 1 }
            for part in parts {
                if downlink.count >= 64 { downlink.removeFirst(); localDroppedFrameCount += 1 }
                downlink.append(.init(data: part, now: now))
            }
            receiveNext()
        } catch { localDroppedFrameCount += 1 }
    }

    private func receiveNext() {
        guard !receiving, let identity, !downlink.isEmpty else { return }
        let fragments = downlink
        downlink.removeAll(keepingCapacity: true)
        let epoch = epoch
        receiving = true
        codec.receive(fragments, identity: identity, epoch: epoch) { [weak self] snapshot in
            Task { @MainActor in
                guard let self else { return }
                self.receiving = false
                if self.identity == identity, self.epoch == epoch {
                    if let snapshot {
                        self.diagnostics = snapshot
                        if snapshot.received > self.lastAcceptedCount {
                            if self.requestingPlayback { self.downlinkWhileRequesting = true }
                            self.lastAcceptedCount = snapshot.received
                            self.lastValidDownlink = ProcessInfo.processInfo.systemUptime
                            self.confirmBridge(identity)
                        }
                    }
                    self.requestPlayback()
                }
                self.receiveNext()
            }
        }
    }

    func dequeuePlayback() -> VoBLEPlaybackFrame? {
        let frame = playback.isEmpty ? nil : playback.removeFirst()
        requestPlayback()
        return frame
    }

    private func requestPlayback() {
        let targetPrefetch = hfpCoexistenceMode ? 4 : 4
        guard !requestingPlayback, let identity, playback.count < targetPrefetch else { return }
        let epoch = epoch
        downlinkWhileRequesting = false
        requestingPlayback = true
        codec.dequeue(maximumFrames: targetPrefetch - playback.count, liveStart: !receiveOnly, identity: identity, epoch: epoch) {
            [weak self] frames, snapshot in
            Task { @MainActor in
                guard let self else { return }
                self.requestingPlayback = false
                if self.identity == identity, self.epoch == epoch {
                    if let snapshot { self.diagnostics = snapshot }
                    if !frames.isEmpty {
                        self.playback.append(contentsOf: frames)
                        self.onPlaybackReady?()
                    } else if self.downlinkWhileRequesting {
                        // A receive completed while an older empty dequeue was in flight.
                        self.requestPlayback()
                    }
                } else if self.identity != nil {
                    self.requestPlayback()
                }
            }
        }
    }

    private func drain() {
        while writer.canSendWriteWithoutResponse, !queued.isEmpty {
            var frame = queued.removeFirst()
            while writer.canSendWriteWithoutResponse, !frame.fragments.isEmpty {
                let fragment = frame.fragments.removeFirst()
                writer.writeWithoutResponse(fragment)
            }
            if !frame.fragments.isEmpty {
                queued.insert(frame, at: 0)
                return
            }
            if frame.keepalive { keepaliveCount += 1 }
        }
    }
}

struct VoBLEAudioStartGate: Equatable, Sendable {
    var mediaReady = false
    var callKitAudioActive = false
    var appAudioSessionActive = false
    var canStart: Bool { mediaReady && (callKitAudioActive || appAudioSessionActive) }
}
