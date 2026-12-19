import AppKit
import AVFoundation
import ApplicationServices
import Speech

/// マイクとアクセシビリティの権限を確認し、必要ならシステム設定へ案内する。
@MainActor
final class PermissionManager {
    enum Status: String { case granted, denied, notDetermined, restricted }

    var microphone: Status {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: .granted
        case .denied: .denied
        case .restricted: .restricted
        case .notDetermined: .notDetermined
        @unknown default: .denied
        }
    }

    var accessibility: Status {
        AXIsProcessTrusted() ? .granted : .denied
    }

    func requestMicrophone() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }

    /// システムのアクセシビリティ許可ダイアログを出す（未許可時のみ表示される）。
    func promptAccessibility() {
        let key = "AXTrustedCheckOptionPrompt" as CFString
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    func openMicrophoneSettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone")
    }

    func openAccessibilitySettings() {
        open("x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
    }

    private func open(_ s: String) {
        if let url = URL(string: s) { NSWorkspace.shared.open(url) }
    }

    /// SpeechTranscriber が ja_JP を扱えるか（M0 の実現性確認用。ダウンロードはしない）。
    func speechStatus() async -> String {
        let ja = Locale(identifier: "ja_JP")
        let supported = await SpeechTranscriber.supportedLocales
        let installed = await SpeechTranscriber.installedLocales
        let isSupported = supported.contains { $0.identifier(.bcp47) == ja.identifier(.bcp47) }
        let isInstalled = installed.contains { $0.identifier(.bcp47) == ja.identifier(.bcp47) }
        return "SpeechTranscriber available=\(SpeechTranscriber.isAvailable) ja_JP supported=\(isSupported) installed=\(isInstalled)"
    }
}
