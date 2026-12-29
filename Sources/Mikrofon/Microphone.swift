import AudioToolbox
import AVFoundation

protocol AudioInput {
    var authorization: AVAuthorizationStatus { get }
    func start(preferredUID: String?, output: @escaping (Data, Double) -> Void, failure: @escaping (Error) -> Void)
    func stop(_ done: @escaping () -> Void)
}

/// The queue requests PCM16 mono directly from Core Audio. Starting / stopping a
/// device can block, so neither operation runs on the UI or audio callback queue.
final class Microphone: AudioInput {
    var authorization: AVAuthorizationStatus { AVCaptureDevice.authorizationStatus(for: .audio) }
    private let control = DispatchQueue(label: "local.mikrofon.device", qos: .userInteractive)
    private let samples = DispatchQueue(label: "local.mikrofon.input", qos: .userInteractive)
    private var queue: AudioQueueRef?
    private var running = false // accessed on samples only

    typealias Output = (Data, Double) -> Void

    func start(preferredUID: String?, output: @escaping Output, failure: @escaping (Error) -> Void) {
        control.async { [self] in
            let device: InputDevice
            do {
                device = try InputDevices.snapshot().select(preferredUID)
            } catch {
                DispatchQueue.main.async { failure(error) }
                return
            }
            var format = AudioStreamBasicDescription(
                mSampleRate: Double(DictationPCM.sampleRate), mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kLinearPCMFormatFlagIsSignedInteger | kLinearPCMFormatFlagIsPacked,
                mBytesPerPacket: 2, mFramesPerPacket: 1, mBytesPerFrame: 2,
                mChannelsPerFrame: 1, mBitsPerChannel: 16, mReserved: 0)
            var input: AudioQueueRef?
            let status = AudioQueueNewInputWithDispatchQueue(&input, &format, 0, samples) {
                [weak self] audioQueue, buffer, _, _, _ in
                guard let self, self.running else { return }
                let count = Int(buffer.pointee.mAudioDataByteSize)
                if count > 0 {
                    let packet = Data(bytes: buffer.pointee.mAudioData, count: count)
                    let level = Self.level(packet)
                    DispatchQueue.main.async { output(packet, level) }
                }
                if AudioQueueEnqueueBuffer(audioQueue, buffer, 0, nil) != noErr && self.running {
                    self.running = false
                    DispatchQueue.main.async { failure(AppError.message("Audio input stopped. Check your microphone.")) }
                }
            }
            guard status == noErr, let input else {
                DispatchQueue.main.async { failure(AppError.message("Can’t open the microphone (\(status)).")) }
                return
            }
            queue = input
            do {
                // Pin this queue before allocating buffers or starting I/O.
                // Never let a failed bind continue on the system default.
                let uid = device.id as CFString
                let bound = withUnsafePointer(to: uid) {
                    AudioQueueSetProperty(input, kAudioQueueProperty_CurrentDevice,
                                          $0, UInt32(MemoryLayout<CFString>.size))
                }
                guard bound == noErr else {
                    throw AppError.message("Couldn’t select \(device.name) (\(bound)). Check General.")
                }
                // Keep 200 ms of queue capacity for scheduling hiccups, but
                // hand off each 20 ms packet as soon as it's ready.
                for _ in 0..<(DictationPCM.bytesPerSecond / 5 / DictationPCM.captureBytes) {
                    var buffer: AudioQueueBufferRef?
                    let result = AudioQueueAllocateBuffer(input, UInt32(DictationPCM.captureBytes), &buffer)
                    guard result == noErr, let buffer, AudioQueueEnqueueBuffer(input, buffer, 0, nil) == noErr else {
                        throw AppError.message("Couldn’t prepare microphone buffers.")
                    }
                }
                samples.sync { running = true }
                let start = AudioQueueStart(input, nil)
                guard start == noErr else { throw AppError.message("Check your audio input device (\(start)).") }
            } catch {
                dispose()
                DispatchQueue.main.async { failure(error) }
            }
        }
    }

    func stop(_ done: @escaping () -> Void = {}) {
        control.async { [self] in dispose(afterDrain: done) }
    }

    private func dispose(afterDrain: (() -> Void)? = nil) {
        // All earlier sample callbacks have enqueued their packets on main.
        // Commit now, in order, while Core Audio releases the device.
        samples.sync { running = false }
        if let afterDrain { DispatchQueue.main.async { afterDrain() } }
        guard let queue else { return }
        AudioQueueStop(queue, true)
        AudioQueueDispose(queue, true)
        self.queue = nil
    }

    static func level(_ packet: Data) -> Double {
        let count = packet.count / 2
        guard count > 0 else { return 0 }
        return packet.withUnsafeBytes { raw in
            let ints = raw.bindMemory(to: Int16.self)
            var sum = 0.0
            for i in 0..<count {
                let x = Double(ints[i]) / 32768
                sum += x * x
            }
            return sqrt(sum / Double(count))
        }
    }
}
