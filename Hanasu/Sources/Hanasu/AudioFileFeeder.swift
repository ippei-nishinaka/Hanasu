import AVFoundation

/// テスト用：音声ファイルをマイクの代わりに実時間のペースで流し込む（音は出さない）。
enum AudioFileFeeder {
    static func feed(url: URL, into sink: AudioSink) async throws {
        let file = try AVAudioFile(forReading: url)
        let inFormat = file.processingFormat
        let converter = try FormatConverter(from: inFormat, to: sink.format)
        let chunk = AVAudioFrameCount(inFormat.sampleRate / 10)  // 100ms ずつ
        let clock = ContinuousClock()
        var next = clock.now
        // ファイルの終わりで read を呼ぶとエラー（nilError）になるので、残りがあるあいだだけ読む。
        while file.framePosition < file.length {
            guard let buf = AVAudioPCMBuffer(pcmFormat: inFormat, frameCapacity: chunk) else { break }
            try file.read(into: buf, frameCount: chunk)
            if buf.frameLength == 0 { break }
            if let out = converter.convert(buf) { sink.send(out) }
            next += .milliseconds(100)
            try await clock.sleep(until: next)
        }
    }
}
