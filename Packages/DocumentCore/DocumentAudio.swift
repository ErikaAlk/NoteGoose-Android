import Foundation

public enum AudioContainer: String, Codable, Sendable {
    case m4a, wav, aiff, caf, mp3, aac
}

public struct AudioResource: Codable, Equatable, Sendable {
    public let hash: String
    public let container: AudioContainer
    public let durationMS: Int
    public init(hash:String,container:AudioContainer,durationMS:Int) {
        self.hash = hash; self.container = container; self.durationMS = durationMS
    }
}

public struct DocumentAudio: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let name: String
    public let resource: AudioResource
    public init(id:UUID = UUID(),name:String,resource:AudioResource) {
        self.id = id; self.name = name; self.resource = resource
    }
}

public struct AudioStamp: Codable, Equatable, Sendable {
    public let clip: UUID
    public let offsetMS: Int
    public init(clip:UUID,offsetMS:Int) { self.clip = clip; self.offsetMS = offsetMS }
}

public struct AudioCue: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let page: UUID
    public let stroke: UUID?
    public let time: AudioStamp
    public init(id:UUID,page:UUID,stroke:UUID?,time:AudioStamp) {
        self.id = id; self.page = page; self.stroke = stroke; self.time = time
    }
}

/// Cues arrive in persisted time / insertion order. At a shared timestamp the last event wins.
public struct AudioCueTimeline {
    private let ordered: [AudioCue]
    public init(ordered:[AudioCue]) { self.ordered = ordered }

    public func position(at milliseconds:Int) -> (stroke:AudioCue?, nextMS:Int?) {
        var low = 0, high = ordered.count
        while low < high {
            let middle = low + (high-low)/2
            if ordered[middle].time.offsetMS <= milliseconds { low = middle+1 }
            else { high = middle }
        }
        let last = low > 0 ? ordered[low-1] : nil
        return (last?.stroke == nil ? nil : last, low < ordered.count ? ordered[low].time.offsetMS : nil)
    }
}

public struct RecordingDraft: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let document: UUID
    public let page: UUID
    public let created: Date
    public var name: String { String(localized: "录音 ") + created.formatted(date:.abbreviated,time:.standard) }
    public init(document:UUID,page:UUID) {
        self.id = UUID(); self.document = document; self.page = page; self.created = Date()
    }
}

public enum AudioLinkError: LocalizedError {
    case missing
    public var errorDescription: String? { String(localized: "音频已移除或时间位置与笔记不匹配") }
}
