import BitChordCore
import Perception
import SwiftUI
import UIKit
import AVKit
import Photos

// Ports app/src/main/java/com/music/bitchord/ui/player/AndroidLyricsShareSheet.kt: the picked lines,
// drawn, with the two things you can do to the picture. Built on the Replay's sheet — the same
// preview, the same two buttons — because it is the same job: a card, saved to Photos or handed to
// the system share sheet.
//
// The iOS sheet adds one thing Android does not have: a story toggle. A card is only as tall as its
// passage, which is right for a chat but leaves a 9:16 story frame with bands to spare, so the
// toggle redraws it to fill the frame and back again.

/// The sheet's state: the picture, whether it is drawn as a story, and the two actions
/// (Android's `image` / `failed` / `saved` and the drawing effect).
@MainActor
@Perceptible
final class LyricsShareModel {
    private(set) var card: UIImage?
    private(set) var style: LyricsCardStyle = .gradient
    private(set) var showLogo = true
    private(set) var story = false
    private(set) var failed = false
    private(set) var saved = false
    private(set) var saving = false

    @PerceptionIgnored private let draw: (Bool, Bool, LyricsCardStyle) async -> UIImage?
    @PerceptionIgnored private let saver: ReplayPhotoSaver

    convenience init(story: Bool = false, draw: @escaping (Bool) async -> UIImage?, saver: @escaping ReplayPhotoSaver = ReplayPhotos.live) {
        self.init(story: story, drawCard: { story, _, _ in await draw(story) }, saver: saver)
    }

    init(story: Bool = false, drawCard: @escaping (Bool, Bool, LyricsCardStyle) async -> UIImage?, saver: @escaping ReplayPhotoSaver = ReplayPhotos.live) {
        self.story = story
        self.draw = drawCard
        self.saver = saver
    }

    var ready: Bool { card != nil }
    var canSave: Bool { ready && !saved && !saving }
    var canShare: Bool { ready }
    /// The other shape is only worth offering once there is a picture, and not while a save of the
    /// current one is still in flight: that save's answer belongs to the card it was given, and a
    /// redraw underneath would take it for the new one.
    var canToggleStory: Bool { ready && !saving }
    /// Once the picture is in the gallery the button says so itself, rather than sitting there
    /// offering to do it again.
    var saveLabel: String { saved ? L10n.savedBang : L10n.save }
    /// What the story button offers: the other shape.
    var storyLabel: String { story ? L10n.lyricsShareStoryRevert : L10n.lyricsShareStory }

    func render() async {
        card = nil
        failed = false
        saved = false
        if let image = await draw(story, showLogo, style) {
            card = image
        } else {
            failed = true
        }
    }

    /// Redraws the passage in the other shape — the full 9:16 story, or back to the strip its lines
    /// make.
    func toggleStory() async {
        guard canToggleStory else { return }
        story.toggle()
        await render()
    }

    func setLogo(_ visible: Bool) async {
        guard canToggleStory, showLogo != visible else { return }
        showLogo = visible
        await render()
    }

    func setStyle(_ value: LyricsCardStyle) async {
        guard canToggleStory, value != style else { return }
        style = value
        await render()
    }

    func save() async {
        guard let card, canSave else { return }
        saving = true
        saved = await saver(card)
        saving = false
    }
}

struct LyricsShareSheet: View {
    @Environment(\.bitChordOptionalPlayer) private var player
    @State private var video = false
    @State private var movie: URL?
    @State private var previewPlayer: AVPlayer?
    @State private var exportError: String?
    @State private var movieSaved = false
    let request: LyricsShareRequest

    private var source: AVURLAsset? {
        if let url = PlaybackSourceFactory.localFileURL(of: request.song) ?? player?.sources.savedFile(request.song)?.url {
            return AVURLAsset(url: url)
        }
        guard player?.currentSong == request.song, let stream = player?.currentStream else { return nil }
        return AVURLAsset(url: stream.url, options: ["AVURLAssetHTTPHeaderFieldsKey": stream.headers])
    }

    private var timed: Bool {
        request.lines.filter { !$0.isGap }.allSatisfy { ($0.stopMs ?? 0) > ($0.startMs ?? 0) }
    }
    @State private var model: LyricsShareModel

    init(request: LyricsShareRequest, saver: @escaping ReplayPhotoSaver = ReplayPhotos.live) {
        self.request = request
        _model = State(initialValue: LyricsShareModel(drawCard: { story, showLogo, style in
            await LyricsShareCard.render(request: request, story: story, showLogo: showLogo, style: style)
        }, saver: saver))
    }

    var body: some View {
        WithPerceptionTracking {

        ScrollView {
        VStack(alignment: .leading, spacing: 0) {
            Text(L10n.lyricsShareTitle)
                .font(.title.weight(.heavy))
                .accessibilityAddTraits(.isHeader)
                .padding(.bottom, 4)
            Text(L10n.lyricsShareDescription)
                .font(.subheadline)
                .foregroundStyle(.secondary)

            VStack(spacing: 8) {
                Picker("Format", selection: $video) {
                    Text("Video").tag(true).disabled(!timed || source == nil)
                    Text("Image").tag(false)
                }
                .pickerStyle(.segmented)
                Picker("Style", selection: Binding(get: { model.style }, set: { value in
                    Task { await model.setStyle(value) }
                })) {
                    ForEach(LyricsCardStyle.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                .disabled(!model.canToggleStory)

            }
            .padding(8)
            .modifier(BitChordGlass(shape: RoundedRectangle(cornerRadius: 18, style: .continuous)))
            .padding(.top, 12)

            preview
                .padding(.top, 16)

            // Android's story toggle is the same `ShareAction` as Save and Share, full width: the
            // three things you can do to the picture read as one set, and it is only live once
            // there is a picture to reshape.
            ShareActionButton(title: model.storyLabel,
                              symbol: model.story ? "rectangle" : "rectangle.portrait",
                              accent: false, enabled: model.canToggleStory) {
                Haptics.shared.play(.tap)
                Task { await model.toggleStory() }
            }
            .frame(maxWidth: .infinity)
            .padding(.top, 14)
            .accessibilityIdentifier("lyricsShare.story")

            Toggle("Show BitChord logo", isOn: Binding(
                get: { model.showLogo },
                set: { visible in Task { await model.setLogo(visible) } }
            ))
            .disabled(!model.canToggleStory)
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .modifier(BitChordGlass(shape: RoundedRectangle(cornerRadius: 16, style: .continuous)))
            .padding(.top, 12)

            if model.failed {
                Text(L10n.couldntDrawPicture)
                    .font(.subheadline)
                    .foregroundStyle(.red)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 12)
            } else {
                Color.clear.frame(height: 12)
            }

            if video {
                if let exportError { Text(exportError).font(.footnote) }
                if let movie {
                    HStack {
                        Button(movieSaved ? L10n.savedBang : L10n.save) {
                            Task {
                                do {
                                    try await PHPhotoLibrary.shared().performChanges {
                                        PHAssetChangeRequest.creationRequestForAssetFromVideo(atFileURL: movie)
                                    }
                                    if self.movie == movie { movieSaved = true }
                                } catch { exportError = error.localizedDescription }
                            }
                        }.buttonStyle(.bordered).disabled(movieSaved)
                        ShareLink(item: movie).buttonStyle(.borderedProminent)
                    }
                } else if exportError == nil { ProgressView("Preparing video…") }
            } else {
            HStack(spacing: 12) {
                ShareActionButton(title: model.saveLabel,
                                  symbol: model.saved ? "checkmark" : "square.and.arrow.down",
                                  accent: false, enabled: model.canSave) {
                    Haptics.shared.play(.tap)
                    Task { await model.save() }
                }
                .accessibilityIdentifier("lyricsShare.save")
                if let card = model.card {
                    ShareLink(item: Image(uiImage: card),
                              preview: SharePreview(L10n.shareYourLyrics, image: Image(uiImage: card))) {
                        ShareActionLabel(title: L10n.share, symbol: "square.and.arrow.up", accent: true, enabled: true)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("lyricsShare.share")
                } else {
                    ShareActionButton(title: L10n.share, symbol: "square.and.arrow.up", accent: true, enabled: false) {}
                }
            }
            .padding(.top, 22)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 28)
        .padding(.bottom, 20)
        }
        .task { await model.render() }
        .task(id: [video.description, model.story.description, model.showLogo.description, model.style.rawValue].joined(separator: "/")) {
            previewPlayer?.pause()
            previewPlayer = nil
            movie = nil
            movieSaved = false
            exportError = nil
            guard video else { return }
            guard let source, timed else { exportError = "Timed lyrics and readable song audio are required."; return }
            do {
                let url = try await LyricsMovie.export(request: request, source: source, story: model.story,
                                                      logo: model.showLogo, style: model.style)
                if Task.isCancelled { try? FileManager.default.removeItem(at: url); return }
                movie = url
                previewPlayer = AVPlayer(url: url)
            } catch { if !Task.isCancelled { exportError = error.localizedDescription } }
        }
        .presentationDetents([.large])

        }
    }

    /// The card is only as tall as its lines, so the frame follows it: a strip comes out wide, a
    /// full verse narrow, both about the same height on screen rather than a fixed box with bands to
    /// spare.
    private var preview: some View {
        let ratio = previewRatio
        return Color.clear
            .aspectRatio(ratio, contentMode: .fit)
            .frame(maxWidth: 340, maxHeight: 270)
            .overlay { previewContent }
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
            .frame(maxWidth: .infinity)
    }

    private var previewRatio: CGFloat {
        guard let card = model.card, card.size.height > 0 else { return 9 / 16 }
        return card.size.width / card.size.height
    }

    private var previewContent: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color(.secondarySystemFill))
            if video, let previewPlayer {
                VideoPlayer(player: previewPlayer)
            } else if let card = model.card {
                Image(uiImage: card)
                    .resizable()
                    .scaledToFit()
                    .accessibilityLabel(L10n.yourLyricsCard)
                    .accessibilityIdentifier("lyricsShare.card")
            } else if model.failed {
                Text(L10n.couldntDrawPicture)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding()
            } else {
                ProgressView()
            }
        }
    }
}
