import AudioEngine
import DocumentCore
import Persistence
import SwiftUI
import UniformTypeIdentifiers

struct DocumentAudioPanel: View {
    @ObservedObject var library: LibraryModel
    @ObservedObject var playback: AudioPlayback
    @ObservedObject var capture: AudioCapture
    let store: NotebookStore
    let note: Notebook
    let page: UUID
    let editable: Bool
    let visit: (UUID,Stroke?) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var clips = [DocumentAudio]()
    @State private var drafts = [RecordingDraft]()
    @State private var discard: RecordingDraft?
    @State private var cues = [AudioCue]()
    @State private var importing = false
    @State private var busy = false
    @State private var failure: String?
    @State private var sharing: LibraryModel.ShareItem?

    var body: some View {
        NavigationStack {
            List {
                if editable {
                    ForEach(drafts.filter { $0.id != capture.draft?.id }) { draft in
                        Section(draft.name) {
                            Button("保存录音草稿") { perform { try await library.saveRecording(draft,on:page); try await reload() } }
                            Button("丢弃录音草稿",role:.destructive) { discard = draft }
                        }.disabled(AudioCapture.inUse(draft.id))
                    }
                    Button("导入音频",systemImage:"waveform.badge.plus") { importing = true }
                }
                ForEach(clips) { clip in
                    Button {
                        perform {
                            try await playback.open(clip,file:store.audioURL(clip.resource.hash))
                            cues = try await store.audioCues(for:clip.id)
                        }
                    } label: {
                        HStack {
                            Label(clip.name,systemImage:playback.clip?.id == clip.id ? "checkmark.circle.fill" : "waveform")
                            Spacer()
                            Text(clock(clip.resource.durationMS)).monospacedDigit().foregroundStyle(.secondary)
                        }
                    }
                }
                if let clip = playback.clip {
                    Section(clip.name) {
                        TimelineView(.periodic(from:.now,by:0.25)) { _ in
                            VStack(alignment:.leading) {
                                Slider(value:Binding(get:{ Double(playback.milliseconds) },set:{ playback.seek(to:Int($0)) }),
                                       in:0...Double(clip.resource.durationMS))
                                    .accessibilityLabel("播放位置")
                                Text(clock(playback.milliseconds) + " / " + clock(clip.resource.durationMS))
                                    .font(.caption.monospacedDigit())
                            }
                        }
                        Button(playback.playing ? String(localized: "暂停音频") : String(localized: "播放音频"),systemImage:playback.playing ? "pause.fill" : "play.fill") {
                            do { if playback.playing { playback.pause() } else { try playback.play(); dismiss() } }
                            catch { failure = error.localizedDescription }
                        }
                        Picker("播放速度",selection:Binding(get:{ playback.rate },set:playback.setRate)) {
                            ForEach([Float(0.5),1,1.5,2],id:\.self) { value in Text("\(value.formatted())×").tag(value) }
                        }.pickerStyle(.segmented)
                        Button("导出音频原件",systemImage:"square.and.arrow.up") {
                            perform {
                                let original = store.audioURL(clip.resource.hash)
                                let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
                                let url = try await Task.detached {
                                    guard try AudioSource.inspect(original) == clip.resource else { throw NoteError.invalid(String(localized: "音频原件校验失败")) }
                                    try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
                                    let filename = String(clip.name.prefix(48)).replacingOccurrences(of:"/",with:"_")
                                    let url = directory.appendingPathComponent((filename.isEmpty ? String(localized: "音频") : filename)+"."+clip.resource.container.rawValue)
                                    do { try FileManager.default.copyItem(at:original,to:url) }
                                    catch { try? FileManager.default.removeItem(at:directory); throw error }
                                    return url
                                }.value
                                sharing = LibraryModel.ShareItem(url:url,temporaryDirectory:directory)
                            }
                        }
                        if editable {
                            Button("移除音频",role:.destructive) {
                                perform {
                                    if await library.editPages(.removeAudio(page:page,clip:clip.id)) { try await reload() }
                                    else { failure = library.message }
                                }
                            }
                        }
                    }
                    if !cues.isEmpty {
                        Section("书写与编辑时间轴") {
                            ForEach(cues) { cue in
                                if let index = note.pages.firstIndex(where:{ $0.id == cue.page }) {
                                    Button {
                                        perform {
                                            let stroke = try await store.visibleStroke(for:cue)
                                            playback.seek(to:cue.time.offsetMS)
                                            visit(cue.page,stroke)
                                        }
                                    } label: {
                                        HStack {
                                            Label(String(localized: "第 \(index+1) 页 · ")+(cue.stroke == nil ? String(localized: "编辑") : String(localized: "笔迹")),systemImage:cue.stroke == nil ? "square.and.pencil" : "pencil")
                                            Spacer()
                                            Text(clock(cue.time.offsetMS)).monospacedDigit()
                                        }
                                    }.accessibilityIdentifier("audio-cue")
                                }
                            }
                        }
                    }
                }
                if let error = failure ?? capture.issue ?? playback.issue { Text(error).foregroundStyle(.red) }
            }.disabled(busy)
            .overlay { if busy { ProgressView() } }
            .navigationTitle("录音列表")
            .toolbar { ToolbarItem(placement:.confirmationAction) { Button("完成") { dismiss() } } }
        }
        .task { do { try await reload() } catch { failure = error.localizedDescription } }
        .fileImporter(isPresented:$importing,allowedContentTypes:[.audio]) { result in
            perform {
                let url = try result.get()
                let prepared = try await Task.detached { try PreparedAudio(url) }.value
                if await library.editPages(.attachAudio(page:page,clip:prepared.clip),audio:prepared) {
                    try await reload()
                    try await playback.open(prepared.clip,file:store.audioURL(prepared.clip.resource.hash))
                    cues = []
                } else { failure = library.message }
            }
        }
        .onChange(of:capture.draft?.id) { _, _ in
            Task { do { try await reload() } catch { failure = error.localizedDescription } }
        }
        .confirmationDialog("丢弃这段尚未保存的录音？",isPresented:Binding(get:{ discard != nil },set:{ if !$0 { discard = nil } }),presenting:discard) { draft in
            Button("丢弃",role:.destructive) {
                perform {
                    guard !AudioCapture.inUse(draft.id) else { throw NoteError.invalid(String(localized: "录音正在进行")) }
                    try await store.discardDraft(draft)
                    try await reload()
                }
            }
        }
        .sheet(item:$sharing) { Activity(url:$0.url,temporaryDirectory:$0.temporaryDirectory) }
    }
    private func reload() async throws {
        drafts = try await store.recordingDrafts(in:note.id)
        clips = try await store.audioClips(in:note.id)
        if let selected = playback.clip {
            cues = try await store.audioCues(for:selected.id)
        } else { cues = [] }
    }
    private func perform(_ action:@escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        failure = nil
        Task { @MainActor in
            defer { busy = false }
            do { try await action() }
            catch is CancellationError { }
            catch let error as CocoaError where error.code == .userCancelled { }
            catch { failure = error.localizedDescription }
        }
    }
    private func clock(_ ms:Int) -> String { String(format:"%d:%02d",ms/60000,ms/1000%60) }
}

/// Only the window that owns this player follows its clock.
struct PaperAudioFollow: View {
    @ObservedObject var playback:AudioPlayback
    let library:LibraryModel
    let store:NotebookStore
    let document:UUID
    let viewport:ViewportHandle
    @State private var edits = 0
    private struct IndexKey:Equatable { let clip:UUID?; let edits:Int }

    var body:some View {
        // Only observe playback and drive tasks. Keep the background host
        // zero-sized so it never becomes an empty full-screen accessibility element.
        Color.clear.frame(width:0,height:0).allowsHitTesting(false).accessibilityHidden(true)
            .onReceive(LibraryModel.windowEdits) { event in
                if playback.clip != nil,event.library == store.root,event.document == document { edits += 1 }
            }
            .task(id:IndexKey(clip:playback.clip?.id,edits:edits)) {
                guard let clip = playback.clip else { return }
                do {
                    let cues = try await store.audioCues(for:clip.id)
                    try Task.checkCancellation()
                    playback.setTimeline(cues,for:clip.id)
                } catch { if !Task.isCancelled { library.message = error.localizedDescription } }
            }
            .task(id:playback.currentStrokeCue) {
                let cue = playback.currentStrokeCue
                do {
                    var stroke:Stroke?
                    if let cue { stroke = try await store.visibleStroke(for:cue) }
                    try Task.checkCancellation()
                    guard library.active?.id == document,playback.currentStrokeCue == cue else { return }
                    viewport.view?.followAudioStroke(on:cue?.page,stroke:stroke)
                } catch { if !Task.isCancelled { library.message = error.localizedDescription } }
            }
            .onDisappear { viewport.view?.followAudioStroke(on:nil,stroke:nil) }
    }
}

struct AudioQuickMenu: View {
    let library:LibraryModel
    @ObservedObject var capture:AudioCapture
    let document:UUID
    let page:UUID
    let editable:Bool
    let openList:() -> Void
    @State private var busy = false

    var body:some View {
        Menu {
            if let draft = capture.draft, draft.document == document {
                Button(capture.recording ? String(localized: "暂停录音") : String(localized: "继续录音"),systemImage:capture.recording ? "pause.fill" : "mic.fill") {
                    perform { if capture.recording { capture.pause() } else { try capture.resume() } }
                }
                Button("结束并保存录音",systemImage:"stop.fill") {
                    perform { try await library.saveRecording(draft,on:page) }
                }
                Divider()
            } else if editable {
                Button("开始录音",systemImage:"record.circle") {
                    perform { try await library.beginRecording(in:document,on:page) }
                }
                Divider()
            }
            Button("录音列表",systemImage:"list.bullet") { openList() }
        } label: {
            Image(systemName:capture.draft == nil ? "mic" : capture.recording ? "mic.fill" : "pause.circle.fill")
                .font(.system(size:19))
                .foregroundStyle(capture.draft == nil ? Color.primary : .red)
                .frame(width:44,height:44).contentShape(Rectangle())
        }
        .accessibilityLabel("文档音频")
        .accessibilityValue(capture.draft == nil ? String(localized: "空闲") : capture.recording ? String(localized: "录音中") : String(localized: "录音已暂停"))
        .disabled(busy)
        .onChange(of:capture.issue) { _,issue in if let issue { library.message = issue } }
    }

    private func perform(_ action:@escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do { try await action() }
            catch is CancellationError {}
            catch { library.message = error.localizedDescription }
        }
    }
}

private struct PaperAudioScrubber:View {
    let position:Int
    let duration:Int
    let seek:(Int) -> Void
    let move:(CGSize,Bool) -> Void
    @State private var touchStart:Date?
    @State private var moving:Bool?
    @GestureState private var touching = false
    @Environment(\.layoutDirection) private var direction

    var body:some View {
        GeometryReader { geometry in
            let width = max(1,geometry.size.width)
            let progress = min(1,max(0,Double(position)/Double(max(1,duration))))
            ZStack(alignment:.leading) {
                Capsule().fill(.secondary.opacity(0.3)).frame(height:4)
                Capsule().fill(Color.primary).frame(width:width*progress,height:4)
                Circle().fill(Color.primary).frame(width:12,height:12)
                    .offset(x:(direction == .rightToLeft ? -1 : 1)*(width-12)*progress)
            }
            .frame(width:width,height:geometry.size.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance:0,coordinateSpace:.global)
                .updating($touching) { _,state,_ in state = true }
                .onChanged { value in
                    if touchStart == nil { touchStart = value.time }
                    if moving == nil, hypot(value.translation.width,value.translation.height) >= 4 {
                        moving = touchStart.map { value.time.timeIntervalSince($0) >= 0.35 } ?? false
                    }
                    if moving == true { move(value.translation,false) }
                    else if moving == false { scrub(value.location.x,in:geometry.frame(in:.global)) }
                }
                .onEnded { value in
                    if moving == true { move(value.translation,true) }
                    else { scrub(value.location.x,in:geometry.frame(in:.global)) }
                    moving = nil; touchStart = nil
                })
            .onChange(of:touching) { _,down in
                if !down { moving = nil; touchStart = nil; move(.zero,false) }
            }
        }
        .frame(minWidth:36,idealWidth:220,maxWidth:.infinity,minHeight:44,maxHeight:44)
        .accessibilityRepresentation {
            Slider(value:Binding(get:{ Double(position) },set:{ seek(Int($0)) }),in:0...Double(duration))
                .accessibilityLabel("纸面播放位置")
        }
    }
    private func scrub(_ x:CGFloat,in frame:CGRect) {
        let fraction = min(1,max(0,(x-frame.minX)/max(1,frame.width)))
        seek(Int(((direction == .rightToLeft ? 1-fraction : fraction)*Double(duration)).rounded()))
    }

}

struct PaperAudioPlayer: View {
    @ObservedObject var playback:AudioPlayback
    @Binding var x:Double
    @Binding var y:Double
    @State private var translation = CGSize.zero
    let open:() -> Void
    let failed:(String) -> Void

    var body:some View {
        if let clip = playback.clip {
            GeometryReader { geometry in
                let width = min(geometry.size.width,min(408,max(236,geometry.size.width*0.78)))
                let travel = CGSize(width:max(0,geometry.size.width-width),height:max(0,geometry.size.height-52))
                let move:(CGSize,Bool) -> Void = { delta,ended in
                    if ended {
                        if travel.width > 0 { x = min(1,max(0,x+delta.width/travel.width)) }
                        if travel.height > 0 { y = min(1,max(0,y+delta.height/travel.height)) }
                        translation = .zero
                    } else { translation = delta }
                }
                EditorGlassGroup {
                    HStack(spacing:0) {
                        Image(systemName:"line.3.horizontal").foregroundStyle(.secondary)
                            .frame(width:44,height:44).contentShape(Rectangle())
                            .accessibilityLabel("移动播放器")
                            .accessibilityAction(named:String(localized: "移到上方")) { y = 0 }
                            .accessibilityAction(named:String(localized: "移到下方")) { y = 1 }
                            .accessibilityAction(named:String(localized: "移到左侧")) { x = 0 }
                            .accessibilityAction(named:String(localized: "移到右侧")) { x = 1 }
                            .gesture(DragGesture(minimumDistance:2,coordinateSpace:.global)
                                .onChanged { move($0.translation,false) }.onEnded { move($0.translation,true) })
                        EditorIcon(title:playback.playing ? String(localized: "在纸面暂停音频") : String(localized: "在纸面播放音频"),
                                   symbol:playback.playing ? "pause.fill" : "play.fill") {
                            do {
                                if playback.playing { playback.pause() }
                                else { try playback.play() }
                            } catch { failed(error.localizedDescription) }
                        }
                        TimelineView(.animation(minimumInterval:0.5,paused:!playback.playing)) { _ in
                            let seconds = playback.milliseconds/1000
                            let time = String(format:"%d:%02d",seconds/60,seconds%60)
                            HStack(spacing:0) {
                                PaperAudioScrubber(position:playback.milliseconds,duration:clip.resource.durationMS,seek:playback.seek,move:move)
                                Button(action:open) {
                                    Text(time).font(.subheadline.monospacedDigit()).frame(minWidth:44,minHeight:44)
                                }.accessibilityLabel("音频时间轴").accessibilityValue(time).accessibilityHint(clip.name)
                            }
                        }
                        EditorIcon(title:String(localized: "关闭纸面播放器"),symbol:"xmark") { playback.stop() }
                    }.frame(maxWidth:.infinity)
                }
                .buttonStyle(.plain)
                .frame(width:width,height:52)
                .offset(x:min(travel.width,max(0,x*travel.width+translation.width)),
                        y:min(travel.height,max(0,y*travel.height+translation.height)))
            }
            .onDisappear { translation = .zero }
        }
    }
}
