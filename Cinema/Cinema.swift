import SwiftUI
import AVKit
import Combine

struct Film: Identifiable, Codable, Hashable {
    let id: String
    let title: String
    let description: String
    let poster: URL?
    let video: URL
    let credit: String
}

@MainActor final class Library: ObservableObject {
    @Published var films = (try? JSONDecoder().decode([Film].self, from: UserDefaults.standard.data(forKey: "catalog") ?? Data())) ?? []
    @Published var history: [String: Double] = UserDefaults.standard.dictionary(forKey: "history") as? [String: Double] ?? [:]
    func save(_ id: String, _ seconds: Double) { guard seconds.isFinite, seconds >= 0 else { return }; history[id] = seconds; UserDefaults.standard.set(history, forKey: "history") }
    @Published var loading = false
    @Published var notice = ""
    @Published var favorites: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "favorites") ?? [])
    func toggle(_ id: String) {
        if favorites.contains(id) { favorites.remove(id) } else { favorites.insert(id) }
        UserDefaults.standard.set(Array(favorites), forKey: "favorites")
    }
    func load() async {
        guard !loading else { return }; loading = true; defer { loading = false; if let data = try? JSONEncoder().encode(films) { UserDefaults.standard.set(data, forKey: "catalog") } }
        let base = "https://download.blender.org/durian/movies/"
        let entries = [
          ("bbb", "Big Buck Bunny", "Hoạt hình hài hước về chú thỏ khổng lồ.", "https://upload.wikimedia.org/wikipedia/commons/thumb/c/c5/Big_buck_bunny_poster_big.jpg/400px-Big_buck_bunny_poster_big.jpg", "https://download.blender.org/peach/bigbuckbunny_movies/BigBuckBunny_640x360.mp4", "Blender Foundation • CC BY 3.0"),
          ("sintel", "Sintel", "Cuộc phiêu lưu của cô gái và chú rồng.", "", base + "Sintel.2010.480p.mp4", "Blender Foundation • CC BY 3.0")
        ]
        let cached = films
        films = entries.compactMap { e in guard let url = URL(string:e.4) else { return nil }; return Film(id:e.0,title:e.1,description:e.2,poster:URL(string:e.3),video:url,credit:e.5) }
        do {
            var c = URLComponents(string:"https://commons.wikimedia.org/w/api.php")!
            c.queryItems = ["action":"query","format":"json","generator":"search","gsrsearch":"filetype:video filemime:video/mp4 film","gsrnamespace":"6","gsrlimit":"50","prop":"imageinfo","iiprop":"url|extmetadata","iiurlwidth":"400"].map { URLQueryItem(name:$0.key,value:$0.value) }
            guard let url = c.url else { return }
            var request = URLRequest(url:url); request.setValue("KenDyCinema/1.1 (iOS open media player)", forHTTPHeaderField:"User-Agent")
            let (data, response) = try await URLSession.shared.data(for:request)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let root = try JSONSerialization.jsonObject(with:data) as? [String:Any]
            let pages = (root?["query"] as? [String:Any])?["pages"] as? [String:[String:Any]] ?? [:]
            for (id,page) in pages {
                guard let info = (page["imageinfo"] as? [[String:Any]])?.first, let raw = info["url"] as? String, let video = URL(string:raw), video.scheme == "https", let meta = info["extmetadata"] as? [String:[String:Any]], let license = meta["LicenseShortName"]?["value"] as? String, ["CC BY 4.0","CC BY 3.0","CC BY-SA 4.0","CC BY-SA 3.0","Public domain","CC0"].contains(license), let title = page["title"] as? String else { continue }
                let artist = (meta["Artist"]?["value"] as? String ?? "").replacingOccurrences(of:"<[^>]+>",with:"",options:.regularExpression)
                guard !artist.isEmpty || license == "Public domain" || license == "CC0" else { continue }
                let source = info["descriptionurl"] as? String ?? "https://commons.wikimedia.org/"
                films.append(Film(id:id,title:title.replacingOccurrences(of:"File:",with:""),description:"Video mở từ Wikimedia Commons",poster:(info["thumburl"] as? String).flatMap { URL(string:$0) },video:video,credit:"\(artist) • \(license) • \(source)"))
            }
            notice = "Nguồn mở • Nội dung phụ thuộc giấy phép và khu vực."
        } catch { films += cached.filter { old in !films.contains { $0.id == old.id } }; notice = "Không tải được Commons. Đang dùng danh mục đã lưu." }
        await loadArchive()
        for old in cached where !films.contains(where: { $0.id == old.id }) { films.append(old) }
        notice = films.count > 2 ? "\(films.count) nội dung • Nguồn mở" : "Chưa tìm được phim từ API. Kéo xuống để thử lại."
    }
    func loadArchive() async {
        do {
            var c = URLComponents(string: "https://archive.org/advancedsearch.php")!
            c.queryItems = [URLQueryItem(name:"q",value:"collection:feature_films AND mediatype:movies AND (licenseurl:*publicdomain* OR licenseurl:*creativecommons*)"), URLQueryItem(name:"fl[]",value:"identifier"), URLQueryItem(name:"rows",value:"60"), URLQueryItem(name:"output",value:"json")]
            let (data, _) = try await URLSession.shared.data(from:c.url!)
            let root = try JSONSerialization.jsonObject(with:data) as? [String:Any]
            let docs = (root?["response"] as? [String:Any])?["docs"] as? [[String:Any]] ?? []
            for doc in docs {
                guard let id = doc["identifier"] as? String, id.range(of:"^[A-Za-z0-9._-]+$",options:.regularExpression) != nil else { continue }
                do {
                    let (data, _) = try await URLSession.shared.data(from:URL(string:"https://archive.org/metadata/"+id)!)
                    let root = try JSONSerialization.jsonObject(with:data) as? [String:Any]
                    guard let m = root?["metadata"] as? [String:Any], let license = m["licenseurl"] as? String, let l = URL(string:license), l.host == "creativecommons.org", ["/publicdomain/zero/1.0/","/publicdomain/mark/1.0/"].contains(l.path + (l.path.hasSuffix("/") ? "" : "/")), let title = m["title"] as? String, let files = root?["files"] as? [[String:Any]], let file = files.first(where: { ($0["name"] as? String ?? "").lowercased().hasSuffix(".mp4") }), let name = file["name"] as? String else { continue }
                    let video = URL(string:"https://archive.org/download/"+id+"/")!.appendingPathComponent(name)
                    let film = Film(id:"archive-"+id,title:title,description:"Phim từ Internet Archive • kiểm tra quyền theo khu vực.",poster:URL(string:"https://archive.org/services/img/"+id),video:video,credit:license+" • https://archive.org/details/"+id)
                    if !films.contains(where:{$0.id == film.id}) { films.append(film) }
                } catch { continue }
            }
        } catch { notice += " • Archive chưa tải được." }
    }

}

@main struct CinemaApp: App {
    @StateObject private var library = Library()
    var body: some Scene { WindowGroup { Home().environmentObject(library).preferredColorScheme(.dark) } }
}
struct Home: View {
    @EnvironmentObject var library: Library
    @State private var search = ""
    @State private var tab = 0
    @State private var selected: Film?
    var filtered: [Film] { library.films.filter { (tab != 1 || library.favorites.contains($0.id)) && (tab != 3 || library.history[$0.id] != nil) && (search.isEmpty || $0.title.localizedCaseInsensitiveContains(search)) } }
    var body: some View {
        TabView(selection:$tab) {
            catalog.tabItem { Label("Khám phá",systemImage:"play.rectangle.fill") }.tag(0)
            catalog.tabItem { Label("Yêu thích",systemImage:"heart.fill") }.tag(1)
            catalog.tabItem { Label("Đang xem",systemImage:"clock") }.tag(3)
            NavigationStack { Form { Section("Nguồn phim") { Link("Internet Archive",destination:URL(string:"https://archive.org/details/feature_films")!); Link("WikiFlix – Kho phim đầy đủ",destination:URL(string:"https://wikiflix.toolforge.org/")!); Link("Wikimedia Commons",destination:URL(string:"https://commons.wikimedia.org/")!) }; Section("Ứng dụng") { Text("KenDy Cinema 1.2 • Không phải dịch vụ Netflix. Chỉ sử dụng nguồn được cấp phép.") } }.navigationTitle("Cài đặt") }.tabItem { Label("Thông tin",systemImage:"gearshape") }.tag(2)
        }.tint(.orange).task { await library.load() }.sheet(item:$selected) { FilmDetail(film:$0) }
    }
    var catalog: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment:.leading,spacing:20) {
                    Text("KEN DY / CINEMA").font(.system(size:12,weight:.heavy,design:.monospaced)).tracking(4).foregroundStyle(.orange)
                    Text(tab == 1 ? "Phim của bạn" : tab == 3 ? "Xem tiếp" : "Thế giới điện ảnh").font(.largeTitle.bold())
                    if library.loading { ProgressView("Đang tải nguồn phim…") }
                    if tab == 0 { HStack { Text("\(library.films.count) nội dung").font(.headline); Spacer(); Button { Task { await library.load() } } label: { Label("Cập nhật",systemImage:"arrow.clockwise") }.disabled(library.loading) } }
                    if !library.notice.isEmpty { Text(library.notice).font(.caption).foregroundStyle(.secondary) }
                    if filtered.isEmpty && !library.loading { ContentUnavailableView("Chưa có nội dung",systemImage:"film") }
                    LazyVGrid(columns:[GridItem(.adaptive(minimum:150),spacing:14)],spacing:20) {
                        ForEach(filtered) { film in
                            Button { selected = film } label: {
                                VStack(alignment:.leading,spacing:8) {
                                    ZStack { RoundedRectangle(cornerRadius:16).fill(LinearGradient(colors:[.orange.opacity(0.35),.black],startPoint:.topLeading,endPoint:.bottomTrailing)); if let poster = film.poster { AsyncImage(url:poster) { img in img.resizable().scaledToFill() } placeholder: { Image(systemName:"film").font(.largeTitle) } } else { Image(systemName:"play.circle").font(.system(size:44)).foregroundStyle(.orange) } }.frame(height:200).clipShape(RoundedRectangle(cornerRadius:16))
                                    Text(film.title).font(.headline).lineLimit(2).foregroundStyle(.primary)
                                    Text("Nguồn mở").font(.caption).foregroundStyle(.secondary)
                                }
                            }.buttonStyle(.plain)
                        }
                    }
                }.padding(20)
            }.background(Color(red:0.045,green:0.045,blue:0.06)).searchable(text:$search,prompt:"Tìm phim").refreshable { await library.load() }.navigationBarTitleDisplayMode(.inline)
        }
    }
}
struct FilmDetail: View {
    let film: Film
    @EnvironmentObject var library: Library
    @Environment(\.dismiss) var dismiss
    @State private var player: AVPlayer?
    @State private var playbackError = false
    private let ticker = Timer.publish(every: 5, on: .main, in: .common).autoconnect()
    var body: some View {
        NavigationStack {
            ScrollView { VStack(alignment:.leading,spacing:18) {
                if let player { VideoPlayer(player:player).frame(height:250) } else { ZStack { RoundedRectangle(cornerRadius:18).fill(.orange.opacity(0.15)); Image(systemName:"play.circle.fill").font(.system(size:64)).foregroundStyle(.orange) }.frame(height:230) }
                Text(film.title).font(.largeTitle.bold()); Text(film.description).foregroundStyle(.secondary)
                Button { playbackError = false; let p = AVPlayer(url:film.video); player = p; if let seconds = library.history[film.id] { p.seek(to:CMTime(seconds:seconds,preferredTimescale:600)) }; p.play() } label: { Label(library.history[film.id] == nil ? "Phát video" : "Xem tiếp",systemImage:"play.fill").frame(maxWidth:.infinity).padding(10) }.buttonStyle(.borderedProminent).tint(.orange)
                Button { library.toggle(film.id) } label: { Label(library.favorites.contains(film.id) ? "Bỏ yêu thích" : "Lưu yêu thích",systemImage:"heart") }.buttonStyle(.bordered)
                if playbackError { Text("Không phát được video. Hãy thử lại hoặc mở nguồn gốc.").foregroundStyle(.red) }; Text(film.credit).font(.footnote).textSelection(.enabled)
                Link("Mở nguồn video",destination:film.video)
            }.padding() }.toolbar { ToolbarItem(placement:.topBarTrailing) { Button("Đóng") { dismiss() } } }.onReceive(ticker) { _ in if let p = player { if p.currentItem?.status == .failed { playbackError = true }; if p.currentTime().seconds > 0 { library.save(film.id,p.currentTime().seconds) } } }.onDisappear { if let p = player, p.currentTime().seconds > 0 { library.save(film.id,p.currentTime().seconds) }; player?.pause() }
        }
    }
}
