#if os(iOS)
import AVFoundation
import Combine
import DocumentCore
import Foundation

@MainActor
public final class AudioCapture: NSObject, ObservableObject, AVAudioRecorderDelegate {
    @Published public private(set) var draft: RecordingDraft?
    @Published public private(set) var recording = false
    @Published public private(set) var issue: String?
    private var recorder: AVAudioRecorder?
    private static weak var owner: AudioCapture?

    public override init() {
        super.init()
        let center = NotificationCenter.default
        center.addObserver(self,selector:#selector(interrupted(_:)),name:AVAudioSession.interruptionNotification,object:nil)
        center.addObserver(self,selector:#selector(routeChanged(_:)),name:AVAudioSession.routeChangeNotification,object:nil)
    }

    public static func inUse(_ id:UUID) -> Bool { owner?.draft?.id == id }
    public static var microphoneInUse:Bool { owner != nil }
    public var stamp:AudioStamp? {
        guard let draft, let recorder, recorder.isRecording else { return nil }
        return AudioStamp(clip:draft.id,offsetMS:Int((recorder.currentTime*1000).rounded()))
    }
    public func start(_ draft:RecordingDraft,file:URL) throws {
        guard Self.owner == nil else { throw NoteError.invalid("另一个窗口正在使用麦克风") }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord,mode:.default,options:[.defaultToSpeaker,.allowBluetoothHFP])
        try session.setActive(true)
        do {
            let settings:[String:Any] = [AVFormatIDKey:kAudioFormatLinearPCM,AVSampleRateKey:24000,
                AVNumberOfChannelsKey:1,AVLinearPCMBitDepthKey:16,AVLinearPCMIsFloatKey:false,AVLinearPCMIsBigEndianKey:false]
            let input = try AVAudioRecorder(url:file,settings:settings)
            input.delegate = self
            guard input.prepareToRecord(),input.record() else { throw NoteError.invalid("无法写入录音草稿，请检查麦克风和存储空间") }
            recorder = input
            self.draft = draft
            recording = true
            issue = nil
            Self.owner = self
        } catch {
            try? session.setActive(false,options:.notifyOthersOnDeactivation)
            throw error
        }
    }
    public func pause() {
        recorder?.pause()
        recording = false
    }
    public func resume() throws {
        guard let recorder else { throw NoteError.invalid("请先保存现有草稿，再开始新录音") }
        try AVAudioSession.sharedInstance().setActive(true)
        guard recorder.record() else { throw NoteError.invalid("无法继续录音，已保留草稿") }
        recording = true
        issue = nil
    }
    public func finish() {
        guard Self.owner === self else { return }
        recorder?.delegate = nil
        recorder?.stop()
        recorder = nil
        recording = false
        draft = nil
        Self.owner = nil
        do { try AVAudioSession.sharedInstance().setActive(false,options:.notifyOthersOnDeactivation) }
        catch { issue = error.localizedDescription }
    }
    nonisolated public func audioRecorderEncodeErrorDidOccur(_ input:AVAudioRecorder,error:Error?) {
        Task { @MainActor in
            guard recorder === input else { return }
            finish()
            issue = error?.localizedDescription ?? String(localized: "音频写入中断，已保留草稿")
        }
    }
    nonisolated public func audioRecorderDidFinishRecording(_ input:AVAudioRecorder,successfully flag:Bool) {
        Task { @MainActor in
            guard recorder === input else { return }
            finish()
            if !flag { issue = String(localized: "录音提前结束，已保留可恢复的文件") }
        }
    }
    @objc nonisolated private func interrupted(_ notice:Notification) {
        if (notice.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue {
            Task { @MainActor in if draft != nil { pause(); issue = String(localized: "系统中断了录音，可在中断结束后继续") } }
        }
    }
    @objc nonisolated private func routeChanged(_ notice:Notification) {
        if (notice.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
            Task { @MainActor in if draft != nil { pause(); issue = String(localized: "音频设备已断开，请确认麦克风后继续") } }
        }
    }
}
#endif
