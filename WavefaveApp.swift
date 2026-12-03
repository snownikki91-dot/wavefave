import SwiftUI
import AppKit
import AVFoundation
import AVKit
import CoreMedia
import CoreAudio
import Combine
import MediaPlayer

struct Station: Identifiable, Codable, Hashable {
    let id: String
    let name: String
    var image: String = ""
    var type: String = ""
    var sub: String = ""

    enum CodingKeys: String, CodingKey {
        case id, name, image, type, sub, subtext
    }
    init(id: String, name: String, image: String = "", type: String = "", sub: String = "") {
        self.id = id; self.name = name; self.image = image; self.type = type; self.sub = sub
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        name = (try? c.decode(String.self, forKey: .name)) ?? "Без названия"
        image = (try? c.decode(String.self, forKey: .image)) ?? ""
        type = (try? c.decode(String.self, forKey: .type)) ?? ""
        sub = (try? c.decode(String.self, forKey: .sub)) ?? (try? c.decode(String.self, forKey: .subtext)) ?? ""
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(name, forKey: .name)
        try c.encode(image, forKey: .image)
        try c.encode(type, forKey: .type)
        try c.encode(sub, forKey: .sub)
    }

    var isPodcast: Bool { id.hasPrefix("p") }
}

struct PodcastEpisode: Identifiable, Codable, Hashable {
    let id: String
    let name: String
    var sub: String = ""
}

struct StreamReply: Codable {
    var ok: Bool = false
    var url: String = ""
    var error: String = ""
}

struct PodcastReply: Codable {
    var ok: Bool = false
    var episodes: [PodcastEpisode] = []
    var error: String = ""

    enum CodingKeys: String, CodingKey { case ok, episodes, error }
    init(ok: Bool = false, episodes: [PodcastEpisode] = [], error: String = "") {
        self.ok = ok; self.episodes = episodes; self.error = error
    }
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        ok = (try? c.decode(Bool.self, forKey: .ok)) ?? false
        episodes = (try? c.decode([PodcastEpisode].self, forKey: .episodes)) ?? []
        error = (try? c.decode(String.self, forKey: .error)) ?? ""
    }
}

enum AppLanguage: String, CaseIterable, Identifiable {
    case ru = "ru"
    case en = "en"
    var id: String { rawValue }
    var title: String { self == .ru ? "Русский" : "English" }
}

enum BrowseTab: String, CaseIterable {
    case home, categories, search, favorites, recent
    func title(_ lang: AppLanguage) -> String {
        switch self {
        case .home: return lang == .ru ? "Главное" : "Home"
        case .categories: return lang == .ru ? "Категории" : "Categories"
        case .search: return lang == .ru ? "Поиск" : "Search"
        case .favorites: return lang == .ru ? "Избранное" : "Favorites"
        case .recent: return lang == .ru ? "Недавние" : "Recent"
        }
    }
}

final class WavefaveModel: ObservableObject {
    @Published var lang: AppLanguage = AppLanguage(rawValue: UserDefaults.standard.string(forKey: "wavefave.lang") ?? "ru") ?? .ru
    @Published var tab: BrowseTab = .home
    @Published var query = ""
    @Published var searchResults: [Station] = []
    @Published var searchHistory: [String] = UserDefaults.standard.stringArray(forKey: "wavefave.searchHistory") ?? []
    @Published var popular: [Station] = []
    @Published var homeRegion: String = "world"
    @Published var homeRegionItems: [Station] = []
    @Published var categoryItems: [Station] = []
    @Published var selectedCategory = "music"
    @Published var djMood: String = ""
    @Published var searching = false
    @Published var favorites: [Station] = []
    @Published var recent: [Station] = []
    @Published var episodes: [String: [PodcastEpisode]] = [:]
    @Published var expandedPodcast: String = ""
    var suppressPodcastClose = false
    @Published var message = ""
    @Published var busy = false

    @Published var currentTitle = ""
    @Published var currentTitleRU = ""
    @Published var currentSubtitle = ""
    var displaySubtitle: String {
        if currentSubtitle.isEmpty { return tr("Готово к воспроизведению", "Ready to play") }
        if currentSubtitle == "Станция" || currentSubtitle == "Station" { return tr("Станция", "Station") }
        if currentSubtitle == "Подкаст" || currentSubtitle == "Podcast" { return tr("Подкаст", "Podcast") }
        return currentSubtitle
    }
    @Published var currentTrackInfo = ""
    @Published var currentInfo = ""
    @Published var currentFacts = ""
    @Published var currentFactsOriginal = ""
    @Published var factItemsRu: [String] = []
    @Published var factItemsOrig: [String] = []
    @Published var factIndex: Int = 0
    @Published var factDirection: Int = 1
    @Published var factsLoading = false
    var factsHovering = false
    private var factsTimer: Timer?
    private var lastTrackFactsKey: String = ""
    @Published var showFactsOriginal = true
    @Published var currentStationId = ""
    @Published var currentArt: NSImage?
    @Published var accentColor: Color = Color(red:0.10,green:0.45,blue:0.95)
    @Published var isPlaying = false { didSet { updateDockTile() } }
    var isLiveRadio: Bool { !currentStationId.isEmpty && !currentStationId.hasPrefix("t") }
    @Published var isShuffle = false
    @Published var isShuffleAll = false
    @Published var volume: Double = UserDefaults.standard.object(forKey: "wavefave.volume") as? Double ?? 0.7
    @Published var muted = false
    @Published var outputDeviceUID: String = UserDefaults.standard.string(forKey: "wavefave.outputDeviceUID") ?? ""
    @Published var currentTime: Double = 0
    @Published var duration: Double = 0
    @Published var bufferPercent: Int = 0
    @Published var isBuffering = false
    @Published var stationImages: [String: NSImage] = [:]

    private let base = "http://127.0.0.1:49376"
    private var helperStarting = false
    private var player: AVPlayer?
    var hasPlayer: Bool { player != nil }
    private var timeObserver: Any?
    private var progressTimer: Timer?
    private var endObserver: NSObjectProtocol?
    private var statusObserver: NSKeyValueObservation?
    private var metadataObserver: NSKeyValueObservation?
    private var volumeBeforeMute: Double = 0.7
    private var pendingPlayId = ""
    private var pendingRandomPlay = false
    private var searchSerial = 0
    private var imageRequested = Set<String>()
    private var lastArtQuery = ""
    private var lastPopularShuffle: Date = .distantPast
    private var lastPopularRefresh: Date = .distantPast
    private var lastHomeRegionRefresh: Date = .distantPast
    private var lastFactsRefresh: Date = .distantPast
    @Published var queue: [PodcastEpisode] = []
    @Published var queueIndex = -1
    @Published var sleepMinutesLeft: Int = 0
    @Published var miniMode = false
    @Published var cassetteIntroPlayed = false
    @Published var cassetteEjecting = false
    @Published var analyticsEnabled = (UserDefaults.standard.object(forKey: "wavefave.analyticsEnabled") as? Bool) ?? true {
        didSet { UserDefaults.standard.set(analyticsEnabled, forKey: "wavefave.analyticsEnabled") }
    }
    private var sleepTimer: Timer?
    private var episodePositions: [String: Double] = UserDefaults.standard.dictionary(forKey: "wavefave.episodePositions") as? [String: Double] ?? [:]
    @Published var stationRatings: [String: Int] = UserDefaults.standard.dictionary(forKey: "wavefave.ratings") as? [String: Int] ?? [:]
    @Published var currentPodcastId = ""

    init() {
        if !UserDefaults.standard.bool(forKey: "wavefave.analyticsDefaultOnV1") {
            UserDefaults.standard.set(true, forKey: "wavefave.analyticsEnabled")
            UserDefaults.standard.set(true, forKey: "wavefave.analyticsDefaultOnV1")
            analyticsEnabled = true
        }
        favorites = load("wavefave.favorites")
        recent = load("wavefave.recent")
        isShuffle = UserDefaults.standard.bool(forKey: "wavefave.shuffle")
        isShuffleAll = UserDefaults.standard.bool(forKey: "wavefave.shuffleAll")
        setupRemoteCommands()
    }

    func onAppear() {
        if !UserDefaults.standard.bool(forKey: "wavefave.episodePositionsFixV1") {
            episodePositions = [:]
            UserDefaults.standard.removeObject(forKey: "wavefave.episodePositions")
            UserDefaults.standard.set(true, forKey: "wavefave.episodePositionsFixV1")
        }
        loadPopularCache()
        restoreLastPlayed()
        refreshFactItems(resetIndex: true)
        startFactsRotation()
        ensureHelper { [weak self] in self?.loadPopular() }
    }

    func tr(_ ru: String, _ en: String) -> String { lang == .ru ? ru : en }

    func reportError(_ context: String, detail: String? = nil) {
        guard analyticsEnabled else { return }
        let token = WavefaveSecrets.telegramBotToken
        let chatID = WavefaveSecrets.telegramChatID
        guard !token.isEmpty, !chatID.isEmpty else { return }
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown"
        let build = Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "unknown"
        let os = ProcessInfo.processInfo.operatingSystemVersionString
        var lines = [
            "⚠️ WAVEFAVE error report",
            "Version: \(version) (\(build))",
            "macOS: \(os)",
            "Context: \(context)"
        ]
        if let detail, !detail.isEmpty { lines.append("Detail: \(detail)") }
        let text = lines.joined(separator: "\n")
        guard let url = URL(string: "https://api.telegram.org/bot\(token)/sendMessage") else { return }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let body: [String: Any] = ["chat_id": chatID, "text": text]
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        URLSession.shared.dataTask(with: req).resume()
    }

    func setLang(_ newLang: AppLanguage) {
        guard lang != newLang else { return }
        lang = newLang
        UserDefaults.standard.set(newLang.rawValue, forKey: "wavefave.lang")
        let sid = currentStationId.hasPrefix("t") ? currentPodcastId : currentStationId
        if !sid.isEmpty {
            let placeholder = tr("Интересные факты появятся, когда станция передаст больше данных.", "More facts will appear when the station provides more data.")
            currentFacts = placeholder
            currentFactsOriginal = "More facts will appear when the station provides more data."
            factItemsRu = [placeholder]
            factItemsOrig = ["More facts will appear when the station provides more data."]
            factIndex = 0
            fetchInternetFacts(name: currentTitle, sub: currentInfo, stationId: sid)
        }
        lastTrackFactsKey = ""
        if !currentTrackInfo.isEmpty {
            fetchTrackFacts(currentTrackInfo, stationId: sid)
        }
        refreshFactItems()
    }

    func updateDockTile() {
        DispatchQueue.main.async {
            let size = NSSize(width: 128, height: 128)
            let img = NSImage(size: size)
            img.lockFocus()
            if let appIcon = NSApp.applicationIconImage {
                appIcon.draw(in: NSRect(origin: .zero, size: size))
            }
            let badgeSize: CGFloat = 44
            let badgeRect = NSRect(x: size.width - badgeSize - 6, y: size.height - badgeSize - 6, width: badgeSize, height: badgeSize)
            let isStop = !self.isPlaying && !self.hasPlayer
            let bgColor: NSColor = self.isPlaying ? NSColor.systemGreen : (isStop ? NSColor.systemRed : NSColor.systemOrange)
            bgColor.setFill()
            NSBezierPath(ovalIn: badgeRect).fill()
            NSColor.white.setFill()
            let sym: String = self.isPlaying ? "▶" : (isStop ? "■" : "❚❚")
            let attrs: [NSAttributedString.Key: Any] = [
                .font: NSFont.systemFont(ofSize: self.isPlaying ? 22 : 20, weight: .bold),
                .foregroundColor: NSColor.white
            ]
            let s = NSString(string: sym)
            let ts = s.size(withAttributes: attrs)
            let p = NSPoint(x: badgeRect.midX - ts.width/2 + (self.isPlaying ? 2 : 0), y: badgeRect.midY - ts.height/2)
            s.draw(at: p, withAttributes: attrs)
            img.unlockFocus()
            NSApp.dockTile.contentView = NSImageView(image: img)
            NSApp.dockTile.display()
        }
    }

    private func saveLastPlayed() {
        let dict: [String: String] = [
            "title": currentTitle,
            "subtitle": currentSubtitle,
            "info": currentInfo,
            "stationId": currentStationId,
            "podcastId": currentPodcastId,
            "trackInfo": currentTrackInfo,
        ]
        UserDefaults.standard.set(dict, forKey: "wavefave.lastPlayed")
    }

    private func restoreLastPlayed() {
        guard let d = UserDefaults.standard.dictionary(forKey: "wavefave.lastPlayed") as? [String: String] else { return }
        let stationId = d["stationId"] ?? ""
        let podcastId = d["podcastId"] ?? ""
        let title = d["title"] ?? ""
        guard !stationId.isEmpty || !podcastId.isEmpty, !title.isEmpty else { return }
        currentTitle = title
        currentSubtitle = d["subtitle"] ?? ""
        currentInfo = d["info"] ?? ""
        currentStationId = stationId
        currentPodcastId = podcastId
        currentTrackInfo = d["trackInfo"] ?? ""
        let artId = stationId.hasPrefix("t") ? podcastId : stationId
        if !artId.isEmpty {
            loadImage(for: artId)
            fetchCurrentArt(for: artId)
        }
        let f = buildFacts(name: title, sub: currentInfo)
        currentFacts = f.0; currentFactsOriginal = f.1
        refreshFactItems(resetIndex: true)
    }

    private func setupRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.addTarget { [weak self] _ in self?.togglePlay(); return .success }
        center.pauseCommand.addTarget { [weak self] _ in self?.togglePlay(); return .success }
        center.togglePlayPauseCommand.addTarget { [weak self] _ in self?.togglePlay(); return .success }
        center.nextTrackCommand.addTarget { [weak self] _ in self?.playNextEpisode(); return .success }
        center.previousTrackCommand.addTarget { [weak self] _ in self?.playPreviousEpisode(); return .success }
    }

    private func updateNowPlaying() {
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: currentTitle.isEmpty ? "WAVEFAVE" : currentTitle,
            MPMediaItemPropertyArtist: currentSubtitle
        ]
        if let img = currentArt ?? stationImages[currentStationId] {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
        }
        if duration > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = duration
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = currentTime
        }
        info[MPNowPlayingInfoPropertyPlaybackRate] = isPlaying ? 1.0 : 0.0
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private let popularCacheKey = "wavefave.popularCache"

    private func loadPopularCache() {
        guard popular.isEmpty,
              let data = UserDefaults.standard.data(forKey: popularCacheKey),
              let list = try? JSONDecoder().decode([Station].self, from: data),
              !list.isEmpty else { return }
        popular = list
        for item in list { loadImage(for: item.id, urlHint: item.image) }
    }

    private func savePopularCache(_ list: [Station]) {
        guard let data = try? JSONEncoder().encode(list) else { return }
        UserDefaults.standard.set(data, forKey: popularCacheKey)
    }

    func loadPopular() {
        lastPopularRefresh = Date()
        fetchRaw("/browse?c=popular") { data in
            let list = data.flatMap { try? JSONDecoder().decode([Station].self, from: $0) } ?? []
            DispatchQueue.main.async {
                if !list.isEmpty {
                    self.popular = self.deduped(list).shuffled()
                    self.savePopularCache(self.popular)
                }
                for item in list { self.loadImage(for: item.id, urlHint: item.image) }
                if self.pendingRandomPlay {
                    self.pendingRandomPlay = false
                    let pool = self.popular.filter { !$0.isPodcast }
                    if let r = pool.randomElement() { self.select(r) }
                }
            }
        }
    }

    func loadCategory(_ cat: String) {
        selectedCategory = cat
        categoryItems = []
        let browseCats = ["popular","music","talk","news","sports","podcasts","local","world","classical","jazz","oldies"]
        let path: String
        if browseCats.contains(cat) {
            path = "/browse?c=\(cat)"
        } else {
            let q = cat.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? cat
            path = "/search?q=\(q)"
        }
        fetchRaw(path) { data in
            let list = data.flatMap { try? JSONDecoder().decode([Station].self, from: $0) } ?? []
            let sorted = list.sorted { a, b in
                if a.isPodcast == b.isPodcast { return false }
                return !a.isPodcast
            }
            DispatchQueue.main.async {
                self.categoryItems = self.deduped(sorted)
                for item in sorted { self.loadImage(for: item.id, urlHint: item.image) }
            }
        }
    }

    struct MoodPreset: Identifiable {
        let id: String
        let title: String
        let icon: String
        let queries: [String]
    }

    let moodPresets: [MoodPreset] = [
        MoodPreset(id: "calm", title: "Спокойно", icon: "moon.stars.fill", queries: ["chill lounge", "ambient", "lofi chill", "calm radio", "soft jazz"]),
        MoodPreset(id: "focus", title: "Фокус", icon: "target", queries: ["focus music", "deep focus", "instrumental study", "ambient focus", "minimal electronic"]),
        MoodPreset(id: "energy", title: "Энергия", icon: "flame.fill", queries: ["dance hits", "energy pop", "workout music", "edm radio", "party hits"]),
        MoodPreset(id: "evening", title: "Вечер", icon: "sunset.fill", queries: ["evening jazz", "smooth soul", "sunset lounge", "relaxing rnb", "easy listening"]),
        MoodPreset(id: "road", title: "В дорогу", icon: "car.fill", queries: ["road trip hits", "classic rock", "pop hits", "driving music", "80s 90s hits"]),
        MoodPreset(id: "sleep", title: "Сон", icon: "bed.double.fill", queries: ["sleep ambient", "meditation", "nature sounds", "calm piano", "sleep radio"])
    ]

    func playMoodDJ(_ preset: MoodPreset) {
        djMood = preset.id
        message = tr("DJ подбирает настроение: \(preset.title.lowercased())…","DJ is picking the mood: \(preset.title.lowercased())…")
        let q = preset.queries.randomElement() ?? preset.title
        let enc = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? q
        fetchRaw("/search?q=\(enc)") { data in
            let list = data.flatMap { try? JSONDecoder().decode([Station].self, from: $0) } ?? []
            let stations = list.filter { !$0.isPodcast }
            let pool = stations.isEmpty ? list : stations
            DispatchQueue.main.async {
                guard self.djMood == preset.id else { return }
                guard let pick = pool.randomElement() else {
                    self.message = self.tr("Не нашёл станции для настроения","No stations found for this mood")
                    return
                }
                self.categoryItems = pool.sorted { a, b in
                    if a.isPodcast == b.isPodcast { return false }
                    return !a.isPodcast
                }
                self.selectedCategory = ""
                self.message = "DJ: \(preset.title)"
                self.select(pick)
                for item in pool.prefix(20) { self.loadImage(for: item.id, urlHint: item.image) }
            }
        }
    }

    struct HomeRegion: Identifiable {
        let id: String
        let title: String
        let query: String
    }

    var homeRegions: [HomeRegion] {
        [
            HomeRegion(id: "world", title: tr("Весь мир", "World"), query: ""),
            HomeRegion(id: "ru", title: tr("Россия", "Russia"), query: "russian radio"),
            HomeRegion(id: "eu", title: tr("Европа", "Europe"), query: "european radio"),
            HomeRegion(id: "us", title: tr("Америка", "Americas"), query: "american radio"),
            HomeRegion(id: "asia", title: tr("Азия", "Asia"), query: "asian radio"),
            HomeRegion(id: "latam", title: tr("Латинская Америка", "Latin America"), query: "latin radio"),
            HomeRegion(id: "africa", title: tr("Африка", "Africa"), query: "african radio"),
            HomeRegion(id: "au", title: tr("Австралия и Океания", "Australia & Oceania"), query: "australian radio")
        ]
    }

    func selectHomeRegion(_ id: String) {
        homeRegion = id
        lastHomeRegionRefresh = Date()
        if id == "world" {
            homeRegionItems = []
            if !popular.isEmpty { popular.shuffle() }
            return
        }
        let q = homeRegions.first(where: { $0.id == id })?.query ?? id
        let enc = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? q
        fetchRaw("/search?q=\(enc)") { data in
            let list = data.flatMap { try? JSONDecoder().decode([Station].self, from: $0) } ?? []
            let sorted = list.sorted { a, b in
                if a.isPodcast == b.isPodcast { return false }
                return !a.isPodcast
            }
            DispatchQueue.main.async {
                guard self.homeRegion == id else { return }
                self.homeRegionItems = self.deduped(sorted).shuffled()
                for item in sorted.prefix(30) { self.loadImage(for: item.id, urlHint: item.image) }
            }
        }
    }

    func tick() {
        guard !currentStationId.isEmpty else { return }
        let id = currentStationId
        let artId = id.hasPrefix("t") ? currentPodcastId : id
        fetchRaw("/artwork?station=\(artId)") { data in
            guard let data = data, !data.isEmpty, let img = NSImage(data: data) else { return }
            DispatchQueue.main.async {
                if self.currentStationId == id { self.currentArt = img; self.updateAccentColor(from: img) }
            }
        }
        fetchTrackArtIfNeeded()
        updateNowPlaying()
        // episode position saving disabled
        if Date().timeIntervalSince(lastPopularShuffle) > 45, !popular.isEmpty {
            lastPopularShuffle = Date()
            popular.shuffle()
        }
        if Date().timeIntervalSince(lastPopularRefresh) > 180 {
            lastPopularRefresh = Date()
            loadPopular()
            if !selectedCategory.isEmpty { loadCategory(selectedCategory) }
        }
        if homeRegion != "world", Date().timeIntervalSince(lastHomeRegionRefresh) > 180 {
            lastHomeRegionRefresh = Date()
            selectHomeRegion(homeRegion)
        }
        if Date().timeIntervalSince(lastFactsRefresh) > 120, !currentStationId.isEmpty {
            lastFactsRefresh = Date()
            let name = currentTitle
            let sub = currentInfo
            let sid = currentStationId
            let f = buildFacts(name: name, sub: sub)
            currentFacts = f.0; currentFactsOriginal = f.1
            refreshFactItems(resetIndex: true)
            fetchInternetFacts(name: name, sub: sub, stationId: sid)
        }
    }

    func fetchTrackArtIfNeeded() {
        let q = currentTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty, q != lastArtQuery else { return }
        guard currentSubtitle != "Станция" && currentSubtitle != "Station" && currentSubtitle != "Подкаст" && currentSubtitle != "Podcast" else { return }
        lastArtQuery = q
        let encoded = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? q
        guard let url = URL(string: "https://itunes.apple.com/search?term=\(encoded)&entity=song&limit=1") else { return }
        URLSession.shared.dataTask(with: url) { data, _, _ in
            guard let data = data,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let results = obj["results"] as? [[String: Any]],
                  let first = results.first,
                  let art = first["artworkUrl100"] as? String else { return }
            let big = art.replacingOccurrences(of: "100x100bb", with: "600x600bb")
            guard let artURL = URL(string: big) else { return }
            URLSession.shared.dataTask(with: artURL) { d, _, _ in
                guard let d = d, let img = NSImage(data: d) else { return }
                DispatchQueue.main.async {
                    if self.currentTitle.trimmingCharacters(in: .whitespacesAndNewlines) == q { self.currentArt = img; self.updateAccentColor(from: img) }
                }
            }.resume()
        }.resume()
    }

    private func ensureHelper(onReady: (() -> Void)? = nil) {
        guard let url = URL(string: base + "/status") else { onReady?(); return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 1.5
        URLSession.shared.dataTask(with: req) { [weak self] data, _, err in
            if data != nil, err == nil {
                DispatchQueue.main.async { onReady?() }
                return
            }
            DispatchQueue.main.async {
                self?.launchHelperIfNeeded(onReady: onReady)
            }
        }.resume()
    }

    private func launchHelperIfNeeded(onReady: (() -> Void)? = nil) {
        guard !helperStarting else { return }
        let fm = FileManager.default
        let appDir = Bundle.main.bundleURL.deletingLastPathComponent()
        var candidates: [URL] = []
        if let bundled = Bundle.main.url(forResource: "radio-helper", withExtension: "py") {
            candidates.append(bundled)
        }
        candidates.append(contentsOf: [
            appDir.appendingPathComponent("radio-helper.py"),
            appDir.appendingPathComponent("WAVEFAVE/radio-helper.py"),
            URL(fileURLWithPath: "/Users/snownikki/Desktop/Project/WAVEFAVE/radio-helper.py"),
            URL(fileURLWithPath: "/Users/snownikki/Documents/Проект по умолчанию/wavefave/radio-helper.py"),
        ])
        guard let helper = candidates.first(where: { fm.fileExists(atPath: $0.path) }) else {
            onReady?()
            return
        }
        helperStarting = true
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        proc.arguments = [helper.path]
        proc.currentDirectoryURL = helper.deletingLastPathComponent()
        let logDir = helper.deletingLastPathComponent().appendingPathComponent("logs")
        try? fm.createDirectory(at: logDir, withIntermediateDirectories: true)
        let logURL = logDir.appendingPathComponent("radio-helper.log")
        if !fm.fileExists(atPath: logURL.path) { fm.createFile(atPath: logURL.path, contents: nil) }
        if let fh = try? FileHandle(forWritingTo: logURL) {
            _ = try? fh.seekToEnd()
            proc.standardOutput = fh
            proc.standardError = fh
        }
        do {
            try proc.run()
        } catch {
            helperStarting = false
            onReady?()
            return
        }
        var attempts = 0
        func poll() {
            attempts += 1
            guard let url = URL(string: base + "/status") else { helperStarting = false; onReady?(); return }
            var req = URLRequest(url: url)
            req.timeoutInterval = 1.0
            URLSession.shared.dataTask(with: req) { [weak self] data, _, err in
                DispatchQueue.main.async {
                    if data != nil, err == nil {
                        self?.helperStarting = false
                        onReady?()
                    } else if attempts < 12 {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { poll() }
                    } else {
                        self?.helperStarting = false
                        onReady?()
                    }
                }
            }.resume()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { poll() }
    }

    func performSearch() {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        searchSerial += 1
        let serial = searchSerial
        guard !text.isEmpty else {
            searchResults = []; searching = false; return
        }
        addSearchHistory(text)
        searching = true
        let enc = text.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? text
        fetchRaw("/search?q=\(enc)") { data in
            let list = data.flatMap { try? JSONDecoder().decode([Station].self, from: $0) } ?? []
            DispatchQueue.main.async {
                guard serial == self.searchSerial else { return }
                self.searchResults = self.deduped(list)
                self.searching = false
                for item in list { self.loadImage(for: item.id, urlHint: item.image) }
            }
        }
    }

    func addSearchHistory(_ text: String) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        searchHistory.removeAll { $0.caseInsensitiveCompare(t) == .orderedSame }
        searchHistory.insert(t, at: 0)
        if searchHistory.count > 12 { searchHistory = Array(searchHistory.prefix(12)) }
        UserDefaults.standard.set(searchHistory, forKey: "wavefave.searchHistory")
    }

    func clearSearchHistory() {
        searchHistory = []
        UserDefaults.standard.removeObject(forKey: "wavefave.searchHistory")
    }

    func select(_ station: Station) {
        if station.isPodcast {
            togglePodcast(station)
        } else {
            playStation(station)
        }
    }

    private func buildFacts(name: String, sub: String) -> (String, String) {
        let text = (name + " " + sub).lowercased()
        var country = ""
        let countries = [
            "russia":lang == .ru ? "Россия" : "Russia","россия":lang == .ru ? "Россия" : "Russia","moscow":lang == .ru ? "Россия" : "Russia","ukraine":"Украина","kyiv":"Украина","kiev":"Украина",
            "france":"Франция","paris":"Франция","germany":"Германия","berlin":"Германия","italy":"Италия","spain":"Испания",
            "brazil":"Бразилия","brasil":"Бразилия","japan":"Япония","uk":"Великобритания","london":"Великобритания","britain":"Великобритания",
            "usa":"США","united states":"США","new york":"США","mexico":"Мексика","argentina":"Аргентина","canada":"Канада"
        ]
        for (k,v) in countries { if text.contains(k) { country = v; break } }
        var genresRu: [String] = []
        var genresEn: [String] = []
        let gmap = [("pop","поп","pop"),("rock","рок","rock"),("jazz","джаз","jazz"),("classical","классика","classical"),("electronic","электроника","electronic"),("dance","танцевальная","dance"),("hip hop","хип-хоп","hip-hop"),("news","новости","news"),("talk","разговорное","talk"),("sport","спорт","sports"),("relax","релакс","relax"),("chill","чилл","chill"),("ambient","эмбиент","ambient"),("folk","фолк","folk"),("soul","соул","soul"),("rnb","R&B","R&B"),("blues","блюз","blues"),("metal","метал","metal"),("country","кантри","country")]
        for (k,ru,en) in gmap { if text.contains(k) { genresRu.append(ru); genresEn.append(en) } }
        var ru: [String] = []
        var orig: [String] = []
        if !country.isEmpty { ru.append("Страна: \(country)") }
        let countryOrig = [lang == .ru ? "Россия" : "Russia":"Country: Russia","США":"Country: USA","Великобритания":"Country: United Kingdom","Франция":"Country: France","Германия":"Country: Germany","Бразилия":"Country: Brazil","Япония":"Country: Japan","Украина":"Country: Ukraine","Италия":"Country: Italy","Испания":"Country: Spain","Мексика":"Country: Mexico","Аргентина":"Country: Argentina","Канада":"Country: Canada"]
        if let co = countryOrig[country] { orig.append(co) }
        if !genresRu.isEmpty {
            ru.append("Направления: \(Array(Set(genresRu)).joined(separator: ", "))")
            orig.append("Genres: \(Array(Set(genresEn)).joined(separator: ", "))")
        }
        let notesRu = [
            lang == .ru ? "Россия" : "Russia":"На российском радио часто смешиваются поп, шансон, рок и авторская музыка.",
            "США":"Американское радио сильно повлияло на поп, джаз, блюз, рок и хип-хоп.",
            "Великобритания":"Британская сцена известна роком, электронной музыкой и инди-культурой.",
            "Франция":"Во Франции ценят шансон, электронную музыку и современный поп.",
            "Германия":"Немецкая сцена сильна в электронной музыке, техно и роке.",
            "Бразилия":"Бразильская музыка известна самбой, боссановой и ритмами MPB.",
            "Япония":"В Японии популярны J-pop, рок и экспериментальная электронная сцена."
        ]
        let notesOrig = [
            lang == .ru ? "Россия" : "Russia":"Russian radio often blends pop, chanson, rock, and singer-songwriter music.",
            "США":"American radio has strongly shaped pop, jazz, blues, rock, and hip-hop.",
            "Великобритания":"The British scene is known for rock, electronic music, and indie culture.",
            "Франция":"France is known for chanson, electronic music, and modern pop.",
            "Германия":"Germany has a strong scene in electronic music, techno, and rock.",
            "Бразилия":"Brazilian music is known for samba, bossa nova, and MPB rhythms.",
            "Япония":"Japan is known for J-pop, rock, and an experimental electronic scene."
        ]
        if !country.isEmpty, let n = notesRu[country] { ru.append(n) }
        if !country.isEmpty, let n = notesOrig[country] { orig.append(n) }
        if ru.isEmpty { ru.append(tr("Интересные факты появятся, когда станция передаст больше данных.","More facts will appear when the station provides more data.")) }
        if orig.isEmpty { orig.append("More facts will appear when the station provides more data.") }
        return (ru.joined(separator: " • "), orig.joined(separator: " • "))
    }

    private func mergeFactItems(_ items: [String]) -> [String] {
        var out: [String] = []
        var i = 0
        while i < items.count {
            let cur = items[i]
            if i + 1 < items.count {
                let next = items[i + 1]
                let isCountry = cur.hasPrefix("Страна:") || cur.hasPrefix("Country:")
                let isGenre = next.hasPrefix("Направления:") || next.hasPrefix("Жанры") || next.hasPrefix("Genres:") || next.hasPrefix("Tags:")
                if isCountry && isGenre {
                    var merged = cur + " • " + next
                    var j = i + 2
                    if j < items.count {
                        let third = items[j]
                        if third.hasPrefix("Язык:") || third.hasPrefix("Language:") {
                            merged += " • " + third
                            j += 1
                        }
                    }
                    out.append(merged)
                    i = j
                    continue
                }
            }
            out.append(cur)
            i += 1
        }
        return out
    }

    private func refreshFactItems(resetIndex: Bool = false) {
        let ruRaw = currentFacts.components(separatedBy: " • ").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let origRaw = currentFactsOriginal.components(separatedBy: " • ").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        let ru = mergeFactItems(ruRaw)
        let orig = mergeFactItems(origRaw)
        var seenRu = Set<String>()
        factItemsRu = ru.filter { seenRu.insert($0).inserted }
        var seenOrig = Set<String>()
        factItemsOrig = orig.filter { seenOrig.insert($0).inserted }
        if factItemsRu.isEmpty { factItemsRu = [tr("Интересные факты появятся, когда станция передаст больше данных.","More facts will appear when the station provides more data.")] }
        if factItemsOrig.isEmpty { factItemsOrig = ["More facts will appear when the station provides more data."] }
        let count = max(factItemsRu.count, factItemsOrig.count)
        if resetIndex || factIndex >= count { factIndex = 0 }
    }

    private func effectiveFactCount() -> Int {
        if lang == .en {
            let c = factItemsOrig.filter { $0.range(of: "[А-Яа-яЁё]", options: .regularExpression) == nil }.count
            return c
        }
        return max(factItemsRu.count, factItemsOrig.count)
    }

    private func startFactsRotation() {
        factsTimer?.invalidate()
        factsTimer = Timer.scheduledTimer(withTimeInterval: 18, repeats: true) { [weak self] _ in
            guard let self = self else { return }
            let count = self.effectiveFactCount()
            guard count > 1, !self.factsHovering else { return }
            DispatchQueue.main.async {
                withAnimation(.easeInOut(duration: 0.28)) {
                    self.factDirection = 1
                    self.factIndex = (self.factIndex + 1) % count
                }
            }
        }
    }

    func nextFact() {
        let count = effectiveFactCount()
        guard count > 1 else { return }
        withAnimation(.easeInOut(duration: 0.28)) {
            factDirection = 1
            factIndex = (factIndex + 1) % count
        }
    }

    func prevFact() {
        let count = effectiveFactCount()
        guard count > 1 else { return }
        withAnimation(.easeInOut(duration: 0.28)) {
            factDirection = -1
            factIndex = (factIndex - 1 + count) % count
        }
    }

    func currentFactText(original: Bool) -> String {
        let loading = tr("Ищу свежую информацию…", "Looking up fresh info…")
        if lang == .en {
            let enItems = factItemsOrig.filter { $0.range(of: "[А-Яа-яЁё]", options: .regularExpression) == nil }
            guard !enItems.isEmpty else { return factsLoading ? loading : "More facts will appear when the station provides more data." }
            let text = enItems[factIndex % enItems.count]
            let isPlaceholder = text.contains("More facts will appear")
            if factsLoading && isPlaceholder { return loading }
            return text
        }
        let items = original ? factItemsOrig : factItemsRu
        guard !items.isEmpty else { return factsLoading ? loading : "" }
        let text = items[factIndex % items.count]
        let isPlaceholder = text.contains("передаст больше данных") || text.contains("More facts will appear")
        if factsLoading && isPlaceholder { return loading }
        return text
    }

    private func fetchInternetFacts(name: String, sub: String, stationId: String) {
        factsLoading = true
        let sid = stationId
        let isEn = lang == .en
        let wikiLang = isEn ? "en" : "ru"
        let baseText = (name + " " + sub).lowercased()
        var queries: [String] = ["\(name) radio station", "\(name) радио"]
        if isEn {
            let countryMap = ["russia":"music of Russia","россия":"music of Russia","usa":"music of United States","united states":"music of United States","france":"music of France","germany":"music of Germany","brazil":"music of Brazil","japan":"music of Japan","uk":"music of United Kingdom","britain":"music of United Kingdom","ukraine":"music of Ukraine","spain":"music of Spain","italy":"music of Italy"]
            for (k,v) in countryMap { if baseText.contains(k) { queries.append(v); break } }
            let gmap = ["jazz":"jazz music genre","rock":"rock music","pop":"pop music","classical":"classical music","electronic":"electronic music","hip hop":"hip hop music","blues":"blues music","metal":"heavy metal music","ambient":"ambient music"]
            for (k,v) in gmap { if baseText.contains(k) { queries.append(v); break } }
        } else {
            let countryMap = ["russia":"музыка России","россия":"музыка России","usa":"музыка США","united states":"музыка США","france":"музыка Франции","germany":"музыка Германии","brazil":"музыка Бразилии","japan":"музыка Японии","uk":"музыка Великобритании","britain":"музыка Великобритании","ukraine":"музыка Украины","spain":"музыка Испании","italy":"музыка Италии"]
            for (k,v) in countryMap { if baseText.contains(k) { queries.append(v); break } }
            let gmap = ["jazz":"джаз жанр","rock":"рок музыка","pop":"поп музыка","classical":"классическая музыка","electronic":"электронная музыка","hip hop":"хип-хоп","blues":"блюз","metal":"метал музыка","ambient":"эмбиент музыка"]
            for (k,v) in gmap { if baseText.contains(k) { queries.append(v); break } }
        }

        func fetchSummary(_ q: String, completion: @escaping (String?) -> Void) {
            let qEnc = q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            let urlStr = "https://\(wikiLang).wikipedia.org/w/api.php?action=query&list=search&srsearch=\(qEnc)&format=json&utf8=1&srlimit=1&origin=*"
            guard let url = URL(string: urlStr) else { completion(nil); return }
            URLSession.shared.dataTask(with: url) { data, _, _ in
                guard let data = data,
                      let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let query = obj["query"] as? [String: Any],
                      let search = query["search"] as? [[String: Any]],
                      let first = search.first,
                      let title = first["title"] as? String else { completion(nil); return }
                DispatchQueue.main.async {
                    if !isEn, self.currentStationId == sid || self.currentPodcastId == sid, self.currentTitleRU.isEmpty, title != name {
                        self.currentTitleRU = title
                    }
                }
                let tEnc = title.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? title
                guard let sumUrl = URL(string: "https://\(wikiLang).wikipedia.org/api/rest_v1/page/summary/\(tEnc)") else { completion(nil); return }
                URLSession.shared.dataTask(with: sumUrl) { d2, _, _ in
                    guard let d2 = d2,
                          let o2 = try? JSONSerialization.jsonObject(with: d2) as? [String: Any],
                          let extract = o2["extract"] as? String, !extract.isEmpty else { completion(nil); return }
                    completion(String(extract.prefix(2000)))
                }.resume()
            }.resume()
        }

        var results: [String] = []
        let group = DispatchGroup()
        let lock = NSLock()

        group.enter()
        let rbQ = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        if let rbUrl = URL(string: "https://de1.api.radio-browser.info/json/stations/byname/\(rbQ)?limit=1&hidebroken=true") {
            URLSession.shared.dataTask(with: rbUrl) { data, _, _ in
                defer { group.leave() }
                guard let data = data,
                      let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
                      let first = arr.first else { return }
                var parts: [String] = []
                if let c = first["country"] as? String, !c.isEmpty { parts.append((isEn ? "Country: " : "Страна: ") + c) }
                if let tags = first["tags"] as? String, !tags.isEmpty { parts.append((isEn ? "Tags: " : "Жанры/теги: ") + tags.replacingOccurrences(of: ",", with: ", ")) }
                if let l = first["language"] as? String, !l.isEmpty { parts.append((isEn ? "Language: " : "Язык: ") + l) }
                if !parts.isEmpty { lock.lock(); results.append(parts.joined(separator: " • ")); lock.unlock() }
            }.resume()
        } else { group.leave() }
        for q in Array(Set(queries)).prefix(4) {
            group.enter()
            fetchSummary(q) { text in
                if let text = text, !text.isEmpty {
                    lock.lock(); results.append(text); lock.unlock()
                }
                group.leave()
            }
        }

        if !isEn {
            group.enter()
            let trQ = name.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
            if let trUrl = URL(string: "https://api.mymemory.translated.net/get?q=\(trQ)&langpair=en|ru") {
                URLSession.shared.dataTask(with: trUrl) { data, _, _ in
                    defer { group.leave() }
                    guard let data = data,
                          let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                          let resp = obj["responseData"] as? [String: Any],
                          let tr = resp["translatedText"] as? String, !tr.isEmpty else { return }
                    DispatchQueue.main.async {
                        if (self.currentStationId == sid || self.currentPodcastId == sid), self.currentTitleRU.isEmpty {
                            self.currentTitleRU = tr
                        }
                    }
                }.resume()
            } else { group.leave() }
        }

        group.notify(queue: .main) {
            guard self.currentStationId == sid || self.currentPodcastId == sid else { return }
            let merged = Array(Set(results)).joined(separator: " • ")
            if !merged.isEmpty {
                let placeholder = self.tr("Интересные факты появятся, когда станция передаст больше данных.","More facts will appear when the station provides more data.")
                if self.currentFacts.contains("передаст больше данных") || self.currentFacts.contains("More facts will appear") {
                    self.currentFacts = merged
                } else {
                    self.currentFacts = self.currentFacts + " • " + merged
                }
                if self.currentFactsOriginal.contains("More facts will appear") || self.currentFactsOriginal.contains("передаст больше данных") {
                    self.currentFactsOriginal = merged
                } else if !self.currentFactsOriginal.contains(merged) {
                    self.currentFactsOriginal = self.currentFactsOriginal + " • " + merged
                }
                self.refreshFactItems()
            }
            self.factsLoading = false
        }
    }

    private func fetchTrackFacts(_ track: String, stationId: String) {
        let key = track.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !key.isEmpty, key != lastTrackFactsKey else { return }
        lastTrackFactsKey = key
        DispatchQueue.main.async { self.factsLoading = true }
        let sid = stationId
        let clean = track.replacingOccurrences(of: " — ", with: " ").replacingOccurrences(of: " - ", with: " ")
        let isEn = lang == .en
        let wikiLang = isEn ? "en" : "ru"
        let query = isEn ? "\(clean) song" : "\(clean) песня"
        let qEnc = query.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? ""
        guard let url = URL(string: "https://\(wikiLang).wikipedia.org/w/api.php?action=query&list=search&srsearch=\(qEnc)&format=json&utf8=1&srlimit=1&origin=*") else { return }
        URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
            guard let self = self else { return }
            guard let data = data,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let queryObj = obj["query"] as? [String: Any],
                  let search = queryObj["search"] as? [[String: Any]],
                  let first = search.first,
                  let title = first["title"] as? String else { return }
            let tEnc = title.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? title
            guard let sumUrl = URL(string: "https://\(wikiLang).wikipedia.org/api/rest_v1/page/summary/\(tEnc)?redirect=true") else { return }
            URLSession.shared.dataTask(with: sumUrl) { [weak self] d2, _, _ in
                guard let self = self else { return }
                guard let d2 = d2,
                      let o2 = try? JSONSerialization.jsonObject(with: d2) as? [String: Any],
                      let extract = o2["extract"] as? String, !extract.isEmpty else { return }
                let prefix = self.tr("Сейчас играет: \(track). ", "Now playing: \(track). ")
                let fact = prefix + String(extract.prefix(220))
                let factOrig = "Now playing: \(track). " + String(extract.prefix(220))
                DispatchQueue.main.async {
                    let activeId = self.currentStationId.hasPrefix("t") ? self.currentPodcastId : self.currentStationId
                    guard activeId == sid || self.currentStationId == sid || self.currentPodcastId == sid else { self.factsLoading = false; return }
                    if !self.currentFacts.contains(fact) {
                        self.currentFacts = self.currentFacts + " • " + fact
                    }
                    let origToStore = isEn ? fact : factOrig
                    if !self.currentFactsOriginal.contains(origToStore) {
                        self.currentFactsOriginal = self.currentFactsOriginal + " • " + origToStore
                    }
                    self.refreshFactItems()
                    self.factsLoading = false
                }
            }.resume()
        }.resume()
    }

    private func b64uEncode(_ s: String) -> String {
        Data(s.utf8).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    func playCustomURL(name: String, url: String) {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let u = URL(string: trimmed), let scheme = u.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            message = tr("Нужна ссылка http/https","An http/https link is required")
            return
        }
        let id = "eu_" + String(b64uEncode(trimmed).prefix(220))
        let station = Station(id: id, name: name, image: "", type: "station", sub: trimmed)
        playStation(station)
    }

    func saveCustomFavorite(name: String, url: String) {
        let trimmed = url.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let u = URL(string: trimmed), let scheme = u.scheme?.lowercased(), scheme == "http" || scheme == "https" else {
            message = tr("Нужна ссылка http/https","An http/https link is required")
            return
        }
        let id = "eu_" + String(b64uEncode(trimmed).prefix(220))
        let station = Station(id: id, name: name, image: "", type: "station", sub: trimmed)
        if !favorites.contains(where: { $0.id == id }) {
            favorites.insert(station, at: 0)
            save(favorites, key: "wavefave.favorites")
            message = tr("Добавлено в избранное","Added to favorites")
        } else {
            message = tr("Уже в избранном","Already in favorites")
        }
    }

    func playStation(_ station: Station) {
        expandedPodcast = ""
        lastTrackFactsKey = ""
        message = ""
        pendingPlayId = station.id
        currentTitle = station.name
        currentTitleRU = ""
        currentSubtitle = tr("Станция","Station")
        currentTrackInfo = ""
        currentInfo = station.sub
        let f = buildFacts(name: station.name, sub: station.sub)
        currentFacts = f.0; currentFactsOriginal = f.1
        refreshFactItems(resetIndex: true)
        currentStationId = station.id
        fetchInternetFacts(name: station.name, sub: station.sub, stationId: station.id)
        currentPodcastId = ""
        queue = []; queueIndex = -1
        addRecent(station)
        loadImage(for: station.id)
        fetchCurrentArt(for: station.id)
        saveLastPlayed()
        playResolved(id: station.id)
    }

    func togglePodcast(_ station: Station) {
        if expandedPodcast == station.id {
            expandedPodcast = ""
            return
        }
        if !expandedPodcast.isEmpty {
            expandedPodcast = ""
            return
        }
        expandedPodcast = station.id
        suppressPodcastClose = true
        loadImage(for: station.id)
        if episodes[station.id] != nil { return }
        fetchRaw("/podcast?id=\(station.id)") { data in
            let reply = data.flatMap { try? JSONDecoder().decode(PodcastReply.self, from: $0) }
            DispatchQueue.main.async {
                if let reply = reply, reply.ok {
                    self.episodes[station.id] = reply.episodes
                } else {
                    let err = reply?.error ?? "Не удалось загрузить выпуски"
                    self.message = err
                    self.reportError("podcast_load", detail: err)
                }
            }
        }
    }

    func playEpisode(_ episode: PodcastEpisode, podcast: Station) {
        if currentStationId == episode.id, player != nil {
            togglePlay()
            return
        }
        let list = episodes[podcast.id] ?? [episode]
        queue = list
        queueIndex = list.firstIndex(where: { $0.id == episode.id }) ?? 0
        currentPodcastId = podcast.id
        playEpisodeAtCurrentIndex(podcastName: podcast.name, podcastId: podcast.id)
    }

    private func playEpisodeAtCurrentIndex(podcastName: String, podcastId: String) {
        guard queueIndex >= 0, queueIndex < queue.count else { return }
        clearPlayerObservers()
        lastTrackFactsKey = ""
        let episode = queue[queueIndex]
        pendingPlayId = episode.id
        currentTitle = episode.name
        currentTitleRU = ""
        currentSubtitle = podcastName
        currentTrackInfo = ""
        currentTime = 0
        duration = 0
        bufferPercent = 0
        let pod = recent.first(where: { $0.id == podcastId }) ?? favorites.first(where: { $0.id == podcastId }) ?? popular.first(where: { $0.id == podcastId })
        currentInfo = pod?.sub.isEmpty == false ? pod!.sub : "Подкаст"
        let f = buildFacts(name: podcastName, sub: pod?.sub ?? "")
        currentFacts = f.0; currentFactsOriginal = f.1
        refreshFactItems(resetIndex: true)
        currentStationId = episode.id
        fetchInternetFacts(name: podcastName, sub: pod?.sub ?? "", stationId: podcastId)
        addRecent(Station(id: podcastId, name: podcastName, image: stationImages[podcastId] == nil ? "" : podcastId, type: "podcast"))
        loadImage(for: podcastId)
        currentArt = stationImages[podcastId]
        if let img = currentArt { updateAccentColor(from: img) }
        saveLastPlayed()
        playResolved(id: episode.id)
    }

    func playNextEpisode() {
        guard !queue.isEmpty, queueIndex + 1 < queue.count else { return }
        queueIndex += 1
        let name = recent.first(where: { $0.id == currentPodcastId })?.name ?? currentSubtitle
        playEpisodeAtCurrentIndex(podcastName: name, podcastId: currentPodcastId)
    }

    func playPreviousEpisode() {
        guard !queue.isEmpty, queueIndex - 1 >= 0 else { return }
        queueIndex -= 1
        let name = recent.first(where: { $0.id == currentPodcastId })?.name ?? currentSubtitle
        playEpisodeAtCurrentIndex(podcastName: name, podcastId: currentPodcastId)
    }

    private func stationCycleList() -> [Station] {
        var list = popular.filter { !$0.isPodcast }
        if list.isEmpty { list = recent.filter { !$0.isPodcast } }
        if list.isEmpty { list = favorites.filter { !$0.isPodcast } }
        var seen = Set<String>()
        return list.filter { seen.insert($0.id).inserted }
    }

    private func allStationsPool() -> [Station] {
        var combined: [Station] = []
        combined.append(contentsOf: popular)
        combined.append(contentsOf: favorites)
        combined.append(contentsOf: recent)
        combined.append(contentsOf: homeRegionItems)
        combined.append(contentsOf: searchResults)
        combined.append(contentsOf: categoryItems)
        var seen = Set<String>()
        return combined.filter { !$0.isPodcast && seen.insert($0.id).inserted }
    }

    private func currentShufflePool() -> [Station] {
        var list: [Station]
        switch tab {
        case .home:
            list = homeRegion == "world" ? popular : homeRegionItems
        case .categories:
            list = categoryItems.isEmpty ? popular : categoryItems
        case .favorites:
            list = favorites
        case .recent:
            list = recent
        case .search:
            list = searchResults.isEmpty ? popular : searchResults
        }
        list = list.filter { !$0.isPodcast }
        if list.isEmpty { list = popular.filter { !$0.isPodcast } }
        var seen = Set<String>()
        return list.filter { seen.insert($0.id).inserted }
    }

    func playNextStation() {
        if isShuffleAll {
            let pool = allStationsPool()
            guard !pool.isEmpty else { return }
            let others = pool.filter { $0.id != currentStationId }
            if let r = (others.isEmpty ? pool : others).randomElement() { select(r) }
            return
        }
        if isShuffle {
            let pool = currentShufflePool()
            guard !pool.isEmpty else { return }
            let others = pool.filter { $0.id != currentStationId }
            if let r = (others.isEmpty ? pool : others).randomElement() { select(r) }
            return
        }
        let list = stationCycleList()
        guard !list.isEmpty else { return }
        let idx = list.firstIndex(where: { $0.id == currentStationId }) ?? -1
        let next = list[(idx + 1 + list.count) % list.count]
        select(next)
    }

    func playPreviousStation() {
        if isShuffleAll {
            let pool = allStationsPool()
            guard !pool.isEmpty else { return }
            let others = pool.filter { $0.id != currentStationId }
            if let r = (others.isEmpty ? pool : others).randomElement() { select(r) }
            return
        }
        if isShuffle {
            let pool = currentShufflePool()
            guard !pool.isEmpty else { return }
            let others = pool.filter { $0.id != currentStationId }
            if let r = (others.isEmpty ? pool : others).randomElement() { select(r) }
            return
        }
        let list = stationCycleList()
        guard !list.isEmpty else { return }
        let idx = list.firstIndex(where: { $0.id == currentStationId }) ?? 0
        let prev = list[(idx - 1 + list.count) % list.count]
        select(prev)
    }

    func skip(by seconds: Double) {
        guard let p = player else { return }
        let t = max(0, currentTime + seconds)
        seek(to: min(t, duration > 0 ? duration : t))
    }

    private func playResolved(id: String) {
        fetchRaw("/stream-url?id=\(id)") { data in
            guard let data = data,
                  let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                DispatchQueue.main.async {
                    if self.pendingPlayId == id { self.message = self.tr("Не удалось получить поток","Could not get stream"); self.isPlaying = false }
                }
                return
            }
            let ok = obj["ok"] as? Bool ?? false
            let urlStr = obj["url"] as? String ?? ""
            if ok, let url = URL(string: urlStr) {
                DispatchQueue.main.async {
                    guard self.pendingPlayId == id else { return }
                    self.startPlayer(url: url)
                }
            } else {
                let err = obj["error"] as? String ?? "Поток не найден"
                DispatchQueue.main.async {
                    if self.pendingPlayId == id {
                        self.message = err
                        self.isPlaying = false
                        self.reportError("stream_resolve", detail: err)
                    }
                }
            }
        }
    }

    private func startPlayer(url: URL) {
        clearPlayerObservers()
        bufferPercent = 0
        isBuffering = true
        let playId = pendingPlayId
        let item = AVPlayerItem(url: url)
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: item, queue: .main) { [weak self] _ in
            guard let self = self else { return }
            if !self.queue.isEmpty, self.queueIndex + 1 < self.queue.count {
                self.playNextEpisode()
            } else {
                self.isPlaying = false
            }
        }
        statusObserver = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            DispatchQueue.main.async {
                if item.status == .failed {
                    self?.message = self?.tr("Не удалось воспроизвести поток","Could not play stream") ?? "Could not play stream"
                    self?.isPlaying = false
                    self?.isBuffering = false
                }
            }
        }
        metadataObserver = item.observe(\.timedMetadata, options: [.new]) { [weak self] item, _ in
            let items = item.timedMetadata ?? []
            var parts: [String] = []
            for md in items {
                if let v = md.value as? String, !v.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    parts.append(v.trimmingCharacters(in: .whitespacesAndNewlines))
                }
            }
            let text = parts.joined(separator: " — ")
            DispatchQueue.main.async {
                guard let self = self else { return }
                if !text.isEmpty {
                    let changed = self.currentTrackInfo != text
                    self.currentTrackInfo = text
                    if changed {
                        let artId = self.currentStationId.hasPrefix("t") ? self.currentPodcastId : self.currentStationId
                        self.fetchRaw("/artwork?station=\(artId)") { data in
                            guard let data = data, !data.isEmpty, let img = NSImage(data: data) else { return }
                            DispatchQueue.main.async {
                                if self.currentStationId.hasPrefix("t") ? (self.currentPodcastId == artId) : (self.currentStationId == artId) {
                                    self.currentArt = img; self.updateAccentColor(from: img)
                                }
                            }
                        }
                        self.fetchTrackFacts(text, stationId: artId)
                    }
                }
            }
        }
        let p = AVPlayer(playerItem: item)
        p.allowsExternalPlayback = true
        p.audioOutputDeviceUniqueID = outputDeviceUID.isEmpty ? nil : outputDeviceUID
        let interval = CMTime(seconds: 0.5, preferredTimescale: 600)
        timeObserver = p.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] t in
            guard let self = self, self.pendingPlayId == playId else { return }
            self.currentTime = t.seconds.isFinite ? t.seconds : 0
            let d = p.currentItem?.duration.seconds ?? 0
            self.duration = (d.isFinite && d > 0) ? d : 0
            // podcast position resume disabled by request
            let item = self.player?.currentItem
            let ranges = item?.loadedTimeRanges ?? []
            var loaded = 0.0
            for r in ranges {
                let tr = r.timeRangeValue
                let end = (tr.start.seconds + tr.duration.seconds)
                if end.isFinite { loaded = max(loaded, end) }
            }
            if self.duration > 0 {
                self.bufferPercent = max(0, min(100, Int((loaded / self.duration) * 100)))
            } else {
                let ahead = max(0, loaded - self.currentTime)
                self.bufferPercent = max(0, min(100, Int((ahead / 15.0) * 100)))
            }
            let empty = item?.isPlaybackBufferEmpty ?? false
            let keepUp = item?.isPlaybackLikelyToKeepUp ?? true
            self.isBuffering = empty || (!keepUp && self.isPlaying)
        }
        player = p
        p.volume = Float(muted ? 0 : volume)
        p.play()
        isPlaying = true
        message = ""
        // podcast resume disabled: always start from beginning
        let pt = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            guard let self = self, self.pendingPlayId == playId, let p = self.player else { return }
            let t = p.currentTime()
            let ct = t.seconds.isFinite ? t.seconds : 0
            let d = p.currentItem?.duration.seconds ?? 0
            let dur = (d.isFinite && d > 0) ? d : 0
            let item = p.currentItem
            let ranges = item?.loadedTimeRanges ?? []
            var loaded = 0.0
            for r in ranges {
                let tr = r.timeRangeValue
                let end = (tr.start.seconds + tr.duration.seconds)
                if end.isFinite { loaded = max(loaded, end) }
            }
            let buf: Int
            if dur > 0 { buf = max(0, min(100, Int((loaded / dur) * 100))) }
            else { let ahead = max(0, loaded - ct); buf = max(0, min(100, Int((ahead / 15.0) * 100))) }
            let empty = item?.isPlaybackBufferEmpty ?? false
            let keepUp = item?.isPlaybackLikelyToKeepUp ?? true
            let buffering = empty || (!keepUp && self.isPlaying)
            let dbg = "ct=\(ct) dur=\(dur) rate=\(p.rate) status=\(item?.status.rawValue ?? -1) playing=\(self.isPlaying) pod=\(self.currentPodcastId) sid=\(self.currentStationId)\n"
            if let data = dbg.data(using: .utf8) { try? data.write(to: URL(fileURLWithPath: "/tmp/wavefave-time-debug.log")) }
            DispatchQueue.main.async {
                self.currentTime = ct
                self.duration = dur
                // podcast position resume disabled by request
                self.bufferPercent = buf
                self.isBuffering = buffering
            }
        }
        RunLoop.main.add(pt, forMode: .common)
        progressTimer = pt
        updateNowPlaying()
    }

    private func clearPlayerObservers() {
        if let obs = timeObserver { player?.removeTimeObserver(obs); timeObserver = nil }
        progressTimer?.invalidate(); progressTimer = nil
        if let obs = endObserver { NotificationCenter.default.removeObserver(obs); endObserver = nil }
        statusObserver = nil
        metadataObserver = nil
    }

    func togglePlay() {
        if player == nil {
            if !currentStationId.isEmpty {
                if currentStationId.hasPrefix("t"), !currentPodcastId.isEmpty, !queue.isEmpty, queueIndex >= 0 {
                    playEpisodeAtCurrentIndex(podcastName: currentSubtitle, podcastId: currentPodcastId)
                } else if let st = (popular + recent + favorites + searchResults).first(where: { $0.id == currentStationId }) {
                    playStation(st)
                } else {
                    let st = Station(id: currentStationId, name: currentTitle.isEmpty ? tr("Станция","Station") : currentTitle, image: "", type: "", sub: currentInfo)
                    playStation(st)
                }
                return
            }
            let list = popular.filter { !$0.isPodcast }
            let fallback = list.isEmpty ? recent.filter { !$0.isPodcast } : list
            let fallback2 = fallback.isEmpty ? favorites.filter { !$0.isPodcast } : fallback
            if let r = fallback2.randomElement() { select(r) }
            else { pendingRandomPlay = true; message = tr("Загружаю станции...","Loading stations..."); loadPopular() }
            return
        }
        guard let p = player else { return }
        if isPlaying {
            if isLiveRadio { return }
            p.pause(); isPlaying = false
        } else {
            p.play(); isPlaying = true
        }
        updateNowPlaying()
    }

    func stop() {
        clearPlayerObservers()
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        player = nil
        isPlaying = false
        isBuffering = false
        bufferPercent = 0
        if duration <= 0 { currentTime = 0 }
        updateNowPlaying()
    }

    private func saveEpisodePositions() {
        // disabled: podcast resume removed by request
    }

    func toggleShuffle() {
        isShuffle.toggle()
        if isShuffle { isShuffleAll = false; UserDefaults.standard.set(false, forKey: "wavefave.shuffleAll") }
        UserDefaults.standard.set(isShuffle, forKey: "wavefave.shuffle")
        let msg = isShuffle ? "Перемешивание включено" : "Перемешивание выключено"
        message = msg
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self = self, self.message == msg else { return }
            self.message = ""
        }
    }

    func toggleShuffleAll() {
        isShuffleAll.toggle()
        if isShuffleAll {
            isShuffle = false
            UserDefaults.standard.set(false, forKey: "wavefave.shuffle")
            tab = .home
            homeRegion = "world"
            homeRegionItems = []
        }
        UserDefaults.standard.set(isShuffleAll, forKey: "wavefave.shuffleAll")
        let msg = isShuffleAll ? "Перемешивание: все станции" : "Перемешивание всех выключено"
        message = msg
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self = self, self.message == msg else { return }
            self.message = ""
        }
    }

    func setSleepTimer(minutes: Int) {
        sleepTimer?.invalidate()
        guard minutes > 0 else { sleepMinutesLeft = 0; sleepTimer = nil; message = tr("Таймер сна выключен","Sleep timer off"); return }
        sleepMinutesLeft = minutes
        message = tr("Таймер сна: \(minutes) мин","Sleep timer: \(minutes) min")
        sleepTimer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] t in
            guard let self = self else { t.invalidate(); return }
            DispatchQueue.main.async {
                if self.sleepMinutesLeft > 0 { self.sleepMinutesLeft -= 1 }
                if self.sleepMinutesLeft <= 0 {
                    t.invalidate(); self.sleepTimer = nil
                    self.fadeOutAndPause()
                }
            }
        }
    }

    func cancelSleepTimer() { setSleepTimer(minutes: 0) }

    private func fadeOutAndPause() {
        guard let p = player else { return }
        let steps = 20
        let startVol = p.volume
        for i in 0..<steps {
            DispatchQueue.main.asyncAfter(deadline: .now() + Double(i) * 0.15) {
                p.volume = startVol * Float(steps - i - 1) / Float(steps)
                if i == steps - 1 {
                    p.pause()
                    self.isPlaying = false
                    self.message = self.tr("Сон: воспроизведение остановлено","Sleep: playback stopped")
                    self.updateNowPlaying()
                }
            }
        }
    }

    func seek(to seconds: Double) {
        guard let p = player else { return }
        let t = CMTime(seconds: max(0, seconds), preferredTimescale: 600)
        p.seek(to: t, toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func setVolume(_ value: Double) {
        volume = min(1, max(0, value))
        if muted && volume > 0 { muted = false }
        player?.volume = Float(muted ? 0 : volume)
        UserDefaults.standard.set(volume, forKey: "wavefave.volume")
    }

    func toggleMute() {
        if muted {
            muted = false
            if volume == 0 { volume = volumeBeforeMute > 0 ? volumeBeforeMute : 0.5 }
        } else {
            volumeBeforeMute = volume
            muted = true
        }
        player?.volume = Float(muted ? 0 : volume)
        UserDefaults.standard.set(volume, forKey: "wavefave.volume")
    }

    func setOutputDevice(_ uid: String) {
        outputDeviceUID = uid
        UserDefaults.standard.set(uid, forKey: "wavefave.outputDeviceUID")
        player?.audioOutputDeviceUniqueID = uid.isEmpty ? nil : uid
    }

    func toggleFavorite(_ station: Station) {
        if let idx = favorites.firstIndex(where: { $0.id == station.id }) {
            favorites.remove(at: idx)
        } else {
            favorites.insert(station, at: 0)
        }
        save(favorites, key: "wavefave.favorites")
    }

    func rating(for id: String) -> Int { stationRatings[id] ?? 0 }

    func setRating(_ value: Int, for id: String) {
        guard !id.isEmpty else { return }
        let v = max(0, min(7, value))
        if v == 0 { stationRatings.removeValue(forKey: id) } else { stationRatings[id] = v }
        UserDefaults.standard.set(stationRatings, forKey: "wavefave.ratings")
    }

    func isFavorite(_ id: String) -> Bool { favorites.contains(where: { $0.id == id }) }

    private func addRecent(_ station: Station) {
        recent.removeAll { $0.id == station.id }
        recent.insert(station, at: 0)
        if recent.count > 40 { recent = Array(recent.prefix(40)) }
        save(recent, key: "wavefave.recent")
    }

    private func deduped(_ items: [Station]) -> [Station] {
        var seen = Set<String>()
        return items.filter { seen.insert($0.id).inserted }
    }

    func loadImage(for id: String, urlHint: String? = nil) {
        guard !id.isEmpty, stationImages[id] == nil, !imageRequested.contains(id) else { return }
        imageRequested.insert(id)
        let hint = (urlHint ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let directURL: URL? = {
            if !hint.isEmpty, let u = URL(string: hint), let s = u.scheme?.lowercased(), s == "http" || s == "https" { return u }
            let all = popular + recent + favorites + searchResults + categoryItems + homeRegionItems
            if let s = all.first(where: { $0.id == id })?.image.trimmingCharacters(in: .whitespacesAndNewlines),
               !s.isEmpty, let u = URL(string: s), let sc = u.scheme?.lowercased(), sc == "http" || sc == "https" { return u }
            return nil
        }()
        if let u = directURL {
            var req = URLRequest(url: u)
            req.timeoutInterval = 6
            req.cachePolicy = .returnCacheDataElseLoad
            URLSession.shared.dataTask(with: req) { [weak self] data, _, _ in
                if let data = data, !data.isEmpty, let img = NSImage(data: data) {
                    DispatchQueue.main.async { self?.stationImages[id] = img }
                } else {
                    self?.fetchStationImageFromHelper(id)
                }
            }.resume()
        } else {
            fetchStationImageFromHelper(id)
        }
    }

    private func fetchStationImageFromHelper(_ id: String) {
        fetchRaw("/station-image?id=\(id)") { [weak self] data in
            guard let data = data, !data.isEmpty, let img = NSImage(data: data) else { return }
            DispatchQueue.main.async { self?.stationImages[id] = img }
        }
    }

    private func updateAccentColor(from image: NSImage?) {
        guard let image = image, let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff), let cg = rep.cgImage else { return }
        let w = 8, h = 8
        var data = [UInt8](repeating: 0, count: w * h * 4)
        guard let ctx = CGContext(data: &data, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w*4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        var r=0.0,g=0.0,b=0.0,c=0.0
        for i in stride(from: 0, to: data.count, by: 4) {
            let rr = Double(data[i])/255, gg = Double(data[i+1])/255, bb = Double(data[i+2])/255
            let bright = (rr+gg+bb)/3
            if bright > 0.08 && bright < 0.95 { r+=rr; g+=gg; b+=bb; c+=1 }
        }
        if c > 0 { r/=c; g/=c; b/=c } else { r=0.1; g=0.45; b=0.95 }
        let color = Color(red: r, green: g, blue: b)
        DispatchQueue.main.async { withAnimation(.easeInOut(duration: 0.8)) { self.accentColor = color } }
    }

    private func fetchCurrentArt(for stationId: String) {
        if let img = stationImages[stationId] { currentArt = img; updateAccentColor(from: img) }
        fetchRaw("/artwork?station=\(stationId)") { data in
            guard let data = data, !data.isEmpty, let img = NSImage(data: data) else { return }
            DispatchQueue.main.async {
                if self.currentStationId == stationId || self.pendingPlayId == stationId { self.currentArt = img; self.updateAccentColor(from: img) }
            }
        }
    }

    private func fetchRaw(_ path: String, quiet: Bool = false, completion: @escaping (Data?) -> Void) {
        guard let url = URL(string: base + path) else { completion(nil); return }
        var req = URLRequest(url: url)
        req.timeoutInterval = 15
        URLSession.shared.dataTask(with: req) { data, _, err in
            if let err = err {
                let isQuiet = quiet || path.hasPrefix("/artwork") || path.hasPrefix("/station-image") || path.hasPrefix("/browse")
                if !isQuiet {
                    DispatchQueue.main.async {
                        self.message = self.tr("Ошибка связи: \(err.localizedDescription)","Connection error: \(err.localizedDescription)")
                        self.reportError("connection", detail: "\(path): \(err.localizedDescription)")
                    }
                }
            }
            completion(data)
        }.resume()
    }

    private func save(_ stations: [Station], key: String) {
        if let data = try? JSONEncoder().encode(stations) { UserDefaults.standard.set(data, forKey: key) }
    }

    private func load(_ key: String) -> [Station] {
        guard let data = UserDefaults.standard.data(forKey: key),
              let list = try? JSONDecoder().decode([Station].self, from: data) else { return [] }
        return list
    }
}

struct WavefaveView: View {
    @EnvironmentObject var model: WavefaveModel
    @State private var searchHover = false
    @State private var miniHover = false
    @State private var airPlayHover = false
    @State private var outputHover = false
    @State private var hoverHomeControl: String? = nil
    @State private var homeMode = 0
    @State private var homeSectionTitleIndex = 0
    private var homeSectionTitles: [String] {
        model.lang == .ru ? ["Популярное", "Подборка", "Сейчас слушают", "Рекомендации"] : ["Popular", "Selection", "Listening now", "Recommendations"]
    }
    private let homeTitleTimer = Timer.publish(every: 3.5, on: .main, in: .common).autoconnect()
    @State private var hoveredTab: BrowseTab? = nil
    @State private var coverIndex = 0
    @State private var coverBounceID = ""
    @State private var coverBounce = false
    @State private var coverShine = false
    @State private var customStationName = ""
    @State private var customStationURL = ""
    @State private var hoverRating = 0
    @State private var favSparkle = false
    @State private var favHover = false
    @State private var hoveredHomeStationId = ""
    @State private var shimmerHomeStationId = ""
    @State private var lastStarClickAt: Date = .distantPast
    @State private var lastStarClickStar: Int = -1
    @State private var expandedCategories: Set<String> = []
    @State private var isCompactLayout = false
    @State private var appeared = false
    @State private var showSearchHistory = false
    @State private var podcastPanelTapped = false
    @State private var suppressSearchHistory = false
    @State private var liveGlow = false
    @State private var liveDotPulse = false
    @FocusState private var searchFocused: Bool

    private var tabs: [(String, BrowseTab)] {
        let items: [BrowseTab] = [.home, .categories, .favorites, .recent]
        return items.map { ($0.title(model.lang), $0) }
    }
    private let accent = Color(red: 0.19, green: 0.55, blue: 1.0)

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea(edges: [.leading, .trailing, .bottom])
            WindowConfigurator(isMini: model.miniMode)
                .allowsHitTesting(false)
            if !model.miniMode {
                EqualizerBackground(active: model.isPlaying, tint: model.accentColor)
                    .opacity(0.62)
                    .ignoresSafeArea(edges: [.leading, .trailing, .bottom])
                    .allowsHitTesting(false)
            }
            GeometryReader { geo in
                    let compact = geo.size.height < 620
                    VStack(spacing: 0) {
                        header
                            .opacity(appeared ? 1 : 0)
                            .offset(y: appeared ? 0 : -8)
                            .animation(.easeOut(duration: 0.35).delay(0.0), value: appeared)
                        tabBar
                            .opacity(appeared ? 1 : 0)
                            .offset(y: appeared ? 0 : -6)
                            .animation(.easeOut(duration: 0.35).delay(0.05), value: appeared)
                            .contentShape(Rectangle())
                            .simultaneousGesture(TapGesture().onEnded { if showSearchHistory { showSearchHistory = false; searchFocused = false } })
                        Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
                        if model.tab == .home {
                            hero(compact: compact)
                                .opacity(appeared ? 1 : 0)
                                .offset(y: appeared ? 0 : 10)
                                .animation(.easeOut(duration: 0.45).delay(0.1), value: appeared)
                                .contentShape(Rectangle())
                                .simultaneousGesture(TapGesture().onEnded { if showSearchHistory { showSearchHistory = false; searchFocused = false } })
                            Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
                        }
                        contentArea
                            .opacity(appeared ? 1 : 0)
                            .offset(y: appeared ? 0 : 12)
                            .animation(.easeOut(duration: 0.45).delay(0.18), value: appeared)
                            .contentShape(Rectangle())
                            .onTapGesture { if showSearchHistory { showSearchHistory = false; searchFocused = false } }
                        Rectangle().fill(Color.white.opacity(0.08)).frame(height: 1)
                        playerBar
                            .opacity(appeared ? 1 : 0)
                            .offset(y: appeared ? 0 : 8)
                            .animation(.easeOut(duration: 0.4).delay(0.24), value: appeared)
                            .contentShape(Rectangle())
                            .onTapGesture { if showSearchHistory { showSearchHistory = false; searchFocused = false } }
                    }
                    .simultaneousGesture(TapGesture().onEnded {
                        if showSearchHistory { showSearchHistory = false; searchFocused = false }
                        DispatchQueue.main.async {
                            if model.suppressPodcastClose { model.suppressPodcastClose = false; return }
                            if podcastPanelTapped { podcastPanelTapped = false; return }
                            if !model.expandedPodcast.isEmpty { model.expandedPodcast = "" }
                        }
                    })
                    .onAppear { isCompactLayout = compact }
                    .onChange(of: compact) { isCompactLayout = $0 }
                }
                .overlay {
                    if showSearchHistory {
                        ZStack(alignment: .topTrailing) {
                            Color.clear
                                .contentShape(Rectangle())
                                .onTapGesture { showSearchHistory = false; searchFocused = false }
                            if !model.searchHistory.isEmpty {
                                VStack(alignment: .leading, spacing: 0) {
                                    ForEach(model.searchHistory, id: \.self) { item in
                                        Button {
                                            model.query = item
                                            model.tab = .search
                                            model.performSearch()
                                            searchFocused = false
                                            showSearchHistory = false
                                        } label: {
                                            HStack {
                                                Text(item)
                                                    .font(.system(size: 10))
                                                    .foregroundColor(.white.opacity(0.85))
                                                    .lineLimit(1)
                                                Spacer()
                                            }
                                            .padding(.horizontal, 8)
                                            .frame(height: 22)
                                            .contentShape(Rectangle())
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    Button { model.clearSearchHistory() } label: {
                                        Text((model.lang == .ru ? "Очистить историю" : "Clear history"))
                                            .font(.system(size: 9))
                                            .foregroundColor(.white.opacity(0.5))
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(.horizontal, 8)
                                            .frame(height: 22)
                                    }
                                    .buttonStyle(.plain)
                                }
                                .background(
                                    RoundedRectangle(cornerRadius: 6)
                                        .fill(Color(red: 0.03, green: 0.03, blue: 0.04))
                                        .shadow(color: .black.opacity(0.8), radius: 10, y: 4)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6)
                                        .stroke(Color.white.opacity(0.10), lineWidth: 1)
                                )
                                .frame(width: 200)
                                .padding(.top, 71)
                                .padding(.trailing, 44)
                                .zIndex(300)
                                .transition(.opacity.combined(with: .move(edge: .top)))
                            }
                        }
                        .ignoresSafeArea()
                    }
                }
            }
        .frame(width: 500, height: 648)
        .preferredColorScheme(.dark)
        .accentColor(accent)
        .onAppear {
            model.onAppear()
            appeared = false
            withAnimation(.easeOut(duration: 0.5)) { appeared = true }
            if model.miniMode { MiniPanelController.shared.update(model: model, show: true) }
            DispatchQueue.main.async { searchFocused = false; showSearchHistory = false }
        }
        .onChange(of: model.miniMode) { v in
            MiniPanelController.shared.update(model: model, show: v)
            if !v {
                suppressSearchHistory = true
                searchFocused = false
                showSearchHistory = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    searchFocused = false
                    showSearchHistory = false
                    suppressSearchHistory = false
                }
            }
        }
        .onChange(of: model.tab) { _ in
            expandedCategories.removeAll()
            searchFocused = false
            showSearchHistory = false
            syncCoverToCurrentStation()
        }
        .onChange(of: model.currentStationId) { _ in syncCoverToCurrentStation() }
        .onChange(of: model.currentPodcastId) { _ in syncCoverToCurrentStation() }
        .onChange(of: homeMode) { _ in syncCoverToCurrentStation() }
        .onChange(of: model.homeRegion) { _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { syncCoverToCurrentStation() }
        }
        .onChange(of: model.homeRegionItems.count) { _ in syncCoverToCurrentStation() }
        .onChange(of: model.popular.count) { _ in syncCoverToCurrentStation() }
        .onChange(of: searchFocused) { focused in
            showSearchHistory = focused && !model.searchHistory.isEmpty && !suppressSearchHistory
        }
        .onChange(of: model.query) { _ in
            if searchFocused { showSearchHistory = !model.searchHistory.isEmpty }
        }
        .onReceive(Timer.publish(every: 6, on: .main, in: .common).autoconnect()) { _ in model.tick() }
    }

    private var header: some View {
        HStack(spacing: 10) {
            HStack(spacing: 1) {
                ForEach(Array("WAVEFAVE".enumerated()), id: \.offset) { i, ch in
                    let colors: [Color] = [
                        .white, .white, .white, .white,
                        Color(red: 1.0, green: 0.45, blue: 0.45),
                        Color(red: 1.0, green: 0.78, blue: 0.30),
                        Color(red: 0.45, green: 0.90, blue: 0.55),
                        Color(red: 0.55, green: 0.72, blue: 1.0),
                    ]
                    Text(String(ch))
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .foregroundColor(colors[i])
                        .frame(height: 24)
                }
            }
            .padding(.leading, 28)
            .frame(height: 24)
            Spacer()
            HStack(spacing: 4) {
                ZStack(alignment: .trailing) {
                    TextField((model.lang == .ru ? "Станция или подкаст" : "Station or podcast"), text: $model.query)
                        .textFieldStyle(.plain)
                        .font(.system(size: 10))
                        .foregroundColor(.white)
                        .padding(.leading, 6)
                        .padding(.trailing, model.query.isEmpty ? 6 : 22)
                        .frame(height: 24)
                        .background(Color.white.opacity(0.08))
                        .cornerRadius(3)
                        .focused($searchFocused)
                        .submitLabel(.search)
                        .onSubmit { model.tab = .search; model.performSearch(); searchFocused = false; showSearchHistory = false }
                    if !model.query.isEmpty {
                        Button {
                            model.query = ""
                            model.searchResults = []
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .font(.system(size: 10))
                                .foregroundColor(.white.opacity(0.45))
                        }
                        .buttonStyle(.plain)
                        .padding(.trailing, 5)
                        .delayedHelp((model.lang == .ru ? "Очистить" : "Clear"))
                    }
                }
                Button {
                    model.tab = .search; model.performSearch(); searchFocused = false; showSearchHistory = false
                } label: {
                    Image(systemName: "magnifyingglass")
                        .font(.system(size: 11))
                        .foregroundColor(.white.opacity(searchHover ? 1.0 : 0.85))
                        .frame(width: 24, height: 24)
                        .background(Color.white.opacity(searchHover ? 0.22 : 0.10))
                        .cornerRadius(4)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.white.opacity(searchHover ? 0.25 : 0.0), lineWidth: 1))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { searchHover = $0 }
                .delayedHelp((model.lang == .ru ? "Искать" : "Search"))
                AirPlayRoutePicker()
                    .frame(width: 24, height: 24)
                    .background(Color.white.opacity(airPlayHover ? 0.22 : 0.10))
                    .cornerRadius(4)
                    .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.white.opacity(airPlayHover ? 0.25 : 0.0), lineWidth: 1))
                    .onHover { airPlayHover = $0 }
                    .delayedHelp("AirPlay")
                Menu {
                    Button {
                        model.setOutputDevice("")
                    } label: {
                        Text(model.outputDeviceUID.isEmpty ? "✓ Системный вывод" : "Системный вывод")
                    }
                    Divider()
                    ForEach(listAudioOutputDevices()) { dev in
                        Button {
                            model.setOutputDevice(dev.uid)
                        } label: {
                            Text(model.outputDeviceUID == dev.uid ? "✓ \(dev.name)" : dev.name)
                        }
                    }
                } label: {
                    Image(systemName: "hifispeaker.2")
                        .font(.system(size: 11, weight: .regular))
                        .foregroundColor(.white.opacity(outputHover ? 1.0 : 0.85))
                        .frame(width: 24, height: 24)
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .menuIndicator(.hidden)
                .frame(width: 24, height: 24)
                .background(Color.white.opacity(outputHover ? 0.22 : 0.10))
                .cornerRadius(4)
                .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.white.opacity(outputHover ? 0.25 : 0.0), lineWidth: 1))
                .onHover { outputHover = $0 }
                .help("Устройство вывода: \(model.outputDeviceUID.isEmpty ? "Системный вывод" : (listAudioOutputDevices().first(where: { $0.uid == model.outputDeviceUID })?.name ?? "Устройство вывода"))")
                Button(action: { model.miniMode.toggle() }) {
                    Image(systemName: "rectangle.compress.vertical")
                        .font(.system(size: 11))
                        .foregroundColor(.white.opacity(miniHover ? 1.0 : 0.65))
                        .frame(width: 24, height: 24)
                        .background(Color.white.opacity(miniHover ? 0.22 : 0.10))
                        .cornerRadius(4)
                        .overlay(RoundedRectangle(cornerRadius: 4).stroke(Color.white.opacity(miniHover ? 0.25 : 0.0), lineWidth: 1))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { miniHover = $0 }
                .delayedHelp((model.lang == .ru ? "Мини-режим" : "Mini mode"))
            }
            .frame(width: 260)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
    }

    private var tabBar: some View {
        HStack(spacing: 0) {
            ForEach(Array(tabs.enumerated()), id: \.offset) { index, item in
                Button {
                    model.tab = item.1
                } label: {
                    Text(item.0)
                        .font(.system(size: 11))
                        .foregroundColor(model.tab == item.1 ? .white : (hoveredTab == item.1 ? .white.opacity(0.92) : .white.opacity(0.53)))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .background(
                            Color.white.opacity(hoveredTab == item.1 ? 0.10 : 0.001)
                                .mask(
                                    LinearGradient(
                                        stops: [
                                            .init(color: .clear, location: 0),
                                            .init(color: .black, location: 0.18),
                                            .init(color: .black, location: 0.82),
                                            .init(color: .clear, location: 1)
                                        ],
                                        startPoint: .leading, endPoint: .trailing
                                    )
                                )
                        )
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .contentShape(Rectangle())
                .onHover { inside in hoveredTab = inside ? item.1 : (hoveredTab == item.1 ? nil : hoveredTab) }
                .delayedHelp(item.0)
                if index < tabs.count - 1 {
                    Rectangle().fill(Color.white.opacity(0.15)).frame(width: 1, height: 22)
                }
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 42)
        .contentShape(Rectangle())
    }

    @ViewBuilder
    private var contentArea: some View {
        switch model.tab {
        case .home:
            let homeItems = currentHomeItems()
            let regionLoading = model.homeRegion != "world" && model.homeRegionItems.isEmpty
            if model.popular.isEmpty && model.homeRegion == "world" {
                loadingView("Загружаю главное...")
            } else {
                VStack(spacing: 0) {
                    HStack {
                        Menu {
                            ForEach(model.homeRegions) { region in
                                Button {
                                    model.selectHomeRegion(region.id)
                                } label: {
                                    Text(region.title)
                                }
                            }
                        } label: {
                            let hovered = hoverHomeControl == "region"
                            let gold = model.isShuffleAll
                            let goldColor = Color(red: 1.0, green: 0.84, blue: 0.0)
                            HStack(spacing: 4) {
                                Image(systemName: "globe")
                                    .font(.system(size: 10, weight: .medium))
                                    .foregroundColor(gold ? goldColor : (model.homeRegion != "world" || hovered ? .white : .white.opacity(0.55)))
                                    .shadow(color: gold ? goldColor.opacity(0.85) : .clear, radius: 4)
                                    .frame(width: 24, height: 20)
                                    .background(model.homeRegion != "world" ? Color.white.opacity(0.14) : (hovered ? Color.white.opacity(0.08) : Color.clear))
                                    .cornerRadius(4)
                                Text(model.homeRegions.first(where: { $0.id == model.homeRegion })?.title ?? (model.lang == .ru ? "Весь мир" : "World"))
                                    .font(.system(size: 11, weight: .medium))
                                    .foregroundColor(gold ? goldColor : (hovered ? .white : .white.opacity(0.75)))
                                    .shadow(color: gold ? goldColor.opacity(0.75) : .clear, radius: 4)
                                    .lineLimit(1)
                            }
                            .contentShape(Rectangle())
                        }
                        .menuStyle(.borderlessButton)
                        .menuIndicator(.hidden)
                        .fixedSize()
                        .offset(y: -1)
                        .onHover { inside in hoverHomeControl = inside ? "region" : (hoverHomeControl == "region" ? nil : hoverHomeControl) }
                        .delayedHelp((model.lang == .ru ? "Регион" : "Region"))

                        Spacer()
                        Text(homeSectionTitles[homeSectionTitleIndex % homeSectionTitles.count])
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundColor(.white.opacity(0.7))
                            .id(homeSectionTitleIndex)
                            .transition(.opacity.combined(with: .move(edge: .bottom)))
                            .padding(.trailing, 6)
                        HStack(spacing: 1) {
                            viewModeButton(icon: "square.grid.2x2", mode: 0, help: "Сетка")
                            viewModeButton(icon: "square.stack.3d.forward.dottedline", mode: 1, help: "Обложки")
                        }
                        .padding(1)
                        .background(Color.white.opacity(0.06))
                        .cornerRadius(5)
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 4)
                    .padding(.bottom, 0)
                    .contentShape(Rectangle())
                    .onTapGesture { if !model.expandedPodcast.isEmpty { model.expandedPodcast = "" } }
                    .onReceive(homeTitleTimer) { _ in
                        withAnimation(.easeInOut(duration: 0.3)) { homeSectionTitleIndex = (homeSectionTitleIndex + 1) % homeSectionTitles.count }
                    }
                    if regionLoading {
                        loadingView("Загружаю регион...")
                    } else if homeMode == 1 {
                        ScrollViewReader { proxy in
                            ScrollView(.vertical, showsIndicators: false) {
                                VStack(spacing: 0) {
                                    Color.clear.frame(height: 0).id("homeCoverTop")
                                    if !model.expandedPodcast.isEmpty, let pod = homeItems.first(where: { $0.id == model.expandedPodcast }) {
                                        podcastEpisodesPanel(pod)
                                    }
                                    coverFlow(homeItems)
                                }
                            }
                            .onChange(of: model.expandedPodcast) { newVal in
                                if !newVal.isEmpty {
                                    DispatchQueue.main.async {
                                        withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("homeCoverTop", anchor: .top) }
                                    }
                                }
                            }
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { if !model.expandedPodcast.isEmpty { model.expandedPodcast = "" } }
                    } else {
                        Group {
                            homeGrid(homeItems).mask(edgeFadeMask)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture { if !model.expandedPodcast.isEmpty { model.expandedPodcast = "" } }
                        if !model.expandedPodcast.isEmpty, let pod = homeItems.first(where: { $0.id == model.expandedPodcast }) {
                            podcastEpisodesPanel(pod)
                        }
                    }
                }
            }
        case .categories:
            categoriesView
        case .search:
            if model.searching {
                loadingView("Ищу...")
            } else if model.query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                emptyView((model.lang == .ru ? "Введите название станции или подкаста" : "Enter a station or podcast name"))
            } else if model.searchResults.isEmpty {
                emptyView("Ничего не найдено")
            } else {
                stationScroll(model.searchResults)
            }
        case .favorites:
            if model.favorites.isEmpty { emptyView("В избранном пока пусто") } else { stationScroll(model.favorites) }
        case .recent:
            if model.recent.isEmpty { emptyView("Недавних пока нет") } else { stationScroll(model.recent) }
        }
    }

    private func loadingView(_ text: String) -> some View {
        VStack(spacing: 8) {
            ProgressView().controlSize(.small)
            Text(text).font(.system(size: 10)).foregroundColor(.white.opacity(0.55))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func emptyView(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 10))
            .foregroundColor(.white.opacity(0.45))
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var edgeFadeMask: some View {
        VStack(spacing: 0) {
            LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 11)
            Rectangle().fill(.black)
            LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 11)
        }
    }

    private var categoriesView: some View {
        let ru = model.lang == .ru
        let sections: [(String, String, [(String,String,String)])] = [
            (ru ? "Жанры" : "Genres", "music.note.list", [("music",ru ? "Музыка" : "Music","music.note"),("pop",ru ? "Поп" : "Pop","sparkles"),("rock",ru ? "Рок" : "Rock","guitars"),("jazz",ru ? "Джаз" : "Jazz","music.quarternote.3"),("classical",ru ? "Классика" : "Classical","pianokeys"),("electronic",ru ? "Электроника" : "Electronic","dot.radiowaves.left.and.right"),("hip hop",ru ? "Хип-хоп" : "Hip-hop","mic"),("metal",ru ? "Метал" : "Metal","bolt.fill"),("blues",ru ? "Блюз" : "Blues","guitars.fill"),("reggae",ru ? "Регги" : "Reggae","leaf.fill"),("country",ru ? "Кантри" : "Country","music.mic"),("soul rnb",ru ? "Соул и R&B" : "Soul & R&B","heart.circle"),("ethnic world music",ru ? "Этническая" : "World","globe")]),
            (ru ? "Настроения" : "Moods", "face.smiling", [("chill lounge",ru ? "Спокойно" : "Calm","moon.stars"),("energy hits",ru ? "Энергия" : "Energy","flame"),("focus music",ru ? "Фокус" : "Focus","target"),("sleep ambient",ru ? "Ночной" : "Night","bed.double"),("happy pop",ru ? "Весело" : "Happy","sun.max"),("romantic music",ru ? "Романтика" : "Romantic","heart"),("workout music",ru ? "Тренировка" : "Workout","figure.run"),("meditation",ru ? "Медитация" : "Meditation","sparkle")]),
            (ru ? "Эпохи" : "Eras", "clock.arrow.circlepath", [("60s music",ru ? "60-е" : "60s","record.circle"),("70s music",ru ? "70-е" : "70s","opticaldisc"),("80s radio",ru ? "80-е" : "80s","clock"),("90s radio",ru ? "90-е" : "90s","memories"),("2000s hits",ru ? "2000-е" : "2000s","calendar"),("2010s hits",ru ? "2010-е" : "2010s","sparkles"),("oldies",ru ? "Ретро" : "Retro","radio")]),
            (ru ? "Форматы и темы" : "Formats & topics", "square.grid.2x2", [("news",ru ? "Новости" : "News","newspaper"),("talk",ru ? "Разговоры" : "Talk","bubble.left.and.bubble.right"),("sports",ru ? "Спорт" : "Sports","sportscourt"),("podcasts",ru ? "Подкасты" : "Podcasts","mic.fill"),("technology radio",ru ? "Технологии" : "Technology","cpu"),("science podcast",ru ? "Наука" : "Science","atom"),("business podcast",ru ? "Бизнес" : "Business","chart.line.uptrend.xyaxis"),("comedy podcast",ru ? "Юмор" : "Comedy","face.smiling.inverse"),("education podcast",ru ? "Образование" : "Education","book"),("kids radio",ru ? "Детям" : "Kids","figure.2.and.child.holdinghands"),("ethnic world music",ru ? "Этническая музыка" : "World music","globe.asia.australia.fill")]),
            (ru ? "По миру" : "Around the world", "globe.europe.africa", [("world",ru ? "Мир" : "World","🌍"),("european radio",ru ? "Европа" : "Europe","🇪🇺"),("american radio",ru ? "Америка" : "Americas","🇺🇸"),("russian radio",ru ? "Россия" : "Russia","🇷🇺"),("ukrainian radio",ru ? "Украина" : "Ukraine","🇺🇦"),("belarusian radio",ru ? "Беларусь" : "Belarus","🇧🇾"),("kazakh radio",ru ? "Казахстан" : "Kazakhstan","🇰🇿"),("polish radio",ru ? "Польша" : "Poland","🇵🇱"),("british radio",ru ? "Великобритания" : "UK","🇬🇧"),("french radio",ru ? "Франция" : "France","🇫🇷"),("german radio",ru ? "Германия" : "Germany","🇩🇪"),("italian radio",ru ? "Италия" : "Italy","🇮🇹"),("spanish radio",ru ? "Испания" : "Spain","🇪🇸"),("portuguese radio",ru ? "Португалия" : "Portugal","🇵🇹"),("dutch radio",ru ? "Нидерланды" : "Netherlands","🇳🇱"),("swedish radio",ru ? "Швеция" : "Sweden","🇸🇪"),("greek radio",ru ? "Греция" : "Greece","🇬🇷"),("turkish radio",ru ? "Турция" : "Turkey","🇹🇷"),("israeli radio",ru ? "Израиль" : "Israel","🇮🇱"),("usa radio",ru ? "США" : "USA","🇺🇸"),("canadian radio",ru ? "Канада" : "Canada","🇨🇦"),("mexican radio",ru ? "Мексика" : "Mexico","🇲🇽"),("brazilian radio",ru ? "Бразилия" : "Brazil","🇧🇷"),("argentinian radio",ru ? "Аргентина" : "Argentina","🇦🇷"),("colombian radio",ru ? "Колумбия" : "Colombia","🇨🇴"),("chilean radio",ru ? "Чили" : "Chile","🇨🇱"),("japanese radio",ru ? "Япония" : "Japan","🇯🇵"),("korean radio",ru ? "Корея" : "Korea","🇰🇷"),("chinese radio",ru ? "Китай" : "China","🇨🇳"),("indian radio",ru ? "Индия" : "India","🇮🇳"),("indonesian radio",ru ? "Индонезия" : "Indonesia","🇮🇩"),("thai radio",ru ? "Таиланд" : "Thailand","🇹🇭"),("australian radio",ru ? "Австралия" : "Australia","🇦🇺"),("new zealand radio",ru ? "Новая Зеландия" : "New Zealand","🇳🇿"),("south african radio",ru ? "ЮАР" : "South Africa","🇿🇦"),("nigerian radio",ru ? "Нигерия" : "Nigeria","🇳🇬"),("kenyan radio",ru ? "Кения" : "Kenya","🇰🇪"),("ghanaian radio",ru ? "Гана" : "Ghana","🇬🇭"),("moroccan radio",ru ? "Марокко" : "Morocco","🇲🇦"),("egyptian radio",ru ? "Египет" : "Egypt","🇪🇬")]),
            (ru ? "Города и местное" : "Cities & local", "location.circle", [("local radio",ru ? "Рядом" : "Nearby","location"),("moscow radio",ru ? "Москва" : "Moscow","building.2"),("saint petersburg radio",ru ? "Санкт-Петербург" : "Saint Petersburg","water.waves"),("kyiv radio",ru ? "Киев" : "Kyiv","star"),("london radio",ru ? "Лондон" : "London","clock"),("new york radio",ru ? "Нью-Йорк" : "New York","building"),("berlin radio",ru ? "Берлин" : "Berlin","tram"),("paris radio",ru ? "Париж" : "Paris","sparkles")]),
            (ru ? "Духовное и культура" : "Spiritual & culture", "book.closed", [("religious music",ru ? "Духовная музыка" : "Spiritual music","hands.sparkles"),("gospel radio",ru ? "Госпел" : "Gospel","music.note"),("culture podcast",ru ? "Культура" : "Culture","theatermasks"),("history podcast",ru ? "История" : "History","hourglass"),("philosophy podcast",ru ? "Философия" : "Philosophy","brain.head.profile")]),
            (ru ? "Для настроя" : "Set the mood", "slider.horizontal.3", [("lofi radio",ru ? "Лоу-фай" : "Lo-fi","headphones"),("ambient radio",ru ? "Эмбиент" : "Ambient","waveform"),("acoustic radio",ru ? "Акустика" : "Acoustic","guitars"),("instrumental radio",ru ? "Инструментальная" : "Instrumental","pianokeys.inverse"),("indie radio",ru ? "Инди" : "Indie","star.circle")])
        ]
        return VStack(spacing: 0) {
            if !model.categoryItems.isEmpty {
                HStack(spacing: 8) {
                    Button(action: { model.categoryItems = [] }) {
                        HStack(spacing: 4) {
                            Image(systemName: "chevron.left").font(.system(size: 10, weight: .semibold))
                            Text((model.lang == .ru ? "Категории" : "Categories")).font(.system(size: 11, weight: .medium))
                        }
                        .foregroundColor(.white.opacity(0.8))
                        .padding(.horizontal, 8).padding(.vertical, 5)
                        .background(Color.white.opacity(0.08))
                        .cornerRadius(7)
                    }
                    .buttonStyle(.plain)
                    .delayedHelp((model.lang == .ru ? "Назад к категориям" : "Back to categories"))
                    Spacer()
                    Text(categoryLabel(model.selectedCategory))
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(.white.opacity(0.65))
                }
                .padding(.horizontal, 14).padding(.top, 10).padding(.bottom, 6)
                Divider().opacity(0.2)
                stationScroll(model.categoryItems).mask(edgeFadeMask)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(sections, id: \.0) { section in
                            let expanded = expandedCategories.contains(section.0)
                            VStack(spacing: 0) {
                                Button(action: {
                                    withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                                        if expanded { expandedCategories.remove(section.0) }
                                        else { expandedCategories = [section.0] }
                                    }
                                }) {
                                    HStack(spacing: 12) {
                                        ZStack {
                                            RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.12))
                                            Image(systemName: section.1)
                                                .font(.system(size: 14, weight: .medium))
                                                .foregroundColor(.white.opacity(0.95))
                                        }
                                        .frame(width: 34, height: 34)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(section.0)
                                                .font(.system(size: 13, weight: .semibold))
                                                .foregroundColor(.white)
                                            Text("\(section.2.count) " + (model.lang == .ru ? "подкатегорий" : "subcategories"))
                                                .font(.system(size: 10))
                                                .foregroundColor(.white.opacity(0.6))
                                        }
                                        Spacer()
                                        Image(systemName: expanded ? "chevron.up" : "chevron.down")
                                            .font(.system(size: 11, weight: .semibold))
                                            .foregroundColor(.white.opacity(0.75))
                                    }
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 12)
                                    .frame(maxWidth: .infinity)
                                    .background(
                                        LinearGradient(colors: categoryColors(section.0), startPoint: .leading, endPoint: .trailing)
                                    )
                                }
                                .buttonStyle(.plain)
                                .delayedHelp(section.0)

                                if expanded {
                                    VStack(spacing: 6) {
                                        ForEach(section.2, id: \.0) { item in
                                            Button(action: { model.loadCategory(item.0) }) {
                                                HStack(spacing: 10) {
                                                    if NSImage(systemSymbolName: item.2, accessibilityDescription: nil) != nil {
                                                        Image(systemName: item.2)
                                                            .font(.system(size: 12, weight: .medium))
                                                            .foregroundColor(.white.opacity(0.9))
                                                            .frame(width: 20)
                                                    } else {
                                                        Text(item.2)
                                                            .font(.system(size: 14))
                                                            .frame(width: 20)
                                                    }
                                                    Text(item.1)
                                                        .font(.system(size: 12, weight: .medium))
                                                        .foregroundColor(.white.opacity(0.92))
                                                    Spacer()
                                                    Image(systemName: "arrow.right")
                                                        .font(.system(size: 10, weight: .semibold))
                                                        .foregroundColor(.white.opacity(0.45))
                                                }
                                                .padding(.horizontal, 14)
                                                .padding(.vertical, 10)
                                                .frame(maxWidth: .infinity)
                                                .background(Color.white.opacity(0.06))
                                                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                                            }
                                            .buttonStyle(.plain)
                                            .delayedHelp(item.1)
                                        }
                                    }
                                    .padding(.horizontal, 12)
                                    .padding(.top, 8)
                                    .padding(.bottom, 10)
                                    .transition(.opacity.combined(with: .move(edge: .top)))
                                }
                            }
                            .background(Color.white.opacity(0.04))
                            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.white.opacity(0.08), lineWidth: 1))
                        }

                        let customKey = "Своя станция"
                        let customExpanded = expandedCategories.contains(customKey)
                        VStack(spacing: 0) {
                            Button(action: {
                                withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) {
                                    if customExpanded { expandedCategories.remove(customKey) }
                                    else { expandedCategories = [customKey] }
                                }
                            }) {
                                HStack(spacing: 12) {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 8).fill(Color.white.opacity(0.12))
                                        Image(systemName: "link.badge.plus")
                                            .font(.system(size: 14, weight: .medium))
                                            .foregroundColor(.white.opacity(0.95))
                                    }
                                    .frame(width: 34, height: 34)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(customKey)
                                            .font(.system(size: 13, weight: .semibold))
                                            .foregroundColor(.white)
                                        Text((model.lang == .ru ? "Вставьте свою ссылку на поток" : "Paste your stream link"))
                                            .font(.system(size: 10))
                                            .foregroundColor(.white.opacity(0.6))
                                    }
                                    Spacer()
                                    Image(systemName: customExpanded ? "chevron.up" : "chevron.down")
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundColor(.white.opacity(0.75))
                                }
                                .padding(.horizontal, 14)
                                .padding(.vertical, 12)
                                .frame(maxWidth: .infinity)
                                .background(
                                    LinearGradient(colors: [Color(red:0.18, green:0.36, blue:0.38), Color(red:0.12, green:0.22, blue:0.28)], startPoint: .leading, endPoint: .trailing)
                                )
                            }
                            .buttonStyle(.plain)

                            if customExpanded {
                                VStack(spacing: 8) {
                                    TextField("Название (необязательно)", text: $customStationName)
                                        .textFieldStyle(.plain)
                                        .font(.system(size: 11))
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 10).padding(.vertical, 8)
                                        .background(Color.white.opacity(0.08))
                                        .cornerRadius(8)
                                    TextField("URL потока (http/https)", text: $customStationURL)
                                        .textFieldStyle(.plain)
                                        .font(.system(size: 11))
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 10).padding(.vertical, 8)
                                        .background(Color.white.opacity(0.08))
                                        .cornerRadius(8)
                                    HStack(spacing: 8) {
                                        Button((model.lang == .ru ? "Воспроизвести" : "Play")) {
                                            let url = customStationURL.trimmingCharacters(in: .whitespacesAndNewlines)
                                            let name = customStationName.trimmingCharacters(in: .whitespacesAndNewlines)
                                            guard !url.isEmpty else { return }
                                            model.playCustomURL(name: name.isEmpty ? "Своя станция" : name, url: url)
                                        }
                                        .buttonStyle(.plain)
                                        .font(.system(size: 11, weight: .semibold))
                                        .foregroundColor(.white)
                                        .padding(.horizontal, 12).padding(.vertical, 7)
                                        .background(Color.white.opacity(0.14))
                                        .cornerRadius(8)

                                        Button((model.lang == .ru ? "В избранное" : "Add to favorites")) {
                                            let url = customStationURL.trimmingCharacters(in: .whitespacesAndNewlines)
                                            let name = customStationName.trimmingCharacters(in: .whitespacesAndNewlines)
                                            guard !url.isEmpty else { return }
                                            model.saveCustomFavorite(name: name.isEmpty ? "Своя станция" : name, url: url)
                                        }
                                        .buttonStyle(.plain)
                                        .font(.system(size: 11, weight: .medium))
                                        .foregroundColor(.white.opacity(0.85))
                                        .padding(.horizontal, 12).padding(.vertical, 7)
                                        .background(Color.white.opacity(0.08))
                                        .cornerRadius(8)
                                        Spacer()
                                    }
                                }
                                .padding(.horizontal, 12)
                                .padding(.top, 8)
                                .padding(.bottom, 10)
                                .transition(.opacity.combined(with: .move(edge: .top)))
                            }
                        }
                        .background(Color.white.opacity(0.04))
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Color.white.opacity(0.08), lineWidth: 1))
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                }
                .mask(edgeFadeMask)
            }
        }
    }

    private func categoryLabel(_ key: String) -> String {
        let map = [
            "music":"Музыка","pop":"Поп","rock":"Рок","jazz":"Джаз","classical":"Классика","electronic":"Электроника","hip hop":"Хип-хоп","metal":"Метал","blues":"Блюз","reggae":"Регги","country":"Кантри","soul rnb":"Соул и R&B",
            "chill lounge":"Спокойно","energy hits":"Энергия","focus music":"Фокус","sleep ambient":"Ночной","happy pop":"Весело","romantic music":"Романтика","workout music":"Тренировка","meditation":"Медитация",
            "60s music":"60-е","70s music":"70-е","80s radio":"80-е","90s radio":"90-е","2000s hits":"2000-е","2010s hits":"2010-е","oldies":"Ретро",
            "news":"Новости","talk":"Разговоры","sports":"Спорт","podcasts":"Подкасты","tech podcast":"Технологии","technology radio":"Технологии","science podcast":"Наука","business podcast":"Бизнес","comedy podcast":"Юмор","education podcast":"Образование","kids radio":"Детям","ethnic world music":"Этническая музыка",
            "world":"Мир","european radio":model.lang == .ru ? "Европа" : "Europe","american radio":model.lang == .ru ? "Америка" : "Americas","russian radio":model.lang == .ru ? "Россия" : "Russia","ukrainian radio":"Украина","belarusian radio":"Беларусь","kazakh radio":"Казахстан","polish radio":"Польша","british radio":"Великобритания","french radio":"Франция","german radio":"Германия","italian radio":"Италия","spanish radio":"Испания","portuguese radio":"Португалия","dutch radio":"Нидерланды","swedish radio":"Швеция","greek radio":"Греция","turkish radio":"Турция","israeli radio":"Израиль","usa radio":"США","canadian radio":"Канада","mexican radio":"Мексика","brazilian radio":"Бразилия","argentinian radio":"Аргентина","colombian radio":"Колумбия","chilean radio":"Чили","japanese radio":"Япония","korean radio":"Корея","chinese radio":"Китай","indian radio":"Индия","indonesian radio":"Индонезия","thai radio":"Таиланд","australian radio":"Австралия","new zealand radio":"Новая Зеландия","south african radio":"ЮАР","nigerian radio":"Нигерия","kenyan radio":"Кения","ghanaian radio":"Гана","moroccan radio":"Марокко","egyptian radio":"Египет",
            "local radio":"Рядом","moscow radio":"Москва","saint petersburg radio":"Санкт-Петербург","kyiv radio":"Киев","london radio":"Лондон","new york radio":"Нью-Йорк","berlin radio":"Берлин","paris radio":"Париж",
            "religious music":"Духовная музыка","gospel radio":"Госпел","culture podcast":"Культура","history podcast":"История","philosophy podcast":"Философия",
            "lofi radio":"Лоу-фай","ambient radio":"Эмбиент","acoustic radio":"Акустика","instrumental radio":"Инструментальная","indie radio":"Инди"
        ]
        return map[key] ?? key
    }

    private func categoryColors(_ key: String) -> [Color] {
        let palettes: [[Color]] = [
            [Color(red:0.20,green:0.45,blue:0.95), Color(red:0.45,green:0.25,blue:0.85)],
            [Color(red:0.95,green:0.35,blue:0.45), Color(red:0.95,green:0.55,blue:0.25)],
            [Color(red:0.15,green:0.65,blue:0.55), Color(red:0.20,green:0.45,blue:0.75)],
            [Color(red:0.55,green:0.35,blue:0.85), Color(red:0.25,green:0.25,blue:0.55)],
            [Color(red:0.90,green:0.55,blue:0.20), Color(red:0.75,green:0.30,blue:0.35)],
            [Color(red:0.20,green:0.60,blue:0.80), Color(red:0.15,green:0.35,blue:0.60)]
        ]
        let idx = abs(key.hashValue) % palettes.count
        return palettes[idx]
    }

    private func viewModeButton(icon: String, mode: Int, help: String) -> some View {
        let key = "mode\(mode)"
        let hovered = hoverHomeControl == key
        let active = homeMode == mode
        return Button(action: {
            withAnimation(.easeInOut(duration: 0.2)) { homeMode = mode }
            if mode == 1 {
                let playingId = !model.currentStationId.isEmpty ? model.currentStationId : model.currentPodcastId
                if !playingId.isEmpty, let idx = model.popular.firstIndex(where: { $0.id == playingId }) {
                    coverIndex = idx
                }
            }
        }) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .medium))
                .foregroundColor(active || hovered ? .white : .white.opacity(0.45))
                .frame(width: 24, height: 20)
                .background(active ? Color.white.opacity(0.14) : (hovered ? Color.white.opacity(0.08) : Color.clear))
                .cornerRadius(4)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { inside in hoverHomeControl = inside ? key : (hoverHomeControl == key ? nil : hoverHomeControl) }
        .delayedHelp(help)
    }

    private func currentHomeItems() -> [Station] {
        var items = model.homeRegion == "world" ? model.popular : model.homeRegionItems
        guard model.isShuffleAll else { return items }
        let pid = !model.currentStationId.isEmpty ? model.currentStationId : model.currentPodcastId
        guard !pid.isEmpty, !items.contains(where: { $0.id == pid }) else { return items }
        let pool = model.popular + model.favorites + model.recent + model.homeRegionItems + model.categoryItems + model.searchResults
        if let st = pool.first(where: { $0.id == pid }) { items.insert(st, at: 0) }
        return items
    }

    private func syncCoverToCurrentStation() {
        guard model.tab == .home, homeMode == 1 else { return }
        let items = currentHomeItems()
        let playingId = !model.currentStationId.isEmpty ? model.currentStationId : model.currentPodcastId
        guard !playingId.isEmpty, let idx = items.firstIndex(where: { $0.id == playingId }) else { return }
        guard idx != coverIndex else { return }
        withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) { coverIndex = idx }
    }

    private func bounceCover(_ id: String) {
        coverBounceID = id
        coverBounce = false
        coverShine = false
        withAnimation(.spring(response: 0.18, dampingFraction: 0.35)) { coverBounce = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
            withAnimation(.spring(response: 0.25, dampingFraction: 0.55)) { coverBounce = false }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
            withAnimation(.easeOut(duration: 0.4)) { coverShine = true }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { withAnimation(.easeOut(duration: 0.2)) { coverShine = false } }
    }

    @ViewBuilder
    private func podcastEpisodesPanel(_ pod: Station) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Divider().opacity(0.2)
            HStack {
                Text(pod.name).font(.system(size: 11, weight: .semibold)).foregroundColor(.white.opacity(0.85))
                Spacer()
                Button((model.lang == .ru ? "Закрыть" : "Close")) { model.expandedPodcast = "" }
                    .buttonStyle(.plain)
                    .font(.system(size: 10))
                    .foregroundColor(.white.opacity(0.55))
                    .delayedHelp((model.lang == .ru ? "Закрыть список выпусков" : "Close episodes list"))
            }
            .padding(.horizontal, 14).padding(.vertical, 8)
            if let eps = model.episodes[pod.id], !eps.isEmpty {
                ScrollView {
                    LazyVStack(spacing: 0) {
                        ForEach(eps) { ep in
                            let isCurrent = model.currentStationId == ep.id
                            Button(action: { model.playEpisode(ep, podcast: pod) }) {
                                HStack {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(ep.name).font(.system(size: 11)).foregroundColor(isCurrent ? Color(red: 0.72, green: 0.88, blue: 1.0) : .white).lineLimit(2)
                                        if !ep.sub.isEmpty { Text(ep.sub).font(.system(size: 9)).foregroundColor(.white.opacity(0.45)).lineLimit(1) }
                                    }
                                    Spacer()
                                    Image(systemName: isCurrent && model.isPlaying ? "pause.circle.fill" : "play.circle")
                                        .foregroundColor(isCurrent ? accent : .white.opacity(0.6))
                                }
                                .padding(.horizontal, 14).padding(.vertical, 8)
                            }
                            .buttonStyle(.plain)
                            Divider().opacity(0.1).padding(.leading, 14)
                        }
                    }
                }
                .frame(maxHeight: 180)
            } else {
                Text((model.lang == .ru ? "Загружаю выпуски..." : "Loading episodes...")).font(.system(size: 10)).foregroundColor(.white.opacity(0.45))
                    .padding(.horizontal, 14).padding(.vertical, 10)
            }
        }
        .background(Color.white.opacity(0.03))
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { _ in podcastPanelTapped = true })
    }

    private func coverFlow(_ items: [Station], height: CGFloat? = nil) -> some View {
        let count = items.count
        let idx = min(max(coverIndex, 0), max(count - 1, 0))
        let h = height ?? (isCompactLayout ? 178 : 218)
        return VStack(spacing: 0) {
            ZStack {
                ZStack {
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                        let d = i - idx
                        if abs(d) <= 4 {
                            coverCard(item: item, offset: d)
                                .zIndex(Double(10 - abs(d)))
                                .onTapGesture {
                                    bounceCover(item.id)
                                    if d == 0 { model.select(item) }
                                    else { withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) { coverIndex = i } }
                                }
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .frame(height: h)
                .clipped()
                .contentShape(Rectangle())
                .overlay(CoverFlowScrollCatcher(
                    onLeft: { if coverIndex > 0 { withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) { coverIndex -= 1 } } },
                    onRight: { if coverIndex < items.count - 1 { withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) { coverIndex += 1 } } }
                ))
                .gesture(
                    DragGesture(minimumDistance: 20)
                        .onEnded { value in
                            let w = value.translation.width
                            if w < -40, idx < count - 1 {
                                withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) { coverIndex = idx + 1 }
                            } else if w > 40, idx > 0 {
                                withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) { coverIndex = idx - 1 }
                            }
                        }
                )

                HStack {
                    Button(action: { if idx > 0 { withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) { coverIndex = idx - 1 } } }) {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(.white.opacity(idx > 0 ? 0.9 : 0.18))
                            .frame(width: 28, height: 52)
                            .background(Color.black.opacity(0.22))
                            .cornerRadius(8)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(idx <= 0)
                    .delayedHelp((model.lang == .ru ? "Назад" : "Back"))
                    .padding(.leading, 4)

                    Spacer()

                    Button(action: { if idx < count - 1 { withAnimation(.spring(response: 0.32, dampingFraction: 0.82)) { coverIndex = idx + 1 } } }) {
                        Image(systemName: "chevron.right")
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(.white.opacity(idx < count - 1 ? 0.9 : 0.18))
                            .frame(width: 28, height: 52)
                            .background(Color.black.opacity(0.22))
                            .cornerRadius(8)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(idx >= count - 1)
                    .delayedHelp((model.lang == .ru ? "Вперёд" : "Forward"))
                    .padding(.trailing, 4)
                }
                .padding(.horizontal, 2)
            }
            .frame(height: isCompactLayout ? 178 : 218)

            if count > 0 {
                let item = items[idx]
                Text(item.name)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundColor(.white.opacity(0.92))
                    .lineLimit(1)
                    .padding(.top, -28)
                Text(item.isPodcast ? (model.lang == .ru ? "Подкаст" : "Podcast") : (model.lang == .ru ? "Станция" : "Station"))
                    .font(.system(size: 10))
                    .foregroundColor(.white.opacity(0.5))
                    .padding(.top, -4)
                    .padding(.bottom, 8)
            }
        }
    }

    private func wavefaveLogoPlaceholder(fontSize: CGFloat = 14) -> some View {
        HStack(spacing: max(0.5, fontSize * 0.06)) {
            ForEach(Array("WAVEFAVE".enumerated()), id: \.offset) { i, ch in
                let colors: [Color] = [
                    .white, .white, .white, .white,
                    Color(red: 1.0, green: 0.45, blue: 0.45),
                    Color(red: 1.0, green: 0.78, blue: 0.30),
                    Color(red: 0.45, green: 0.90, blue: 0.55),
                    Color(red: 0.55, green: 0.72, blue: 1.0),
                ]
                Text(String(ch))
                    .font(.system(size: fontSize, weight: .bold, design: .rounded))
                    .foregroundColor(colors[i % colors.count].opacity(0.85))
            }
        }
    }

    private func coverCard(item: Station, offset: Int) -> some View {
        let absOff = abs(offset)
        let step1: CGFloat = 155
        let step2: CGFloat = 275
        let x: CGFloat = offset == 0 ? 0 : (absOff == 1 ? (offset > 0 ? step1 : -step1) : (offset > 0 ? step2 : -step2))
        let scale = offset == 0 ? 1.0 : (absOff == 1 ? 0.82 : 0.72)
        let rot = offset == 0 ? 0.0 : (offset > 0 ? (absOff == 1 ? -62.0 : -66.0) : (absOff == 1 ? 62.0 : 66.0))
        let y = CGFloat(absOff) * 2
        let opacity = offset == 0 ? 1.0 : (absOff == 1 ? 0.9 : 0.55)
        let bouncing = coverBounceID == item.id && coverBounce
        let shining = coverBounceID == item.id && coverShine
        return VStack(spacing: 0) {
            ZStack {
                Group {
                    if let img = model.stationImages[item.id] {
                        Image(nsImage: img).resizable().scaledToFill()
                    } else {
                        LinearGradient(colors: [Color(red:0.14,green:0.15,blue:0.22), Color(red:0.22,green:0.16,blue:0.26)], startPoint: .topLeading, endPoint: .bottomTrailing)
                            .overlay(wavefaveLogoPlaceholder(fontSize: 16))
                    }
                }
                .frame(width: 170, height: 136)
                .clipped()
                if shining {
                    LinearGradient(colors: [.clear, Color.white.opacity(0.55), .clear], startPoint: .topLeading, endPoint: .bottomTrailing)
                        .blendMode(.screen)
                        .transition(.opacity)
                }
            }
            .frame(width: 170, height: 136)
            .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 4, style: .continuous).stroke(Color.white.opacity(0.18), lineWidth: 0.5))
            .shadow(color: .black.opacity(offset == 0 ? 0.45 : 0.25), radius: offset == 0 ? 14 : 6, y: offset == 0 ? 10 : 4)

            // Reflection
            ZStack {
                Group {
                    if let img = model.stationImages[item.id] {
                        Image(nsImage: img).resizable().scaledToFill()
                    } else {
                        LinearGradient(colors: [Color(red:0.22,green:0.24,blue:0.40), Color(red:0.42,green:0.22,blue:0.45)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    }
                }
                .frame(width: 170, height: 136)
                .clipped()
                .scaleEffect(y: -1)
                .frame(width: 170, height: 42, alignment: .top)
                .clipped()
                .mask(LinearGradient(colors: [Color.white.opacity(0.22), Color.clear], startPoint: .top, endPoint: .bottom))
            }
            .frame(width: 170, height: 42)
            .opacity(0.7)
        }
        .scaleEffect(scale * (bouncing ? 1.04 : 1.0))
        .rotation3DEffect(.degrees(rot), axis: (x: 0, y: 1, z: 0), anchor: offset == 0 ? .center : (offset > 0 ? .leading : .trailing), perspective: 0.55)
        .offset(x: x, y: y)
        .opacity(opacity)
        .brightness(offset == 0 ? 0 : -0.10 * Double(absOff))
        .blur(radius: offset == 0 ? 0 : CGFloat(absOff) * 1.4)
        .onAppear { model.loadImage(for: item.id, urlHint: item.image) }
    }

    private func homeGrid(_ items: [Station]) -> some View {
        let cols = [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
        return ScrollView {
            LazyVGrid(columns: cols, spacing: 10) {
                ForEach(items) { item in
                    let hovered = hoveredHomeStationId == item.id
                    let shimmering = shimmerHomeStationId == item.id
                    Button(action: {
                        shimmerHomeStationId = item.id
                        withAnimation(.easeOut(duration: 0.7)) { }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
                            if shimmerHomeStationId == item.id { shimmerHomeStationId = "" }
                        }
                        model.select(item)
                    }) {
                        ZStack(alignment: .bottomLeading) {
                            Group {
                                if let img = model.stationImages[item.id] {
                                    Image(nsImage: img).resizable().scaledToFill()
                                } else {
                                    LinearGradient(colors: [Color(red:0.12,green:0.16,blue:0.28), Color(red:0.20,green:0.12,blue:0.30)], startPoint: .topLeading, endPoint: .bottomTrailing)
                                        .overlay(wavefaveLogoPlaceholder(fontSize: 11))
                                }
                            }
                            .frame(minWidth: 0, maxWidth: .infinity, minHeight: 120, maxHeight: 120)
                            .clipped()
                            LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .center, endPoint: .bottom)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name)
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(.white)
                                    .lineLimit(2)
                                Text(item.isPodcast ? (model.lang == .ru ? "Подкаст" : "Podcast") : (model.lang == .ru ? "Станция" : "Station"))
                                    .font(.system(size: 9))
                                    .foregroundColor(.white.opacity(0.75))
                                    .lineLimit(1)
                            }
                            .padding(10)
                            if shimmering {
                                ShimmerOverlay()
                                    .allowsHitTesting(false)
                            }
                        }
                        .frame(minWidth: 0, maxWidth: .infinity)
                        .clipped()
                        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.white.opacity(hovered ? 0.22 : 0.08), lineWidth: hovered ? 1.2 : 1))
                        .shadow(color: .black.opacity(hovered ? 0.38 : 0.28), radius: hovered ? 10 : 5, x: 0, y: hovered ? 6 : 3)
                        .scaleEffect(hovered ? 1.03 : 1.0)
                        .animation(.easeOut(duration: 0.16), value: hovered)
                    }
                    .buttonStyle(.plain)
                    .onHover { hoveredHomeStationId = $0 ? item.id : (hoveredHomeStationId == item.id ? "" : hoveredHomeStationId) }
                    .delayedHelp(item.name)
                    .onAppear { model.loadImage(for: item.id, urlHint: item.image) }
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
    }

    private func stationScroll(_ items: [Station]) -> some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(items) { item in
                    stationRow(item)
                    if item.isPodcast && model.expandedPodcast == item.id {
                        episodeBlock(for: item)
                    }
                }
            }
            .padding(.vertical, 4)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func stationRow(_ item: Station) -> some View {
        let active = model.currentStationId == item.id || (item.isPodcast && model.currentPodcastId == item.id)
        let isPodcast = item.isPodcast
        return VStack(spacing: 0) {
            HStack(spacing: 8) {
                Button { model.select(item) } label: {
                    HStack(spacing: 8) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 2).fill(active ? accent.opacity(0.35) : Color.white.opacity(0.10))
                            if let img = model.stationImages[item.id] {
                                Image(nsImage: img).resizable().scaledToFill().frame(width: 36, height: 36).clipped()
                            } else if active, let art = model.currentArt {
                                Image(nsImage: art).resizable().scaledToFill().frame(width: 36, height: 36).clipped()
                            } else {
                                wavefaveLogoPlaceholder(fontSize: 5)
                            }
                        }
                        .frame(width: 36, height: 36)
                        .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color.white.opacity(0.10), lineWidth: 0.5))

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 4) {
                                Text(item.name)
                                    .font(.system(size: 11, weight: .bold))
                                    .foregroundColor(active ? Color(red: 0.72, green: 0.88, blue: 1.0) : .white)
                                    .lineLimit(1)
                                let r = model.rating(for: item.id)
                                if r > 0 {
                                    HStack(spacing: 1) {
                                        ForEach(1...7, id: \.self) { i in
                                            Image(systemName: i <= r ? "star.fill" : "star")
                                                .font(.system(size: 7))
                                                .foregroundColor(i <= r ? Color.yellow.opacity(0.9) : Color.white.opacity(0.15))
                                        }
                                    }
                                }
                            }
                            Text(isPodcast ? (model.lang == .ru ? "Подкаст" : "Podcast") : (active && !model.currentSubtitle.isEmpty ? ((model.currentSubtitle == "Станция" || model.currentSubtitle == "Station") ? (model.lang == .ru ? "Станция" : "Station") : model.currentSubtitle) : (model.lang == .ru ? "Радиостанция" : "Radio station")))
                                .font(.system(size: 10))
                                .foregroundColor(active ? Color(red: 0.62, green: 0.84, blue: 1.0) : .white.opacity(0.6))
                                .lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)

                if isPodcast {
                    Button { model.togglePodcast(item) } label: {
                        Image(systemName: model.expandedPodcast == item.id ? "chevron.up" : "chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(.white.opacity(0.55))
                            .frame(width: 24, height: 24)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
                Button { model.toggleFavorite(item) } label: {
                    Image(systemName: model.isFavorite(item.id) ? "heart.fill" : "heart")
                        .font(.system(size: 11))
                        .foregroundColor(model.isFavorite(item.id) ? .pink.opacity(0.9) : .white.opacity(0.35))
                        .frame(width: 20, height: 20)
                }
                .buttonStyle(.plain)
                .padding(.trailing, 6)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(active ? Color.white.opacity(0.04) : Color.clear)
        }
        .onAppear { model.loadImage(for: item.id, urlHint: item.image) }
    }

    private func episodeBlock(for podcast: Station) -> some View {
        let eps = model.episodes[podcast.id] ?? []
        return VStack(spacing: 0) {
            if eps.isEmpty {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.mini).scaleEffect(0.7)
                    Text((model.lang == .ru ? "Загружаю выпуски..." : "Loading episodes...")).font(.system(size: 10)).foregroundColor(.white.opacity(0.45))
                    Spacer()
                }
                .padding(.horizontal, 20).padding(.vertical, 8)
            } else {
                ForEach(eps) { ep in
                    let isCurrent = model.currentStationId == ep.id
                    Button {
                        podcastPanelTapped = true
                        model.playEpisode(ep, podcast: podcast)
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: isCurrent && model.isPlaying ? "pause.circle.fill" : "play.circle")
                                .font(.system(size: 11))
                                .foregroundColor(isCurrent ? accent : .white.opacity(0.5))
                                .frame(width: 14)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(ep.name).font(.system(size: 10)).foregroundColor(isCurrent ? Color(red: 0.72, green: 0.88, blue: 1.0) : .white.opacity(0.85)).lineLimit(1)
                                if !ep.sub.isEmpty { Text(ep.sub).font(.system(size: 9)).foregroundColor(.white.opacity(0.45)).lineLimit(1) }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 20).padding(.vertical, 4)
                        .background(isCurrent ? Color.white.opacity(0.05) : Color.clear)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .contentShape(Rectangle())
        .simultaneousGesture(TapGesture().onEnded { _ in podcastPanelTapped = true })
    }

    private func formatTime(_ seconds: Double) -> String {
        guard seconds.isFinite && seconds >= 0 else { return "0:00:00" }
        let total = Int(seconds)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%d:%02d", m, s)
    }

    private var miniVolumePercentText: String { "\(Int((model.muted ? 0 : model.volume) * 100))%" }

    @ViewBuilder
    private func miniVolumeControls() -> some View {
        Button { model.toggleMute() } label: {
            Image(systemName: model.muted || model.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                .font(.system(size: 11)).foregroundColor(.white.opacity(0.6))
                .frame(width: 20, height: 20)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .delayedHelp(model.muted ? "Включить звук" : "Выключить звук")
        MiniVolumeSlider(value: Binding(get: { model.muted ? 0 : model.volume }, set: { model.setVolume($0) }))
            .frame(width: 35, height: 10)
        Text(miniVolumePercentText)
            .font(.system(size: 9, design: .monospaced)).foregroundColor(.white.opacity(0.45)).frame(width: 30, alignment: .trailing)
    }

    private var miniView: some View {
        VStack(spacing: 0) {
            // Обложка квадратная в центре
            ZStack {
                Color.black
                if let art = model.currentArt ?? model.stationImages[model.currentStationId] ?? model.stationImages[model.currentPodcastId] {
                    Image(nsImage: art).resizable().scaledToFill()
                } else {
                    LinearGradient(colors: [Color.white.opacity(0.10), Color.white.opacity(0.04)], startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: "music.note").font(.system(size: 34)).foregroundColor(.white.opacity(0.30))
                }
            }
            .frame(width: 160, height: 160)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .shadow(color: .black.opacity(0.6), radius: 10, y: 6)
            .padding(.top, 14).padding(.bottom, 8)

            VStack(spacing: 2) {
                Text(model.currentTitle.isEmpty ? "WAVEFAVE" : model.currentTitle)
                    .font(.system(size: 13, weight: .semibold)).foregroundColor(.white).lineLimit(2).multilineTextAlignment(.center)
                Text((model.currentSubtitle.isEmpty ? (model.lang == .ru ? "Готово к воспроизведению" : "Ready to play") : (model.currentSubtitle == "Станция" || model.currentSubtitle == "Station") ? (model.lang == .ru ? "Станция" : "Station") : (model.currentSubtitle == "Подкаст" || model.currentSubtitle == "Podcast") ? (model.lang == .ru ? "Подкаст" : "Podcast") : model.currentSubtitle))
                    .font(.system(size: 10)).foregroundColor(.white.opacity(0.55)).lineLimit(1).multilineTextAlignment(.center)
            }
            .padding(.horizontal, 10)

            if model.isPlaying || !model.currentStationId.isEmpty || !model.currentPodcastId.isEmpty {
                let live = model.isPlaying
                HStack(spacing: 5) {
                    Circle()
                        .fill(live ? Color.green : Color.red)
                        .frame(width: 6, height: 6)
                        .shadow(color: (live ? Color.green : Color.red).opacity(liveDotPulse ? 0.9 : 0.25), radius: liveDotPulse ? 5 : 1)
                        .scaleEffect(liveDotPulse ? 1.15 : 0.9)
                    Text(live ? (model.lang == .ru ? "В эфире" : "On air") : (model.lang == .ru ? "Не в эфире" : "Off air"))
                        .font(.system(size: 10, weight: .medium))
                        .foregroundColor(.white.opacity(0.65))
                }
                .padding(.top, 2)
                .padding(.leading, 18)
            }

            if model.duration > 0 || !model.currentPodcastId.isEmpty || model.currentStationId.hasPrefix("t") {
                VStack(spacing: 3) {
                    if model.duration > 0 {
                        Slider(value: Binding(get: { model.currentTime }, set: { model.seek(to: $0) }), in: 0...max(model.duration, 1))
                            .controlSize(.mini)
                            .background(ScrollWheelCatcher { delta in
                                let step = max(model.duration, 60) * Double(delta)
                                model.seek(to: min(max(0, model.currentTime + step), model.duration))
                            })
                    } else {
                        ProgressView(value: max(0, model.currentTime), total: max(model.currentTime + 30, 60))
                            .controlSize(.mini)
                    }
                    HStack {
                        Text(formatTime(model.currentTime)).font(.system(size: 9, design: .monospaced)).foregroundColor(.white.opacity(0.55))
                        Spacer()
                        Text(model.duration > 0 ? formatTime(model.duration) : "--:--").font(.system(size: 9, design: .monospaced)).foregroundColor(.white.opacity(0.55))
                    }
                }
                .padding(.leading, 14).padding(.trailing, 35).padding(.top, 8).padding(.bottom, 6)
            } else if !model.currentStationId.isEmpty {
                VStack(spacing: 3) {
                    ZStack(alignment: .leading) {
                        Capsule()
                            .fill(Color.white.opacity(0.10))
                            .frame(height: 4)
                        Capsule()
                            .fill(
                                LinearGradient(
                                    colors: [Color(red: 1.0, green: 0.90, blue: 0.35), Color(red: 1.0, green: 0.72, blue: 0.15)],
                                    startPoint: .leading, endPoint: .trailing
                                )
                            )
                            .frame(height: 4)
                            .shadow(color: Color(red: 1.0, green: 0.85, blue: 0.2).opacity(liveGlow ? 1.0 : 0.55), radius: liveGlow ? 10 : 5)
                            .shadow(color: Color(red: 1.0, green: 0.75, blue: 0.1).opacity(liveGlow ? 0.8 : 0.35), radius: liveGlow ? 18 : 9)
                            .shadow(color: Color(red: 1.0, green: 0.65, blue: 0.0).opacity(liveGlow ? 0.45 : 0.2), radius: liveGlow ? 24 : 12)
                    }
                    HStack(spacing: 4) {
                        Image(systemName: "dot.radiowaves.left.and.right")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundColor(Color(red: 1.0, green: 0.84, blue: 0.35).opacity(liveGlow ? 1.0 : 0.7))
                        Text("LIVE")
                            .font(.system(size: 9, weight: .bold, design: .rounded))
                            .foregroundColor(Color(red: 1.0, green: 0.84, blue: 0.35).opacity(0.95))
                        Spacer()
                    }
                }
                .padding(.leading, 14).padding(.trailing, 28).padding(.top, 8).padding(.bottom, 6)
                .onAppear {
                    liveGlow = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                        withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: true)) { liveGlow = true }
                    }
                }
            }

            HStack(spacing: 14) {
                Button { model.playPreviousEpisode() } label: {
                    Image(systemName: "backward.end.fill").font(.system(size: 12)).foregroundColor(.white.opacity(!model.queue.isEmpty && model.queueIndex > 0 ? 0.85 : 0.3)).frame(width: 24, height: 24)
                }.buttonStyle(.plain).disabled(model.queue.isEmpty || model.queueIndex <= 0).delayedHelp((model.lang == .ru ? "Предыдущий" : "Previous"))

                Button { model.togglePlay() } label: {
                    Image(systemName: (model.isPlaying && !model.isLiveRadio) ? "pause.fill" : "play.fill")
                        .font(.system(size: 18))
                        .foregroundColor(.white.opacity(model.isPlaying && model.isLiveRadio ? 0.3 : 1.0))
                        .frame(width: 30, height: 30)
                }
                .buttonStyle(.plain)
                .disabled(model.isPlaying && model.isLiveRadio)
                .delayedHelp(model.isPlaying ? (model.isLiveRadio ? (model.lang == .ru ? "Прямой эфир" : "Live") : (model.lang == .ru ? "Пауза" : "Pause")) : (model.lang == .ru ? "Воспроизвести" : "Play"))

                Button { model.playNextEpisode() } label: {
                    Image(systemName: "forward.end.fill").font(.system(size: 12)).foregroundColor(.white.opacity(!model.queue.isEmpty && model.queueIndex + 1 < model.queue.count ? 0.85 : 0.3)).frame(width: 24, height: 24)
                }.buttonStyle(.plain).disabled(model.queue.isEmpty || model.queueIndex + 1 >= model.queue.count).delayedHelp((model.lang == .ru ? "Следующий" : "Next"))

                Button { model.stop() } label: {
                    Image(systemName: "stop.fill").font(.system(size: 11)).foregroundColor(.white.opacity(model.hasPlayer || model.isPlaying ? 0.85 : 0.35)).frame(width: 24, height: 24)
                }.buttonStyle(.plain).delayedHelp((model.lang == .ru ? "Стоп" : "Stop"))

                if model.isPlaying && model.bufferPercent < 100 {
                    Text((model.lang == .ru ? "буфер \(model.bufferPercent)%" : "buffer \(model.bufferPercent)%"))
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundColor(model.isBuffering ? Color.orange.opacity(0.9) : .white.opacity(0.45))
                        .frame(width: 62, alignment: .trailing)
                        .delayedHelp((model.lang == .ru ? "Буферизация" : "Buffering"))
                }

                Button { model.toggleShuffleAll() } label: {
                    Image(systemName: "tornado")
                        .font(.system(size: 12))
                        .foregroundColor(model.isShuffleAll ? Color(red: 1.0, green: 0.84, blue: 0.0) : .white.opacity(0.35))
                        .shadow(color: model.isShuffleAll ? Color(red: 1.0, green: 0.84, blue: 0.0).opacity(0.8) : .clear, radius: 4)
                        .frame(width: 24, height: 24)
                }.buttonStyle(.plain).delayedHelp(model.isShuffleAll ? (model.lang == .ru ? "Все станции: вкл" : "All stations: on") : (model.lang == .ru ? "Все станции" : "All stations"))

                Button { model.toggleShuffle() } label: {
                    Image(systemName: "shuffle").font(.system(size: 12)).foregroundColor(model.isShuffle ? .white.opacity(0.9) : .white.opacity(0.35)).frame(width: 24, height: 24)
                }.buttonStyle(.plain).delayedHelp(model.isShuffle ? "Перемешивание: вкл" : "Перемешивание")

                Spacer()
                miniVolumeControls()
            }
            .padding(.horizontal, 14)

            Button(action: { model.miniMode = false }) {
                Image(systemName: "arrow.up.left.and.arrow.down.right")
                    .font(.system(size: 10)).foregroundColor(.white.opacity(0.7)).frame(width: 20, height: 20)
            }.buttonStyle(.plain).delayedHelp((model.lang == .ru ? "Развернуть" : "Expand"))
            .padding(.top, 4).padding(.bottom, 12)

        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.opacity(0.28))
    }


    private func hero(compact: Bool) -> some View {
        HStack(alignment: .center, spacing: compact ? 20 : 28) {
            VStack(alignment: .leading, spacing: 2) {
                let id = model.currentStationId.isEmpty ? model.currentPodcastId : model.currentStationId
                let active = !id.isEmpty && model.message != "Не удалось воспроизвести поток"
                if model.tab == .home {
                    CassetteArtView(art: model.currentArt ?? model.stationImages[model.currentStationId], spinning: model.isPlaying)
                        .frame(width: compact ? 128 : 168, height: compact ? 82 : 106)
                }
                HStack(spacing: 10) {
                    HStack(spacing: 3) {
                        ForEach(1...7, id: \.self) { i in
                            let saved = model.rating(for: id)
                            let shown = (hoverRating > 0 && active) ? hoverRating : saved
                            Button {
                                let savedNow = model.rating(for: id)
                                guard active else { return }
                                if i == savedNow { model.setRating(0, for: id); hoverRating = 0 }
                                else { model.setRating(i, for: id) }
                            } label: {
                                Image(systemName: i <= shown ? "star.fill" : "star")
                                    .font(.system(size: compact ? 11 : 12))
                                    .foregroundColor(!active ? Color.white.opacity(0.15) : (i <= shown ? Color.yellow.opacity(0.95) : Color.white.opacity(0.25)))
                                    .frame(width: 16, height: 16)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .onHover { inside in
                                guard active else { return }
                                hoverRating = inside ? i : (hoverRating == i ? 0 : hoverRating)
                            }
                        }
                    }
                    .onHover { inside in if !inside { hoverRating = 0 } }
                    let favActive = (!model.currentStationId.isEmpty || !model.currentPodcastId.isEmpty) && model.message != "Не удалось воспроизвести поток"
                    let favId = model.currentStationId.isEmpty ? model.currentPodcastId : model.currentStationId
                    let isFav = favActive ? model.isFavorite(favId) : false
                    Button {
                        guard favActive else { return }
                        let st = model.popular.first(where:{ $0.id==favId })
                            ?? model.recent.first(where:{ $0.id==favId })
                            ?? model.favorites.first(where:{ $0.id==favId })
                            ?? model.searchResults.first(where:{ $0.id==favId })
                            ?? Station(id: favId, name: model.currentTitle, image: "", type: favId.hasPrefix("p") ? "podcast" : "station")
                        model.toggleFavorite(st)
                        favSparkle = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { favSparkle = false }
                    } label: {
                        ZStack {
                            if favSparkle {
                                ForEach(0..<8, id: \.self) { i in
                                    let angle = Double(i) * .pi / 4
                                    Circle().fill(Color.pink.opacity(0.9)).frame(width: 2, height: 2)
                                        .offset(x: cos(angle) * 8, y: sin(angle) * 8)
                                }
                            }
                            Image(systemName: isFav ? "heart.fill" : "heart")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(!favActive ? Color.white.opacity(0.2) : (isFav ? Color.pink : Color.white.opacity(0.55)))
                                .scaleEffect(favHover && favActive ? 1.12 : 1.0)
                        }
                        .frame(width: 16, height: 16)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(!favActive)
                    .onHover { favHover = $0 }
                    .offset(y: 1)
                    .delayedHelp(isFav ? "Убрать из избранного" : "В избранное")
                }
                .frame(width: compact ? 128 : 168)
                .padding(.top, 6)
                if !model.currentTrackInfo.isEmpty {
                    MarqueeText(
                        text: model.currentTrackInfo,
                        font: .system(size: compact ? 9 : 10),
                        color: .white.opacity(0.72)
                    )
                    .frame(width: compact ? 128 : 168, height: compact ? 12 : 14)
                    .padding(.top, 3)
                }
            }

            VStack(alignment: .leading, spacing: compact ? 3 : 4) {
                MarqueeText(
                    text: model.currentTitle.isEmpty ? (model.lang == .ru ? "Выберите станцию или подкаст" : "Choose a station or podcast") : model.currentTitle,
                    font: .system(size: compact ? 14 : 16, weight: .bold),
                    color: .white,
                    edgeFade: true
                )
                    .frame(height: compact ? 18 : 20)
                    .padding(.top, compact ? 4 : 6)
                    .padding(.leading, 18)
                Text((model.currentSubtitle.isEmpty ? (model.lang == .ru ? "Готово к воспроизведению" : "Ready to play") : (model.currentSubtitle == "Станция" || model.currentSubtitle == "Station") ? (model.lang == .ru ? "Станция" : "Station") : (model.currentSubtitle == "Подкаст" || model.currentSubtitle == "Podcast") ? (model.lang == .ru ? "Подкаст" : "Podcast") : model.currentSubtitle))
                    .font(.system(size: compact ? 10 : 11))
                    .foregroundColor(.white.opacity(0.58))
                    .lineLimit(compact ? 1 : 2)
                    .padding(.top, -2)
                    .padding(.leading, 18)
                if !model.currentFacts.isEmpty || !model.currentFactsOriginal.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 4) {
                            Button(action: { model.prevFact() }) {
                                Image(systemName: "chevron.left")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundColor(.white.opacity(0.55))
                                    .frame(width: 14, height: 20)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .delayedHelp((model.lang == .ru ? "Предыдущий факт" : "Previous fact"))

                            ThinScrollText(text: model.currentFactText(original: model.lang == .en ? true : model.showFactsOriginal), fontSize: compact ? 9 : 10)
                                .id("\(model.factIndex)-\(model.showFactsOriginal)-\(model.lang.rawValue)")
                                .transition(.asymmetric(
                                    insertion: .move(edge: model.factDirection > 0 ? .trailing : .leading).combined(with: .opacity),
                                    removal: .move(edge: model.factDirection > 0 ? .leading : .trailing).combined(with: .opacity)
                                ))
                                .frame(maxHeight: compact ? 56 : 80)
                                .mask(
                                    VStack(spacing: 0) {
                                        LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 4)
                                        Rectangle().fill(.black)
                                        LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 4)
                                    }
                                )

                            Button(action: { model.nextFact() }) {
                                Image(systemName: "chevron.right")
                                    .font(.system(size: 9, weight: .semibold))
                                    .foregroundColor(.white.opacity(0.55))
                                    .frame(width: 14, height: 20)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .delayedHelp((model.lang == .ru ? "Следующий факт" : "Next fact"))
                        }
                        HStack {
                            if model.isPlaying || !model.currentStationId.isEmpty || !model.currentPodcastId.isEmpty {
                                let live = model.isPlaying
                                HStack(spacing: 5) {
                                    Circle()
                                        .fill(live ? Color.green : Color.red)
                                        .frame(width: 6, height: 6)
                                        .shadow(color: (live ? Color.green : Color.red).opacity(liveDotPulse ? 0.9 : 0.25), radius: liveDotPulse ? 5 : 1)
                                        .scaleEffect(liveDotPulse ? 1.15 : 0.9)
                                    Text(live ? (model.lang == .ru ? "В эфире" : "On air") : (model.lang == .ru ? "Не в эфире" : "Off air"))
                                        .font(.system(size: 10, weight: .medium))
                                        .foregroundColor(.white.opacity(0.65))
                                }
                                .padding(.leading, 18)
                                .onAppear {
                                    liveDotPulse = false
                                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                                        withAnimation(.easeInOut(duration: 0.8).repeatForever(autoreverses: true)) { liveDotPulse = true }
                                    }
                                }
                                .onDisappear { liveDotPulse = false }
                            }
                            if model.lang == .ru {
                                Color.clear.frame(width: 12)
                                Button(action: { model.showFactsOriginal.toggle() }) {
                                    HStack(spacing: 4) {
                                        Text(model.showFactsOriginal ? (model.lang == .ru ? "Перевести" : "Translate") : (model.lang == .ru ? "Оригинал" : "Original"))
                                            .font(.system(size: 9, weight: .medium))
                                        Image(systemName: "translate")
                                            .font(.system(size: 9))
                                    }
                                    .foregroundColor(.white.opacity(0.55))
                                }
                                .buttonStyle(.plain)
                                .delayedHelp(model.showFactsOriginal ? (model.lang == .ru ? "Перевести" : "Translate") : (model.lang == .ru ? "Оригинал" : "Original"))
                            }
                        }
                    }
                    .onHover { model.factsHovering = $0 }
                } else if !model.currentInfo.isEmpty {
                    let parts = model.currentInfo.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }
                    let country = parts.count > 1 ? parts.last! : ""
                    if !country.isEmpty {
                        Text((model.lang == .ru ? "Страна/место: \(country)" : "Country/place: \(country)"))
                            .font(.system(size: compact ? 9 : 10))
                            .foregroundColor(.white.opacity(0.48))
                            .lineLimit(1)
                    }
                    Text(model.currentInfo)
                        .font(.system(size: compact ? 9 : 10))
                        .foregroundColor(.white.opacity(0.42))
                        .lineLimit(compact ? 1 : 2)
                }
               
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, compact ? 14 : 20)
        .frame(height: compact ? 126 : 168)
    }

    private var playerBar: some View {
        VStack(spacing: 6) {
            if !model.message.isEmpty {
                Text(model.message)
                    .font(.system(size: 10))
                    .foregroundColor(.orange)
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            HStack(spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 2).fill(Color.white.opacity(0.08))
                    if let art = model.currentArt ?? model.stationImages[model.currentStationId] {
                        Image(nsImage: art).resizable().scaledToFill().frame(width: 44, height: 44).clipped()
                    } else {
                        Image(systemName: "music.note").font(.system(size: 16)).foregroundColor(.white.opacity(0.5))
                    }
                }
                .frame(width: 44, height: 44)
                .overlay(RoundedRectangle(cornerRadius: 2).stroke(Color.white.opacity(0.10), lineWidth: 0.5))

                VStack(alignment: .leading, spacing: 2) {
                    MarqueeText(
                        text: model.currentTitle.isEmpty ? "Ничего не играет" : model.currentTitle,
                        font: .system(size: 11, weight: .bold),
                        color: .white,
                        edgeFade: true
                    )
                    .frame(height: 14)
                    Text(model.currentSubtitle.isEmpty ? " " : ((model.currentSubtitle == "Станция" || model.currentSubtitle == "Station") ? (model.lang == .ru ? "Станция" : "Station") : model.currentSubtitle))
                        .font(.system(size: 10)).foregroundColor(.white.opacity(0.5)).lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 8)
                HStack(spacing: 4) {
                    Button { model.toggleShuffleAll() } label: {
                        Image(systemName: "tornado")
                            .font(.system(size: 11))
                            .foregroundColor(model.isShuffleAll ? Color(red: 1.0, green: 0.84, blue: 0.0) : .white.opacity(0.45))
                            .shadow(color: model.isShuffleAll ? Color(red: 1.0, green: 0.84, blue: 0.0).opacity(0.8) : .clear, radius: 4)
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.plain)
                    .delayedHelp(model.isShuffleAll ? (model.lang == .ru ? "Все станции: вкл" : "All stations: on") : (model.lang == .ru ? "Все станции" : "All stations"))

                    Button { model.toggleShuffle() } label: {
                        Image(systemName: "shuffle")
                            .font(.system(size: 11))
                            .foregroundColor(.white.opacity(model.isShuffle ? 0.9 : 0.45))
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.plain)
                    .delayedHelp(model.isShuffle ? "Перемешивание: вкл" : "Перемешивание")

                    Button { model.playPreviousStation() } label: {
                        Image(systemName: "backward.end.fill")
                            .font(.system(size: 10))
                            .foregroundColor(.white.opacity(0.85))
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.plain)
                    .delayedHelp((model.lang == .ru ? "Предыдущая станция" : "Previous station"))

                    Button { model.togglePlay() } label: {
                        Image(systemName: (model.isPlaying && !model.isLiveRadio) ? "pause.fill" : "play.fill")
                            .font(.system(size: 14))
                            .foregroundColor(.white.opacity(model.isPlaying && model.isLiveRadio ? 0.3 : 1.0))
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(model.isPlaying && model.isLiveRadio)
                    .delayedHelp(model.isPlaying ? (model.isLiveRadio ? (model.lang == .ru ? "Прямой эфир" : "Live") : (model.lang == .ru ? "Пауза" : "Pause")) : (model.lang == .ru ? "Воспроизвести" : "Play"))

                    Button { model.stop() } label: {
                        Image(systemName: "stop.fill")
                            .font(.system(size: 10))
                            .foregroundColor(.white.opacity(model.hasPlayer || model.isPlaying ? 0.85 : 0.35))
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.plain)
                    .delayedHelp((model.lang == .ru ? "Стоп" : "Stop"))

                    Button { model.playNextStation() } label: {
                        Image(systemName: "forward.end.fill")
                            .font(.system(size: 10))
                            .foregroundColor(.white.opacity(0.85))
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.plain)
                    .delayedHelp((model.lang == .ru ? "Следующая станция" : "Next station"))

                    Button {
                        let favId = model.currentStationId.hasPrefix("t") ? model.currentPodcastId : model.currentStationId
                        guard !favId.isEmpty else { return }
                        let favStation = ([model.popular, model.recent, model.favorites, model.searchResults].flatMap { $0 }.first(where: { $0.id == favId }))
                            ?? Station(id: favId, name: model.currentTitle, image: favId, type: model.currentStationId.hasPrefix("t") ? "podcast" : "station", sub: model.currentInfo)
                        model.toggleFavorite(favStation)
                    } label: {
                        Image(systemName: model.isFavorite(model.currentStationId.hasPrefix("t") ? model.currentPodcastId : model.currentStationId) ? "heart.fill" : "heart")
                            .font(.system(size: 12))
                            .foregroundColor((model.currentStationId.hasPrefix("t") ? model.currentPodcastId : model.currentStationId).isEmpty ? .white.opacity(0.2) : (model.isFavorite(model.currentStationId.hasPrefix("t") ? model.currentPodcastId : model.currentStationId) ? .pink.opacity(0.9) : .white.opacity(0.55)))
                            .frame(width: 22, height: 22)
                    }
                    .buttonStyle(.plain)
                    .disabled((model.currentStationId.hasPrefix("t") ? model.currentPodcastId : model.currentStationId).isEmpty)
                    .delayedHelp(model.isFavorite(model.currentStationId.hasPrefix("t") ? model.currentPodcastId : model.currentStationId) ? "Убрать из избранного" : "В избранное")

                    Menu {
                        Button((model.lang == .ru ? "15 минут" : "15 minutes")) { model.setSleepTimer(minutes: 15) }
                        Button((model.lang == .ru ? "30 минут" : "30 minutes")) { model.setSleepTimer(minutes: 30) }
                        Button((model.lang == .ru ? "45 минут" : "45 minutes")) { model.setSleepTimer(minutes: 45) }
                        Button((model.lang == .ru ? "60 минут" : "60 minutes")) { model.setSleepTimer(minutes: 60) }
                        if model.sleepMinutesLeft > 0 { Divider(); Button("Выключить") { model.cancelSleepTimer() } }
                    } label: {
                        HStack(spacing: 1) {
                            Image(systemName: model.sleepMinutesLeft > 0 ? "moon.zzz.fill" : "moon")
                                .font(.system(size: 10))
                                .foregroundColor(model.sleepMinutesLeft > 0 ? Color(red: 0.62, green: 0.84, blue: 1.0) : .white.opacity(0.55))
                            if model.sleepMinutesLeft > 0 {
                                Text("\(model.sleepMinutesLeft)")
                                    .font(.system(size: 8, design: .monospaced))
                                    .foregroundColor(.white.opacity(0.7))
                            }
                        }
                        .frame(width: model.sleepMinutesLeft > 0 ? 30 : 22, height: 22)
                    }
                    .menuStyle(.borderlessButton)
                    .menuIndicator(.hidden)
                    .delayedHelp((model.lang == .ru ? "Таймер сна" : "Sleep timer"))
                }
                .offset(x: -32)
            }

            HStack(spacing: 6) {
                if model.duration > 0 || !model.currentPodcastId.isEmpty || model.currentStationId.hasPrefix("t") {
                    Text(fmt(model.currentTime)).font(.system(size: 9, design: .monospaced)).foregroundColor(.white.opacity(0.45)).frame(width: 48, alignment: .leading)
                    if model.duration > 0 {
                        MiniVolumeSlider(value: Binding(
                            get: { min(1, max(0, model.currentTime / model.duration)) },
                            set: { model.seek(to: $0 * max(model.duration, 0)) }
                        ))
                        .frame(height: 12)
                    } else {
                        ProgressView(value: max(0, model.currentTime), total: max(model.currentTime + 30, 60))
                            .frame(height: 12)
                    }
                    Text(model.duration > 0 ? fmt(model.duration) : "--:--").font(.system(size: 9, design: .monospaced)).foregroundColor(.white.opacity(0.45)).frame(width: 48, alignment: .trailing)
                } else if !model.currentStationId.isEmpty {
                    if model.bufferPercent < 100 {
                        Text((model.lang == .ru ? "буфер \(model.bufferPercent)%" : "buffer \(model.bufferPercent)%"))
                            .font(.system(size: 9, weight: .medium, design: .monospaced))
                            .foregroundColor(.white.opacity(0.55))
                            .frame(width: 62, alignment: .leading)
                    } else {
                        Text("LIVE")
                            .font(.system(size: 9, weight: .bold, design: .rounded))
                            .foregroundColor(Color(red: 1.0, green: 0.84, blue: 0.35).opacity(liveGlow ? 1.0 : 0.7))
                            .frame(width: 34, alignment: .leading)
                    }
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.10)).frame(height: 4)
                        Capsule()
                            .fill(LinearGradient(colors: [Color(red: 1.0, green: 0.90, blue: 0.35), Color(red: 1.0, green: 0.72, blue: 0.15)], startPoint: .leading, endPoint: .trailing))
                            .frame(height: 4)
                            .shadow(color: Color(red: 1.0, green: 0.85, blue: 0.2).opacity(liveGlow ? 1.0 : 0.55), radius: liveGlow ? 8 : 4)
                            .shadow(color: Color(red: 1.0, green: 0.75, blue: 0.1).opacity(liveGlow ? 0.7 : 0.3), radius: liveGlow ? 14 : 7)
                    }
                    .frame(height: 12)
                    .onAppear {
                        liveGlow = false
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                            withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: true)) { liveGlow = true }
                        }
                    }
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundColor(Color(red: 1.0, green: 0.84, blue: 0.35).opacity(liveGlow ? 1.0 : 0.55))
                        .shadow(color: Color(red: 1.0, green: 0.85, blue: 0.2).opacity(liveGlow ? 0.9 : 0.25), radius: liveGlow ? 6 : 2)
                        .frame(width: 34, alignment: .trailing)
                        .offset(x: -12, y: -1)
                } else {
                    Text(fmt(0)).font(.system(size: 9, design: .monospaced)).foregroundColor(.white.opacity(0.45)).frame(width: 48, alignment: .leading)
                    Capsule().fill(Color.white.opacity(0.10)).frame(height: 4)
                    Text(fmt(0)).font(.system(size: 9, design: .monospaced)).foregroundColor(.white.opacity(0.45)).frame(width: 48, alignment: .trailing)
                }
            }
            .padding(.leading, 10)
            .padding(.trailing, 20)

            HStack(spacing: 5) {
                Button { model.toggleMute() } label: {
                    Image(systemName: model.muted || model.volume == 0 ? "speaker.slash.fill" : "speaker.wave.2.fill")
                        .font(.system(size: 9)).foregroundColor(.white.opacity(0.55)).frame(width: 14)
                }.buttonStyle(.plain)
                MiniVolumeSlider(value: Binding(get: { model.muted ? 0 : model.volume }, set: { model.setVolume($0) }))
                    .frame(width: 130, height: 12)
                Text("\(Int((model.muted ? 0 : model.volume) * 100))%")
                    .font(.system(size: 9, design: .monospaced)).foregroundColor(.white.opacity(0.4)).frame(width: 30, alignment: .trailing)
                Spacer()
            }
        }
        .padding(.horizontal, 14)
        .padding(.top, 10)
        .padding(.bottom, 22)
    }

    private func fmt(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00:00" }
        let total = Int(seconds)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%d:%02d", m, s)
    }
}

private extension String {
    func appendToFile(_ path: String) {
        guard let data = (self).data(using: .utf8) else { return }
        if FileManager.default.fileExists(atPath: path) {
            if let h = FileHandle(forWritingAtPath: path) { h.seekToEndOfFile(); h.write(data); h.closeFile() }
        } else {
            try? data.write(to: URL(fileURLWithPath: path))
        }
    }
}

struct StarHoverArea: NSViewRepresentable {
    var onMove: (CGFloat?) -> Void
    var onClick: (CGFloat) -> Void

    func makeNSView(context: Context) -> NSView {
        let v = TrackingView()
        v.onMove = onMove
        v.onClick = onClick
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        let v = nsView as? TrackingView
        v?.onMove = onMove
        v?.onClick = onClick
    }
}

final class TrackingView: NSView {
    var onMove: ((CGFloat?) -> Void)?
    var onClick: ((CGFloat) -> Void)?
    private var tracking: NSTrackingArea?
    private var clickRecognizer: NSClickGestureRecognizer?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        window?.acceptsMouseMovedEvents = true
        if clickRecognizer == nil {
            let r = NSClickGestureRecognizer(target: self, action: #selector(handleClick(_:)))
            addGestureRecognizer(r)
            clickRecognizer = r
        }
    }

    @objc private func handleClick(_ r: NSClickGestureRecognizer) {
        let p = convert(r.location(in: self), from: self)
        onClick?(p.x)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let t = tracking { removeTrackingArea(t) }
        let t = NSTrackingArea(rect: bounds, options: [.activeAlways, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(t)
        tracking = t
    }

    override func mouseMoved(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        onMove?(p.x)
    }

    override func mouseEntered(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        onMove?(p.x)
    }

    override func mouseExited(with event: NSEvent) {
        onMove?(nil)
    }

    override func mouseDown(with event: NSEvent) {
        _ = convert(event.locationInWindow, from: nil)
        window?.makeFirstResponder(self)
    }

    override func mouseDragged(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        onMove?(p.x)
    }

    override func mouseUp(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        onClick?(p.x)
    }

    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { true }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

struct AudioOutputDevice: Identifiable, Hashable {
    let id: AudioDeviceID
    let uid: String
    let name: String
}

func listAudioOutputDevices() -> [AudioOutputDevice] {
    var addr = AudioObjectPropertyAddress(
        mSelector: kAudioHardwarePropertyDevices,
        mScope: kAudioObjectPropertyScopeGlobal,
        mElement: kAudioObjectPropertyElementMain
    )
    var size: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else { return [] }
    let count = Int(size) / MemoryLayout<AudioDeviceID>.size
    var ids = Array(repeating: AudioDeviceID(0), count: count)
    guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return [] }

    var result: [AudioOutputDevice] = []
    for dev in ids {
        var streamAddr = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var streamSize: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(dev, &streamAddr, 0, nil, &streamSize) == noErr else { continue }
        let bufListPtr = UnsafeMutableRawPointer.allocate(byteCount: Int(streamSize), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { bufListPtr.deallocate() }
        guard AudioObjectGetPropertyData(dev, &streamAddr, 0, nil, &streamSize, bufListPtr) == noErr else { continue }
        let buffers = UnsafeMutableAudioBufferListPointer(bufListPtr.assumingMemoryBound(to: AudioBufferList.self))
        let channels = buffers.reduce(0) { $0 + Int($1.mNumberChannels) }
        guard channels > 0 else { continue }

        var name: CFString = "" as CFString
        var nameSize = UInt32(MemoryLayout<CFString?>.size)
        var nameAddr = AudioObjectPropertyAddress(mSelector: kAudioObjectPropertyName, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(dev, &nameAddr, 0, nil, &nameSize, &name) == noErr else { continue }

        var uid: CFString = "" as CFString
        var uidSize = UInt32(MemoryLayout<CFString?>.size)
        var uidAddr = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyDeviceUID, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        guard AudioObjectGetPropertyData(dev, &uidAddr, 0, nil, &uidSize, &uid) == noErr else { continue }

        let rawName = name as String
        let localized = [
            "Built-in Output": "Встроенный вывод",
            "Built-in Line Output": "Встроенный линейный выход",
            "Built-in Speakers": "Встроенные динамики",
            "External Headphones": "Внешние наушники",
            "MacBook Pro Speakers": "Динамики MacBook Pro",
            "MacBook Air Speakers": "Динамики MacBook Air",
            "iMac Speakers": "Динамики iMac",
        ][rawName] ?? rawName
        result.append(AudioOutputDevice(id: dev, uid: uid as String, name: localized))
    }
    return result.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
}

struct ShimmerOverlay: View {
    @State private var phase: CGFloat = -1
    var body: some View {
        LinearGradient(colors: [.clear, .white.opacity(0.10), .white.opacity(0.45), .white.opacity(0.10), .clear], startPoint: .leading, endPoint: .trailing)
            .rotationEffect(.degrees(18))
            .scaleEffect(1.6)
            .offset(x: phase * 260)
            .onAppear {
                phase = -1
                withAnimation(.easeOut(duration: 0.65)) { phase = 1 }
            }
    }
}

struct AirPlayRoutePicker: NSViewRepresentable {
    func makeNSView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.isRoutePickerButtonBordered = false
        v.setRoutePickerButtonColor(NSColor.white.withAlphaComponent(0.65), for: .normal)
        v.setRoutePickerButtonColor(NSColor.white.withAlphaComponent(1.0), for: .active)
        return v
    }

    func updateNSView(_ nsView: AVRoutePickerView, context: Context) {}
}

struct ScrollWheelCatcher: NSViewRepresentable {
    var isHovering: Bool = false
    var onScroll: (CGFloat) -> Void

    func makeNSView(context: Context) -> NSView {
        let v = TrackingView()
        v.onHoverChange = { context.coordinator.viewHovering = $0 }
        context.coordinator.view = v
        context.coordinator.onScroll = onScroll
        context.coordinator.externalHovering = isHovering
        context.coordinator.install()
        return v
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.view = nsView
        context.coordinator.onScroll = onScroll
        context.coordinator.externalHovering = isHovering
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    class TrackingView: NSView {
        var onHoverChange: ((Bool) -> Void)?
        private var tracking: NSTrackingArea?
        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let t = tracking { removeTrackingArea(t) }
            let t = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect], owner: self, userInfo: nil)
            addTrackingArea(t)
            tracking = t
        }
        override func mouseEntered(with event: NSEvent) { onHoverChange?(true) }
        override func mouseExited(with event: NSEvent) { onHoverChange?(false) }
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
    }

    class Coordinator {
        var onScroll: ((CGFloat) -> Void)?
        var externalHovering = false
        var viewHovering = false
        weak var view: NSView?
        private var monitor: Any?
        var isHovering: Bool {
            if externalHovering || viewHovering { return true }
            guard let v = view, let w = v.window else { return false }
            let p = w.mouseLocationOutsideOfEventStream
            let local = v.convert(p, from: nil)
            return v.bounds.contains(local)
        }

        func install() {
            guard monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                guard let self = self, self.isHovering else { return event }
                let dx = event.scrollingDeltaX
                let dy = event.scrollingDeltaY
                let delta = abs(dx) > abs(dy) ? dx : -dy
                if event.hasPreciseScrollingDeltas {
                    self.onScroll?(delta / 200.0)
                } else {
                    self.onScroll?(delta / 10.0)
                }
                return event
            }
        }

        deinit { if let m = monitor { NSEvent.removeMonitor(m) } }
    }
}

struct MiniVolumeSlider: View {
    @Binding var value: Double
    var onEditingChanged: ((Bool) -> Void)? = nil
    @State private var hovering = false
    @State private var dragging = false

    var body: some View {
        GeometryReader { geo in
            let w = max(1, geo.size.width)
            let h = max(1, geo.size.height)
            let knob = (hovering || dragging) ? 8.0 : 6.0
            let x = CGFloat(value) * w
            ZStack(alignment: .leading) {
                Capsule().fill(Color.white.opacity(0.20)).frame(height: 3)
                Capsule().fill(Color.white.opacity(0.85)).frame(width: max(0, x), height: 3)
                Circle()
                    .fill(Color.white)
                    .frame(width: knob, height: knob)
                    .shadow(color: .black.opacity(0.15), radius: 1, y: 1)
                    .offset(x: min(max(0, x - knob/2), w - knob))
            }
            .frame(height: h)
            .contentShape(Rectangle())
            .background(ScrollWheelCatcher(isHovering: hovering) { delta in
                let next = min(max(0, value + Double(delta)), 1)
                if next != value { value = next }
            })
            .onHover { hovering = $0 }
            .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                if !dragging { dragging = true; onEditingChanged?(true) }
                let v = min(max(0, Double(g.location.x / w)), 1)
                value = v
            }.onEnded { g in
                let v = min(max(0, Double(g.location.x / w)), 1)
                value = v
                dragging = false
                onEditingChanged?(false)
            })
        }
        .frame(height: 12)
    }
}

struct CassetteArtView: View {
    let art: NSImage?
    let spinning: Bool
    @EnvironmentObject var model: WavefaveModel
    @State private var angle: Double = 0
    @State private var cassetteY: CGFloat = -95
    @State private var cassetteOpacity: Double = 0.85
    @State private var doorOffset: CGFloat = -36

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(
                    LinearGradient(colors: [
                        Color(red:0.20,green:0.20,blue:0.22),
                        Color(red:0.12,green:0.12,blue:0.14),
                        Color(red:0.08,green:0.08,blue:0.09)
                    ], startPoint: .topLeading, endPoint: .bottomTrailing)
                )
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(LinearGradient(colors: [Color.white.opacity(0.10), .clear, Color.black.opacity(0.18)], startPoint: .top, endPoint: .bottom))
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .stroke(LinearGradient(colors: [Color.white.opacity(0.22), Color.white.opacity(0.04), Color.black.opacity(0.35)], startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 1)

            VStack(spacing: 0) {
                HStack { screw; Spacer(); screw }
                    .padding(.horizontal, 8).padding(.top, 5)

                ZStack {
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .fill(LinearGradient(colors: [Color(red:0.96,green:0.94,blue:0.90), Color(red:0.92,green:0.89,blue:0.84)], startPoint: .top, endPoint: .bottom))
                    if let art = art {
                        Image(nsImage: art).resizable().scaledToFill().opacity(0.88)
                    } else {
                        LinearGradient(colors: [Color(red:0.86,green:0.44,blue:0.34), Color(red:0.95,green:0.74,blue:0.38)], startPoint: .leading, endPoint: .trailing)
                    }
                    VStack(spacing: 0) {
                        HStack {
                            Text("A").font(.system(size: 7, weight: .black, design: .rounded)).foregroundColor(.black.opacity(0.45))
                                .padding(.horizontal, 4).padding(.vertical, 1)
                                .background(Color.white.opacity(0.45)).cornerRadius(2)
                            Spacer()
                            Text("WAVEFAVE").font(.system(size: 5, weight: .bold, design: .rounded)).foregroundColor(.black.opacity(0.35))
                        }
                        Spacer()
                        HStack(spacing: 2) {
                            ForEach(0..<18, id: \.self) { _ in
                                Rectangle().fill(Color.black.opacity(0.08)).frame(height: 1)
                            }
                        }
                        .padding(.horizontal, 4).padding(.bottom, 3)
                    }
                    .padding(5)
                }
                .frame(height: 40)
                .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.black.opacity(0.18), lineWidth: 0.6))
                .padding(.horizontal, 12)
                .padding(.top, 4)

                ZStack {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(LinearGradient(colors: [Color(red:0.10,green:0.10,blue:0.11), Color(red:0.05,green:0.05,blue:0.06)], startPoint: .top, endPoint: .bottom))
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .stroke(Color.white.opacity(0.07), lineWidth: 0.7)
                    HStack(spacing: 0) {
                        reel(size: 24)
                        Spacer()
                        ZStack {
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(Color.black.opacity(0.55))
                            RoundedRectangle(cornerRadius: 3, style: .continuous)
                                .fill(LinearGradient(colors: [Color(red:0.38,green:0.26,blue:0.18), Color(red:0.22,green:0.14,blue:0.10)], startPoint: .top, endPoint: .bottom))
                                .frame(width: 32, height: 10)
                            HStack(spacing: 6) {
                                Circle().fill(Color.black.opacity(0.5)).frame(width: 3, height: 3)
                                Circle().fill(Color.black.opacity(0.5)).frame(width: 3, height: 3)
                            }
                        }
                        .frame(width: 40, height: 18)
                        Spacer()
                        reel(size: 24)
                    }
                    .padding(.horizontal, 16)

                    // door
                    ZStack {
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .fill(LinearGradient(colors: [Color(red:0.18,green:0.18,blue:0.20), Color(red:0.10,green:0.10,blue:0.12)], startPoint: .top, endPoint: .bottom))
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(Color.black)
                            .frame(width: 118, height: 22)
                            .blendMode(.destinationOut)
                    }
                    .compositingGroup()
                    .overlay(RoundedRectangle(cornerRadius: 7).stroke(Color.white.opacity(0.08), lineWidth: 0.6))
                    .offset(y: doorOffset)
                    .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                }
                .frame(height: 34)
                .padding(.horizontal, 11)
                .padding(.top, 5)

                HStack {
                    screw; Spacer()
                    RoundedRectangle(cornerRadius: 1.5).fill(Color.white.opacity(0.08)).frame(width: 24, height: 3)
                    Spacer(); screw
                }
                .padding(.horizontal, 8)
                .padding(.top, 4)
                .padding(.bottom, 5)
            }
            .offset(y: cassetteY)
            .opacity(cassetteOpacity)

            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(LinearGradient(colors: [Color.white.opacity(0.08), .clear, .clear], startPoint: .topLeading, endPoint: .bottomTrailing))
                .allowsHitTesting(false)
        }
        .shadow(color: .black.opacity(0.45), radius: 8, y: 4)
        .onAppear {
            if spinning { withAnimation(.linear(duration: 2.2).repeatForever(autoreverses: false)) { angle = 360 } }
            if model.cassetteEjecting {
                cassetteY = -95; cassetteOpacity = 0.85; doorOffset = -36
            } else if model.cassetteIntroPlayed {
                cassetteY = 0; cassetteOpacity = 1; doorOffset = 0
            } else {
                cassetteY = -95
                cassetteOpacity = 0.85
                doorOffset = -36
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    withAnimation(.easeOut(duration: 0.55)) {
                        cassetteY = 0
                        cassetteOpacity = 1
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                        withAnimation(.easeInOut(duration: 0.35)) {
                            doorOffset = 0
                        }
                    }
                }
                model.cassetteIntroPlayed = true
            }
        }
        .onChange(of: spinning) { v in
            if v { angle = 0; withAnimation(.linear(duration: 2.2).repeatForever(autoreverses: false)) { angle = 360 } }
            else { withAnimation(.easeOut(duration: 0.5)) { angle = 0 } }
        }
        .onChange(of: model.cassetteEjecting) { ejecting in
            if ejecting {
                withAnimation(.easeInOut(duration: 0.25)) { doorOffset = -36 }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                    withAnimation(.easeIn(duration: 0.45)) {
                        cassetteY = -95
                        cassetteOpacity = 0.85
                    }
                }
            }
        }
    }

    private func reel(size: CGFloat) -> some View {
        ZStack {
            Circle().fill(RadialGradient(colors: [Color(red:0.95,green:0.95,blue:0.96), Color(red:0.72,green:0.72,blue:0.75), Color(red:0.45,green:0.45,blue:0.48)], center: .topLeading, startRadius: 0, endRadius: size))
            Circle().stroke(Color.black.opacity(0.25), lineWidth: 0.8)
            ForEach(0..<6, id: \.self) { i in
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color(red:0.25,green:0.25,blue:0.28))
                    .frame(width: 2.2, height: size * 0.34)
                    .offset(y: -size * 0.18)
                    .rotationEffect(.degrees(Double(i) * 60))
            }
            Circle().fill(RadialGradient(colors: [Color(red:0.30,green:0.30,blue:0.32), Color(red:0.12,green:0.12,blue:0.13)], center: .center, startRadius: 0, endRadius: size * 0.18))
                .frame(width: size * 0.34, height: size * 0.34)
            Circle().fill(Color.black.opacity(0.6)).frame(width: size * 0.1, height: size * 0.1)
        }
        .frame(width: size, height: size)
        .rotationEffect(.degrees(angle))
    }

    private var screw: some View {
        ZStack {
            Circle().fill(RadialGradient(colors: [Color(red:0.78,green:0.78,blue:0.80), Color(red:0.42,green:0.42,blue:0.45)], center: .topLeading, startRadius: 0, endRadius: 4))
            Circle().stroke(Color.black.opacity(0.25), lineWidth: 0.5)
            Rectangle().fill(Color.black.opacity(0.35)).frame(width: 4.2, height: 0.8)
            Rectangle().fill(Color.black.opacity(0.35)).frame(width: 0.8, height: 4.2)
        }
        .frame(width: 7, height: 7)
    }
}

struct EqualizerBackground: View {
    let active: Bool
    let tint: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let speed = active ? 1.0 : 0.45
            Canvas { context, size in
                let w = size.width
                let h = size.height
                let baseY = h * 0.70
                let base = NSColor(tint).usingColorSpace(.deviceRGB) ?? NSColor(calibratedRed: 0.1, green: 0.45, blue: 0.95, alpha: 1)
                var br: CGFloat=0,bg: CGFloat=0,bb: CGFloat=0,ba: CGFloat=0
                base.getRed(&br, green: &bg, blue: &bb, alpha: &ba)
                func c(_ dr: Double,_ dg: Double,_ db: Double) -> Color { Color(red: min(1,max(0,Double(br)+dr)), green: min(1,max(0,Double(bg)+dg)), blue: min(1,max(0,Double(bb)+db))) }
                let colors: [(Color, Color, Double, Double, Double, Double)] = [
                    (c(0.0,0.0,0.0),   c(0.25,-0.10,0.20), 0.15, 1.05, 0.00, 0.16),
                    (c(-0.05,0.20,0.05), c(0.10,-0.05,0.10), 0.12, 0.92, 0.70, 0.22),
                    (c(0.20,-0.10,-0.05), c(0.10,0.05,0.10), 0.10, 1.28, 1.40, 0.28),
                    (c(-0.05,0.25,-0.05), c(0.0,0.05,0.10), 0.08, 1.55, 2.10, 0.34),
                    (c(0.10,0.05,0.10), c(0.25,-0.10,0.05), 0.06, 1.95, 2.80, 0.40),
                    (c(-0.05,0.15,0.05), c(0.15,-0.05,0.15), 0.045, 2.40, 3.50, 0.46),
                    (c(0.05,0.10,0.05), c(0.0,0.20,0.0), 0.035, 3.00, 4.20, 0.52),
                ]
                for (i, col) in colors.enumerated() {
                    var path = Path()
                    let amp = h * col.2 * (active ? 1.0 : 0.75)
                    let freq = col.3
                    let phase = t * speed * (0.8 + Double(i) * 0.18) + col.4
                    let yOff = h * col.5
                    path.move(to: CGPoint(x: 0, y: h))
                    let steps = Int(w / 2)
                    for step in 0...steps {
                        let x = CGFloat(step) / CGFloat(steps) * w
                        let nx = Double(x / w)
                        let y = baseY - yOff
                            + sin(nx * .pi * 2 * freq + phase) * amp
                            + sin(nx * .pi * 2 * freq * 0.55 - phase * 1.3) * amp * 0.45
                            + sin(nx * .pi * 2 * freq * 1.9 + phase * 0.7) * amp * 0.18
                        path.addLine(to: CGPoint(x: x, y: y))
                    }
                    path.addLine(to: CGPoint(x: w, y: h))
                    path.closeSubpath()
                    let grad = Gradient(colors: [col.0.opacity(0.28), col.1.opacity(0.08)])
                    context.fill(path, with: .linearGradient(grad, startPoint: CGPoint(x: 0, y: baseY - yOff - amp), endPoint: CGPoint(x: w, y: h)))
                    context.stroke(path, with: .color(col.0.opacity(0.14)), lineWidth: 1.0)
                }
            }
            .blur(radius: 2)
        }
        .allowsHitTesting(false)
    }
}

final class TooltipPanelController {
    static let shared = TooltipPanelController()
    private var panel: NSPanel?
    private var label: NSTextField?

    func show(_ text: String) {
        let mouse = NSEvent.mouseLocation
        let font = NSFont.systemFont(ofSize: 11)
        let attrs: [NSAttributedString.Key: Any] = [.font: font]
        let size = (text as NSString).size(withAttributes: attrs)
        let textW = ceil(size.width) + 2
        let textH = ceil(size.height)
        let w = textW + 18
        let h = textH + 10
        let x = mouse.x + 12
        let y = mouse.y - h - 10
        if panel == nil {
            let p = NSPanel(contentRect: NSRect(x: x, y: y, width: w, height: h),
                            styleMask: [.borderless, .nonactivatingPanel],
                            backing: .buffered, defer: false)
            p.isOpaque = false
            p.backgroundColor = .clear
            p.hasShadow = true
            p.level = .floating
            p.ignoresMouseEvents = true
            let v = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: w, height: h))
            v.material = .hudWindow
            v.state = .active
            v.wantsLayer = true
            v.layer?.cornerRadius = 5
            v.layer?.masksToBounds = true
            v.layer?.borderWidth = 0
            let tf = NSTextField(labelWithString: text)
            tf.font = font
            tf.textColor = .white
            tf.frame = NSRect(x: 9, y: 5, width: textW, height: textH)
            v.addSubview(tf)
            p.contentView = v
            panel = p
            label = tf
        } else if let p = panel, let tf = label, let v = p.contentView {
            tf.stringValue = text
            tf.frame = NSRect(x: 9, y: 5, width: textW, height: textH)
            v.frame = NSRect(x: 0, y: 0, width: w, height: h)
            v.layer?.cornerRadius = 5
            p.setFrame(NSRect(x: x, y: y, width: w, height: h), display: true)
        }
        panel?.orderFrontRegardless()
    }

    func hide() {
        panel?.orderOut(nil)
    }
}

struct DelayedHelp: ViewModifier {
    let text: String
    @State private var hovering = false
    @State private var work: DispatchWorkItem?

    func body(content: Content) -> some View {
        content
            .onHover { h in
                hovering = h
                work?.cancel()
                if h {
                    let w = DispatchWorkItem {
                        if hovering { TooltipPanelController.shared.show(text) }
                    }
                    work = w
                    DispatchQueue.main.asyncAfter(deadline: .now() + 2, execute: w)
                } else {
                    TooltipPanelController.shared.hide()
                }
            }
    }
}

extension View {
    func delayedHelp(_ text: String) -> some View { modifier(DelayedHelp(text: text)) }
}

struct MarqueeText: View {
    let text: String
    var font: Font = .system(size: 10)
    var color: Color = .white.opacity(0.72)
    var speed: Double = 16
    var edgeFade: Bool = false

    @State private var textWidth: CGFloat = 0
    @State private var containerWidth: CGFloat = 0
    @State private var offset: CGFloat = 0
    @State private var cycleID = UUID()

    private var overflow: CGFloat { max(0, textWidth - containerWidth) }
    private var needsScroll: Bool { overflow > 1 && containerWidth > 0 }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            ZStack(alignment: .leading) {
                if needsScroll {
                    HStack(spacing: 24) {
                        textView
                        textView
                    }
                    .offset(x: offset)
                } else {
                    textView
                        .frame(width: w, alignment: .leading)
                }
            }
            .frame(width: w, alignment: .leading)
            .clipped()
            .mask(
                Group {
                    if edgeFade && needsScroll {
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0),
                                .init(color: .black, location: 0.06),
                                .init(color: .black, location: 0.94),
                                .init(color: .clear, location: 1)
                            ],
                            startPoint: .leading, endPoint: .trailing
                        )
                    } else {
                        Rectangle().fill(.black)
                    }
                }
            )
            .onAppear { containerWidth = w; startIfNeeded() }
            .onChange(of: w) { newW in
                if abs(newW - containerWidth) > 0.5 { containerWidth = newW; startIfNeeded() }
            }
            .onChange(of: text) { _ in
                cycleID = UUID()
                offset = 0
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { startIfNeeded() }
            }
        }
    }

    private var textView: some View {
        Text(text)
            .font(font)
            .foregroundColor(color)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .background(
                GeometryReader { g in
                    Color.clear.preference(key: MarqueeWidthKey.self, value: g.size.width)
                }
            )
            .onPreferenceChange(MarqueeWidthKey.self) { w in
                if w > 0 && abs(w - textWidth) > 0.5 {
                    textWidth = w
                    startIfNeeded()
                }
            }
    }

    private func startIfNeeded() {
        guard needsScroll else { offset = 0; return }
        let distance = textWidth + 24
        let duration = Double(distance) / speed
        let id = UUID()
        cycleID = id
        // reset without animation, then animate after a short pause
        var t = Transaction()
        t.disablesAnimations = true
        withTransaction(t) { offset = 0 }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
            guard cycleID == id, needsScroll else { return }
            withAnimation(.linear(duration: duration).repeatForever(autoreverses: false)) {
                offset = -distance
            }
        }
    }
}

private struct MarqueeWidthKey: PreferenceKey {
    static var defaultValue: CGFloat = 0
    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) { value = max(value, nextValue()) }
}

struct ThinScrollText: NSViewRepresentable {
    let text: String
    let fontSize: CGFloat

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        scroll.verticalScroller?.controlSize = .mini
        scroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 8)
        let tv = NSTextView()
        tv.isEditable = false
        tv.isSelectable = true
        tv.drawsBackground = false
        tv.textContainerInset = NSSize(width: 0, height: 0)
        tv.textContainer?.lineFragmentPadding = 0
        tv.textContainer?.widthTracksTextView = true
        tv.isVerticallyResizable = true
        tv.isHorizontallyResizable = false
        tv.autoresizingMask = [.width]
        tv.font = NSFont.systemFont(ofSize: fontSize)
        tv.textColor = NSColor.white.withAlphaComponent(0.48)
        tv.string = text
        scroll.documentView = tv
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let tv = scroll.documentView as? NSTextView else { return }
        if tv.string != text { tv.string = text }
        tv.font = NSFont.systemFont(ofSize: fontSize)
        tv.textColor = NSColor.white.withAlphaComponent(0.48)
        scroll.verticalScroller?.controlSize = .mini
        scroll.contentInsets = NSEdgeInsets(top: 0, left: 0, bottom: 0, right: 8)
    }
}

struct CoverFlowScrollCatcher: NSViewRepresentable {
    var onLeft: () -> Void
    var onRight: () -> Void

    func makeNSView(context: Context) -> NSView {
        let v = ScrollCatcherView()
        v.onLeft = onLeft
        v.onRight = onRight
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        if let v = nsView as? ScrollCatcherView {
            v.onLeft = onLeft
            v.onRight = onRight
        }
    }
    static func dismantleNSView(_ nsView: NSView, coordinator: ()) {
        (nsView as? ScrollCatcherView)?.tearDown()
    }

    class ScrollCatcherView: NSView {
        var onLeft: (() -> Void)?
        var onRight: (() -> Void)?
        private var accum: CGFloat = 0
        private var lastFire: TimeInterval = 0
        private var monitor: Any?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil, monitor == nil {
                monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
                    guard let self = self, self.window != nil else { return event }
                    let loc = self.convert(event.locationInWindow, from: nil)
                    guard self.bounds.contains(loc) else { return event }
                    let dx = event.scrollingDeltaX != 0 ? event.scrollingDeltaX : -event.scrollingDeltaY
                    self.accum += dx
                    let now = ProcessInfo.processInfo.systemUptime
                    if abs(self.accum) > 30, now - self.lastFire > 0.25 {
                        if self.accum < 0 { self.onRight?() } else { self.onLeft?() }
                        self.accum = 0
                        self.lastFire = now
                    }
                    if event.momentumPhase == .ended || event.phase == .ended { self.accum = 0 }
                    return event
                }
            } else if window == nil { tearDown() }
        }
        func tearDown() {
            if let m = monitor { NSEvent.removeMonitor(m); monitor = nil }
        }
        deinit { tearDown() }
    }
}

final class WavefaveWindowDelegate: NSObject, NSWindowDelegate {
    static let shared = WavefaveWindowDelegate()
    var minSize = NSSize(width: 500, height: 648)
    var maxSize = NSSize(width: 760, height: 860)
    func windowWillResize(_ sender: NSWindow, to frameSize: NSSize) -> NSSize {
        NSSize(width: min(maxSize.width, max(minSize.width, frameSize.width)),
               height: min(maxSize.height, max(minSize.height, frameSize.height)))
    }
}

private final class NoHitNSView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

struct WindowConfigurator: NSViewRepresentable {
    static var didSetInitialSize = false
    static var lastMini: Bool? = nil
    let isMini: Bool
    func makeNSView(context: Context) -> NSView {
        let v = NoHitNSView()
        DispatchQueue.main.async { configure(v.window) }
        return v
    }
    func updateNSView(_ nsView: NSView, context: Context) {
        if let w = nsView.window { configure(w) } else { DispatchQueue.main.async { configure(nsView.window) } }
    }
    private func configure(_ w: NSWindow?) {
        guard let w = w else { return }
        if w.backgroundColor != .black { w.backgroundColor = .black }
        if w.appearance?.name != .darkAqua { w.appearance = NSAppearance(named: .darkAqua) }
        if !w.titlebarAppearsTransparent { w.titlebarAppearsTransparent = true }
        if w.titleVisibility != .visible { w.titleVisibility = .visible }
        if !w.title.isEmpty { w.title = "" }
        if !w.styleMask.contains(.fullSizeContentView) { w.styleMask.insert(.fullSizeContentView) }
        let fixed = NSSize(width: 500, height: 648)
        let minS = isMini ? NSSize(width: 1, height: 1) : fixed
        let maxS = isMini ? NSSize(width: 2000, height: 1400) : fixed
        WavefaveWindowDelegate.shared.minSize = minS
        WavefaveWindowDelegate.shared.maxSize = maxS
        if w.minSize != minS { w.minSize = minS }
        if w.contentMinSize != minS { w.contentMinSize = minS }
        if w.maxSize != maxS { w.maxSize = maxS }
        if w.contentMaxSize != maxS { w.contentMaxSize = maxS }
        if !isMini, w.styleMask.contains(.resizable) { w.styleMask.remove(.resizable) }
        w.standardWindowButton(.closeButton)?.isHidden = false
        w.standardWindowButton(.miniaturizeButton)?.isHidden = false
        w.standardWindowButton(.closeButton)?.isHidden = false
        w.standardWindowButton(.miniaturizeButton)?.isHidden = false
        if !isMini {
            w.standardWindowButton(.zoomButton)?.isEnabled = false
            w.collectionBehavior.insert(.fullScreenNone)
            w.collectionBehavior.remove(.fullScreenPrimary)
            w.collectionBehavior.remove(.fullScreenAuxiliary)
        }
        if w.delegate == nil { w.delegate = WavefaveWindowDelegate.shared }
        if Self.lastMini != isMini {
            Self.lastMini = isMini
        }
    }
}

final class MiniPanelController: NSObject {
    static let shared = MiniPanelController()
    private var statusItem: NSStatusItem?
    private var popover: NSPopover?
    private weak var model: WavefaveModel?
    private var savedMainFrame: NSRect?
    private weak var savedMainWindow: NSWindow?
    private lazy var contextMenu: NSMenu = {
        let menu = NSMenu()
        let open = NSMenuItem(title: "Развернуть", action: #selector(expand), keyEquivalent: "")
        open.target = self
        menu.addItem(open)
        menu.addItem(.separator())
        let quit = NSMenuItem(title: "Выйти", action: #selector(quitApp), keyEquivalent: "")
        quit.target = self
        menu.addItem(quit)
        return menu
    }()

    func update(model: WavefaveModel, show: Bool) {
        self.model = model
        if show {
            guard statusItem == nil else { ensurePopover(); showPopover(); return }
            if let w = mainWindow() { savedMainFrame = w.frame; savedMainWindow = w }
            ensureStatusItem()
            ensurePopover()
            DispatchQueue.main.async { [weak self] in
                self?.showPopover()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                    guard let self = self, let pop = self.popover, !pop.isShown else { return }
                    self.showPopover()
                }
            }
            mainWindow()?.orderOut(nil)
        } else {
            guard statusItem != nil || popover != nil else {
                if let w = savedMainWindow ?? mainWindow() ?? NSApp.windows.first(where: { !($0 is NSPanel) }) {
                    if let f = savedMainFrame { w.setFrame(f, display: true) }
                    w.makeKeyAndOrderFront(nil)
                    NSApp.activate(ignoringOtherApps: true)
                }
                return
            }
            let oldPopover = popover
            let oldItem = statusItem
            oldPopover?.behavior = .applicationDefined
            popover = nil
            statusItem = nil
            DispatchQueue.main.async {
                oldPopover?.performClose(nil)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    oldPopover?.contentViewController = nil
                    let w = self.savedMainWindow ?? self.mainWindow() ?? NSApp.windows.first(where: { !($0 is NSPanel) })
                    if let w = w {
                        if let f = self.savedMainFrame { w.setFrame(f, display: true) }
                        w.makeKeyAndOrderFront(nil)
                        NSApp.activate(ignoringOtherApps: true)
                    } else {
                        NSApp.activate(ignoringOtherApps: true)
                    }
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) {
                        if let item = oldItem { NSStatusBar.system.removeStatusItem(item) }
                    }
                }
            }
        }
    }

    private func mainWindow() -> NSWindow? {
        if let w = savedMainWindow { return w }
        return NSApp.windows.first(where: { !($0 is NSPanel) && $0.canBecomeMain })
    }

    private func ensureStatusItem() {
        guard statusItem == nil else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let btn = item.button {
            btn.image = nil
            btn.title = "VF"
            btn.font = NSFont.systemFont(ofSize: 13, weight: .semibold)
            btn.target = self
            btn.action = #selector(handleStatusClick(_:))
            btn.sendAction(on: [.leftMouseUp, .rightMouseUp])
        }
        statusItem = item
    }

    private func ensurePopover() {
        guard popover == nil, let model = model else { return }
        let pop = NSPopover()
        pop.behavior = .transient
        pop.contentSize = NSSize(width: 270, height: 188)
        pop.contentViewController = NSHostingController(rootView: MiniModePanelView().environmentObject(model))
        popover = pop
    }

    @objc private func handleStatusClick(_ sender: NSStatusBarButton) {
        guard let event = NSApp.currentEvent else { togglePopover(sender); return }
        if event.type == .rightMouseUp {
            statusItem?.menu = contextMenu
            statusItem?.button?.performClick(nil)
            statusItem?.menu = nil
        } else {
            togglePopover(sender)
        }
    }

    private func togglePopover(_ sender: NSStatusBarButton) {
        guard let popover = popover else { return }
        if popover.isShown {
            popover.performClose(sender)
        } else {
            showPopover()
        }
    }

    private func showPopover(attempt: Int = 0) {
        guard let popover = popover, let btn = statusItem?.button else { return }
        guard !popover.isShown else { return }
        guard let win = btn.window, btn.bounds.width > 1 else {
            if attempt < 20 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.showPopover(attempt: attempt + 1) } }
            return
        }
        let screenMaxY = (win.screen ?? NSScreen.main)?.frame.maxY ?? 0
        if win.frame.minY < screenMaxY - 50 {
            if attempt < 20 { DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in self?.showPopover(attempt: attempt + 1) } }
            return
        }
        popover.show(relativeTo: btn.bounds, of: btn, preferredEdge: .minY)
        popover.contentViewController?.view.window?.makeKey()
    }

    @objc private func expand() {
        model?.miniMode = false
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}

struct MiniModePanelView: View {
    @EnvironmentObject var model: WavefaveModel
    @State private var liveGlow = false

    private func fmt(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0 else { return "0:00:00" }
        let total = Int(seconds)
        let h = total / 3600
        let m = (total % 3600) / 60
        let s = total % 60
        if h > 0 { return String(format: "%d:%02d:%02d", h, m, s) }
        return String(format: "%d:%02d", m, s)
    }

    var body: some View {
        ZStack {
            EqualizerBackground(active: model.isPlaying, tint: model.accentColor)
                .opacity(0.75)
            VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                ZStack {
                    RoundedRectangle(cornerRadius: 7).fill(Color.secondary.opacity(0.10))
                    if let art = model.currentArt ?? model.stationImages[model.currentStationId] {
                        Image(nsImage: art).resizable().aspectRatio(contentMode: .fill)
                            .clipShape(RoundedRectangle(cornerRadius: 7))
                    } else {
                        Image(systemName: "radio").font(.system(size: 20)).foregroundColor(.secondary)
                    }
                }
                .frame(width: 54, height: 54)
                VStack(alignment: .leading, spacing: 2) {
                    Text(model.currentTitle.isEmpty ? "Станция не выбрана" : model.currentTitle)
                        .font(.system(size: 11, weight: .medium)).lineLimit(1)
                    Text((model.currentSubtitle.isEmpty ? (model.lang == .ru ? "Готово к воспроизведению" : "Ready to play") : (model.currentSubtitle == "Станция" || model.currentSubtitle == "Station") ? (model.lang == .ru ? "Станция" : "Station") : (model.currentSubtitle == "Подкаст" || model.currentSubtitle == "Podcast") ? (model.lang == .ru ? "Подкаст" : "Podcast") : model.currentSubtitle))
                        .font(.system(size: 10)).foregroundColor(.secondary).lineLimit(2)
                    if !model.currentTrackInfo.isEmpty {
                        MarqueeText(text: model.currentTrackInfo, font: .system(size: 9), color: .white.opacity(0.72))
                            .frame(height: 12)
                    }
                }
            }

            if model.duration > 0 || !model.currentPodcastId.isEmpty || model.currentStationId.hasPrefix("t") {
                HStack(spacing: 4) {
                    Text(fmt(model.currentTime)).font(.system(size: 9, design: .monospaced)).foregroundColor(.white.opacity(0.55)).frame(width: 42, alignment: .leading)
                    if model.duration > 0 {
                        MiniVolumeSlider(value: Binding(
                            get: { min(1, max(0, model.currentTime / model.duration)) },
                            set: { model.seek(to: $0 * max(model.duration, 0)) }
                        ))
                        .frame(height: 10)
                    } else {
                        ProgressView(value: max(0, model.currentTime), total: max(model.currentTime + 30, 60))
                            .frame(height: 10)
                    }
                    Text(model.duration > 0 ? fmt(model.duration) : "--:--").font(.system(size: 9, design: .monospaced)).foregroundColor(.white.opacity(0.55)).frame(width: 42, alignment: .trailing)
                }
            } else if !model.currentStationId.isEmpty {
                HStack(spacing: 4) {
                    Text("LIVE")
                        .font(.system(size: 8, weight: .bold, design: .rounded))
                        .foregroundColor(Color(red: 1.0, green: 0.84, blue: 0.35).opacity(0.95))
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.10)).frame(height: 4)
                        Capsule()
                            .fill(LinearGradient(colors: [Color(red: 1.0, green: 0.90, blue: 0.35), Color(red: 1.0, green: 0.72, blue: 0.15)], startPoint: .leading, endPoint: .trailing))
                            .frame(height: 4)
                            .shadow(color: Color(red: 1.0, green: 0.85, blue: 0.2).opacity(liveGlow ? 1.0 : 0.55), radius: liveGlow ? 6 : 3)
                    }
                    .frame(height: 10)
                    Image(systemName: "dot.radiowaves.left.and.right")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundColor(Color(red: 1.0, green: 0.84, blue: 0.35).opacity(liveGlow ? 1.0 : 0.55))
                        .shadow(color: Color(red: 1.0, green: 0.85, blue: 0.2).opacity(liveGlow ? 0.9 : 0.25), radius: liveGlow ? 5 : 2)
                }
                .onAppear {
                    liveGlow = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) {
                        withAnimation(.easeInOut(duration: 1.2).repeatForever(autoreverses: true)) { liveGlow = true }
                    }
                }
            }

            HStack(spacing: 5) {
                trayBtn("chevron.left") { model.playPreviousStation() }
                if model.isPlaying {
                    trayBtn("pause.fill") { model.togglePlay() }
                } else {
                    trayBtn("play.fill") { model.togglePlay() }
                }
                trayBtn("stop.fill") { if model.isPlaying { model.togglePlay() } }
                trayBtn("chevron.right") { model.playNextStation() }
                Button { model.toggleMute() } label: {
                    Image(systemName: model.muted || model.volume == 0 ? "speaker.slash" : "speaker.wave.2.fill")
                        .font(.system(size: 12))
                        .foregroundColor(.white.opacity(0.9))
                        .frame(maxWidth: .infinity, minHeight: 26).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .background(RoundedRectangle(cornerRadius: 6).fill(model.muted ? Color.white.opacity(0.08) : Color.white.opacity(0.18)))
                .delayedHelp(model.muted ? "Включить звук" : "Выключить звук")
            }

            HStack(spacing: 6) {
                MiniVolumeSlider(value: Binding(get: { model.muted ? 0 : model.volume }, set: { model.setVolume($0) }))
                    .frame(height: 12)
                Text("\(Int((model.muted ? 0 : model.volume) * 100))%")
                    .font(.system(size: 9, design: .monospaced)).foregroundColor(.white.opacity(0.85)).frame(width: 30, alignment: .trailing)
            }

            HStack(spacing: 6) {
                Button("Развернуть") { model.miniMode = false }
                    .font(.system(size: 9)).buttonStyle(.plain).foregroundColor(.secondary)
                Spacer(minLength: 0)
                Button("Выйти") { NSApplication.shared.terminate(nil) }
                    .font(.system(size: 9)).buttonStyle(.plain).foregroundColor(.secondary)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
        .frame(width: 270)
        }
    }

    private func trayBtn(_ icon: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.system(size: 12))
                .foregroundColor(.white.opacity(0.9))
                .frame(maxWidth: .infinity, minHeight: 26).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.white.opacity(0.08)))
    }
}

struct SupportView: View {
    @EnvironmentObject var model: WavefaveModel
    @State private var copiedKey = ""

    private func copy(_ value: String, key: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        copiedKey = key
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            if copiedKey == key { copiedKey = "" }
        }
    }

    var body: some View {
        Form {
            Section((model.lang == .ru ? "Поддержать проект" : "Support the project")) {
                Button {
                    if let url = URL(string: "https://boosty.to/wavefave/donate") { NSWorkspace.shared.open(url) }
                } label: {
                    HStack {
                        Text("Boosty")
                        Spacer()
                        Text("boosty.to/wavefave")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                }
                .buttonStyle(.plain)

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("BTC").font(.system(size: 12, weight: .medium))
                        Text("bc1qjdsmv9pvamz62puynlc7ev2s9drqe2dktra333")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(.secondary)
                            .textSelection(.enabled)
                    }
                    Spacer()
                    Button(copiedKey == "btc" ? "✓" : (model.lang == .ru ? "Копировать" : "Copy")) {
                        copy("bc1qjdsmv9pvamz62puynlc7ev2s9drqe2dktra333", key: "btc")
                    }
                }

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("TON").font(.system(size: 12, weight: .medium))
                        Text("UQDbzpgCyPXO_a9lOhb3dKTK4VJwR7Rbo4t_YUWmS3UJOi5G")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(.secondary)
                            .textSelection(.enabled)
                    }
                    Spacer()
                    Button(copiedKey == "ton" ? "✓" : (model.lang == .ru ? "Копировать" : "Copy")) {
                        copy("UQDbzpgCyPXO_a9lOhb3dKTK4VJwR7Rbo4t_YUWmS3UJOi5G", key: "ton")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 460, height: 220)
        .padding(8)
    }
}

struct SettingsView: View {
    @EnvironmentObject var model: WavefaveModel
    @State private var copiedKey = ""

    private func copy(_ value: String, key: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        copiedKey = key
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            if copiedKey == key { copiedKey = "" }
        }
    }

    var body: some View {
        Form {
            Section((model.lang == .ru ? "Язык" : "Language")) {
                Picker((model.lang == .ru ? "Язык интерфейса" : "Interface language"), selection: Binding(
                    get: { model.lang },
                    set: { model.setLang($0) }
                )) {
                    ForEach(AppLanguage.allCases) { lang in
                        Text(lang.title).tag(lang)
                    }
                }
                .pickerStyle(.segmented)
            }
            Section((model.lang == .ru ? "Конфиденциальность" : "Privacy")) {
                Toggle((model.lang == .ru ? "Отправлять отчёты об ошибках" : "Send error reports"), isOn: $model.analyticsEnabled)
                Text((model.lang == .ru ? "Помогает находить и исправлять ошибки. Можно выключить в любой момент." : "Helps find and fix issues. You can turn it off anytime."))
                    .font(.system(size: 11))
                    .foregroundColor(.secondary)
            }
            Section((model.lang == .ru ? "Поддержать проект" : "Support the project")) {
                Button {
                    if let url = URL(string: "https://boosty.to/wavefave/donate") { NSWorkspace.shared.open(url) }
                } label: {
                    HStack {
                        Text("Boosty")
                        Spacer()
                        Text("boosty.to/wavefave")
                            .font(.system(size: 11))
                            .foregroundColor(.secondary)
                    }
                }
                .buttonStyle(.plain)

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("BTC").font(.system(size: 12, weight: .medium))
                        Text("bc1qjdsmv9pvamz62puynlc7ev2s9drqe2dktra333")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(.secondary)
                            .textSelection(.enabled)
                    }
                    Spacer()
                    Button(copiedKey == "btc" ? "✓" : (model.lang == .ru ? "Копировать" : "Copy")) {
                        copy("bc1qjdsmv9pvamz62puynlc7ev2s9drqe2dktra333", key: "btc")
                    }
                }

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("TON").font(.system(size: 12, weight: .medium))
                        Text("UQDbzpgCyPXO_a9lOhb3dKTK4VJwR7Rbo4t_YUWmS3UJOi5G")
                            .font(.system(size: 10, design: .monospaced))
                            .foregroundColor(.secondary)
                            .textSelection(.enabled)
                    }
                    Spacer()
                    Button(copiedKey == "ton" ? "✓" : (model.lang == .ru ? "Копировать" : "Copy")) {
                        copy("UQDbzpgCyPXO_a9lOhb3dKTK4VJwR7Rbo4t_YUWmS3UJOi5G", key: "ton")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 460, height: 360)
        .padding(8)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    weak var model: WavefaveModel?
    private var isTerminating = false
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if model?.miniMode == true {
            model?.miniMode = false
        }
        if !flag {
            for w in sender.windows where !(w is NSPanel) {
                w.makeKeyAndOrderFront(nil)
            }
        }
        return true
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        return !(model?.miniMode == true)
    }
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        if isTerminating { return .terminateNow }
        guard let model = model else { return .terminateNow }
        isTerminating = true
        DispatchQueue.main.async {
            model.cassetteEjecting = true
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.85) {
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

@main
struct WavefaveApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var appDelegate
    @StateObject private var model = WavefaveModel()
    @Environment(\.openWindow) private var openWindow

    private func showAbout() {
        let p = NSMutableParagraphStyle()
        p.alignment = .center
        let credits = NSMutableAttributedString(string: "© 2026 Nikki Snow", attributes: [
            .foregroundColor: NSColor.labelColor,
            .paragraphStyle: p,
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize)
        ])
        NSApplication.shared.orderFrontStandardAboutPanel(options: [
            .applicationName: "WAVEFAVE",
            .credits: credits,
        ])
        NSApplication.shared.activate(ignoringOtherApps: true)
    }

    var body: some Scene {
        Window("WAVEFAVE", id: "main") {
            WavefaveView()
                .environmentObject(model)
                .frame(width: 500, height: 648)
                .onAppear { appDelegate.model = model }
        }
        .windowStyle(.titleBar)
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .appInfo) {
                Button((model.lang == .ru ? "О программе WAVEFAVE" : "About WAVEFAVE")) { showAbout() }
            }
            CommandGroup(after: .appInfo) {
                Button((model.lang == .ru ? "Поддержать проект..." : "Support the project...")) {
                    NSApp.activate(ignoringOtherApps: true)
                    openWindow(id: "support")
                }
            }

            CommandGroup(replacing: .appVisibility) {
                Button((model.lang == .ru ? "Скрыть WAVEFAVE" : "Hide WAVEFAVE")) { NSApplication.shared.hide(nil) }
                    .keyboardShortcut("h")
                Button((model.lang == .ru ? "Скрыть остальные" : "Hide Others")) {
                    NSApplication.shared.hideOtherApplications(nil)
                }
                .keyboardShortcut("h", modifiers: [.command, .option])
                Button((model.lang == .ru ? "Показать все" : "Show All")) { NSApplication.shared.unhideAllApplications(nil) }
            }
            CommandGroup(replacing: .systemServices) { }
            CommandGroup(replacing: .appTermination) {
                Button((model.lang == .ru ? "Завершить WAVEFAVE" : "Quit WAVEFAVE")) { NSApplication.shared.terminate(nil) }
                    .keyboardShortcut("q")
            }
        }

        Window((model.lang == .ru ? "Поддержать проект" : "Support the project"), id: "support") {
            SupportView()
                .environmentObject(model)
        }
        .windowResizability(.contentSize)

        Settings {
            SettingsView()
                .environmentObject(model)
        }
    }
}
