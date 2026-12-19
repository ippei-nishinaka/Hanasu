import AVFoundation

/// AVAudioEngine でマイクから取り込み、認識エンジンが求める形式に変換して流し込む。
/// タップのコールバックはオーディオスレッドで呼ばれるため、このクラスは MainActor にしない。
final class AudioCapture {
    private let engine = AVAudioEngine()
    private(set) var isRunning = false

    let stats = Stats()

    /// 録音を書き出しているファイル（テスト音声を本人の声で作るときだけ）。
    private var recorder: Recorder?

    /// 入力デバイス名の一部（空ならシステムの既定）。recordTo：マイクの音をそのままこのファイルにも書く（開発用）。
    func start(into sink: AudioSink, device: String, recordTo: URL? = nil) throws {
        let input = engine.inputNode
        if !device.isEmpty {
            if let d = AudioDevices.find(device), let unit = input.audioUnit {
                var id = d.id
                let err = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice,
                                               kAudioUnitScope_Global, 0, &id, UInt32(MemoryLayout<AudioDeviceID>.size))
                if err != noErr { AppLog.write("入力デバイスの切り替えに失敗 \(d.name) err=\(err)") }
            } else {
                AppLog.write("入力デバイスが見つからない: \(device)（既定のデバイスを使う）")
            }
        }
        let inFormat = input.outputFormat(forBus: 0)
        AppLog.write("audio in=\(inFormat) out=\(sink.format)")
        let converter = try FormatConverter(from: inFormat, to: sink.format)
        stats.reset()
        recorder = nil
        if let recordTo {
            do { recorder = Recorder(try AVAudioFile(forWriting: recordTo, settings: inFormat.settings)) }
            catch { AppLog.write("録音ファイルを作れない: \(error)") }
        }
        Self.installTap(on: input, format: inFormat, converter: converter, sink: sink, stats: stats, recorder: recorder)
        engine.prepare()
        do { try engine.start() } catch { input.removeTap(onBus: 0); throw error }
        isRunning = true
    }

    func stop() {
        guard isRunning else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        recorder = nil  // 閉じる
        isRunning = false
    }

    /// AVAudioFile はオーディオスレッドからだけ書く（stop でタップを外してから閉じる）。
    final class Recorder: @unchecked Sendable {
        let file: AVAudioFile
        init(_ f: AVAudioFile) { file = f }
    }

    private static func installTap(on node: AVAudioInputNode, format: AVAudioFormat,
                                   converter: FormatConverter, sink: AudioSink, stats: Stats, recorder: Recorder?) {
        node.installTap(onBus: 0, bufferSize: 1024, format: format) { @Sendable buffer, _ in
            try? recorder?.file.write(from: buffer)
            stats.inFrames += Int(buffer.frameLength)
            if let ch = buffer.floatChannelData?[0] {
                for i in 0..<Int(buffer.frameLength) { stats.peak = max(stats.peak, abs(ch[i])) }
            }
            if let out = converter.convert(buffer) {
                stats.outFrames += Int(out.frameLength)
                sink.send(out)
            }
        }
    }

    /// 取り込み量と音量のピーク（診断用）。
    final class Stats: @unchecked Sendable {
        var inFrames = 0, outFrames = 0
        var peak: Float = 0
        func reset() { inFrames = 0; outFrames = 0; peak = 0 }
        var summary: String { "in=\(inFrames) out=\(outFrames) peak=\(String(format: "%.3f", peak))" }
    }
}

/// サンプリングレートや形式の変換（例: 48kHz Float32 → 16kHz Int16）。
final class FormatConverter: @unchecked Sendable {
    enum ConvertError: Error { case unsupported }
    private let converter: AVAudioConverter?
    private let target: AVAudioFormat

    init(from source: AVAudioFormat, to target: AVAudioFormat) throws {
        self.target = target
        if source == target {
            converter = nil
        } else {
            guard let c = AVAudioConverter(from: source, to: target) else { throw ConvertError.unsupported }
            converter = c
        }
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let converter else { return buffer }
        let ratio = target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
        let fed = Flag()
        var error: NSError?
        converter.convert(to: out, error: &error) { _, status in
            if fed.value { status.pointee = .noDataNow; return nil }
            fed.value = true
            status.pointee = .haveData
            return buffer
        }
        return (error == nil && out.frameLength > 0) ? out : nil
    }

    private final class Flag: @unchecked Sendable { var value = false }
}
