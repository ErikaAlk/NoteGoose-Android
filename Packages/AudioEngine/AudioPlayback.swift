import AVFoundation
import Combine
import DocumentCore
import Foundation

@MainActor
public final class AudioPlayback: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published public private(set) var clip: DocumentAudio?
    @Published public private(set) var playing = false
    @Published public private(set) var rate: Float = 1
    @Published public private(set) var issue: String?
    @Published public private(set) var currentStrokeCue: AudioCue?
    private var timeline = AudioCueTimeline(ordered:[])
    private var cueWakeup: Task<Void,Never>?
    private var player: AVAudioPlayer?
    private var opening: UUID?

    public override init() {
        super.init()
        #if os(iOS)
        let center = NotificationCenter.default
        center.addObserver(self,selector:#selector(sessionInterrupted(_:)),name:AVAudioSession.interruptionNotification,object:nil)
        center.addObserver(self,selector:#selector(routeChanged(_:)),name:AVAudioSession.routeChangeNotification,object:nil)
        #endif
    }

    public var milliseconds: Int { Int(((player?.currentTime ?? 0) * 1000).rounded()) }
    public var stamp: AudioStamp? {
        guard let clip, player?.isPlaying == true else { return nil }
        return AudioStamp(clip:clip.id,offsetMS:min(milliseconds,clip.resource.durationMS))
    }

    public func open(_ next:DocumentAudio,file:URL) async throws {
        if clip?.id == next.id { return }
        stop()
        let request = UUID()
        opening = request
        let resource = try await Task.detached { try AudioSource.inspect(file) }.value
        guard opening == request else { throw CancellationError() }
        guard resource == next.resource else { throw NoteError.invalid("音频原件与记录不符") }
        let nextPlayer = try AVAudioPlayer(contentsOf:file)
        nextPlayer.enableRate = true
        nextPlayer.rate = rate
        nextPlayer.delegate = self
        guard nextPlayer.prepareToPlay() else { throw NoteError.invalid("无法准备播放音频") }
        player = nextPlayer
        clip = next
        issue = nil
    }

    public func setTimeline(_ ordered:[AudioCue], for clipID:UUID) {
        guard clip?.id == clipID else { return }
        timeline = AudioCueTimeline(ordered:ordered)
        synchronizeCue()
    }

    private func synchronizeCue() {
        cueWakeup?.cancel()
        cueWakeup = nil
        let now = milliseconds
        let position = timeline.position(at:now)
        if currentStrokeCue != position.stroke { currentStrokeCue = position.stroke }
        guard playing,let next = position.nextMS else { return }
        let seconds = Double(next-now)/1000/Double(rate)
        cueWakeup = Task { [weak self] in
            do { try await Task.sleep(for:.seconds(seconds)) } catch { return }
            self?.synchronizeCue()
        }
    }

    public func play() throws {
        guard let player else { throw NoteError.invalid("请先选择音频") }
        #if os(iOS)
        guard !AudioCapture.microphoneInUse else { throw NoteError.invalid("请先保存正在进行的录音") }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback)
        try session.setActive(true)
        #endif
        if milliseconds >= (clip?.resource.durationMS ?? Int.max) { player.currentTime = 0 }
        guard player.play() else { throw NoteError.invalid("无法播放音频") }
        playing = true
        synchronizeCue()
    }

    public func pause() { player?.pause(); playing = false; synchronizeCue() }
    public func stop() {
        cueWakeup?.cancel(); cueWakeup = nil
        timeline = AudioCueTimeline(ordered:[])
        currentStrokeCue = nil
        opening = nil
        player?.stop()
        player = nil
        clip = nil
        playing = false
        issue = nil
    }
    public func seek(to milliseconds:Int) {
        guard let player else { return }
        player.currentTime = min(player.duration,max(0,Double(milliseconds)/1000))
        synchronizeCue()
        objectWillChange.send()
    }
    public func setRate(_ value:Float) {
        guard [Float(0.5),1,1.5,2].contains(value) else { return }
        rate = value
        player?.rate = value
        synchronizeCue()
    }
    nonisolated public func audioPlayerDidFinishPlaying(_ sender:AVAudioPlayer,successfully flag:Bool) {
        Task { @MainActor in
            guard player === sender else { return }
            playing = false
            if flag { player?.currentTime = sender.duration }
            synchronizeCue()
            if !flag { issue = String(localized: "音频播放提前结束") }
        }
    }
    nonisolated public func audioPlayerDecodeErrorDidOccur(_ sender:AVAudioPlayer,error:Error?) {
        Task { @MainActor in
            guard player === sender else { return }
            pause()
            issue = error?.localizedDescription ?? String(localized: "音频解码失败")
        }
    }
    #if os(iOS)
    @objc nonisolated private func sessionInterrupted(_ notice:Notification) {
        if (notice.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.began.rawValue {
            Task { @MainActor in pause() }
        }
    }
    @objc nonisolated private func routeChanged(_ notice:Notification) {
        if (notice.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue {
            Task { @MainActor in pause() }
        }
    }
    #endif
}
