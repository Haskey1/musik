import SwiftUI
import UIKit

struct RecapHours: View {
    let story: RecapStory
    let accent: Color
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var entered = false

    var body: some View {
        VStack {
            HStack(alignment: .bottom, spacing: 4) {
                ForEach(story.hours.indices, id: \.self) { i in
                    let ratio = CGFloat(story.hours[i]) / CGFloat(max(1, story.hours.max() ?? 1))
                    Capsule().fill(i == story.peak ? accent : Theme.cream.opacity(0.44))
                        .frame(height: 4 + (entered || reduced ? 130 * ratio : 0))
                        .animation(reduced ? nil : .easeOut(duration: 0.6).delay(0.025 * Double(i)), value: entered)
                }
            }.frame(height: 134, alignment: .bottom)
            HStack {
                Text("00"); Spacer(); Text("06"); Spacer(); Text("12"); Spacer(); Text("18"); Spacer(); Text("24")
            }.font(.caption.monospacedDigit())
        }.padding().accessibilityHidden(true).onAppear { entered = true }
    }
}

struct RecapCalendar: View {
    let story: RecapStory
    let accent: Color
    @State private var entered = false
    @Environment(\.accessibilityReduceMotion) private var reduced

    // Monday through Sunday, with real gaps between listening days.
    private var cells: [Int] {
        let calendar = Calendar(identifier: .gregorian)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.dateFormat = "yyyy-MM-dd"
        guard let start = story.days.first.flatMap({ formatter.date(from: $0) }),
              let end = story.days.last.flatMap({ formatter.date(from: $0) }),
              let last = story.days.firstIndex(of: story.streakEnd) else { return [] }
        let series = Set(story.days.prefix(last + 1).suffix(story.streak))
        let active = Set(story.days)
        let span = min(366, max(0, calendar.dateComponents([.day], from: start, to: end).day ?? 0))
        var cells = Array(repeating: -1, count: (calendar.component(.weekday, from: start) + 5) % 7)
        for offset in 0...span {
            guard let date = calendar.date(byAdding: .day, value: offset, to: start) else { continue }
            let key = formatter.string(from: date)
            cells.append(series.contains(key) ? 2 : active.contains(key) ? 1 : 0)
        }
        return cells
    }

    var body: some View {
        let days = cells
        let columns = days.count > 140 ? 21 : days.count > 70 ? 14 : 7
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 5), count: columns), spacing: 5) {
            ForEach(days.indices, id: \.self) { i in
                let color = days[i] == 2 ? accent : Theme.cream.opacity(days[i] == 1 ? 0.52 : 0.13)
                RoundedRectangle(cornerRadius: 4).fill(color)
                    .aspectRatio(1, contentMode: .fit)
                    .opacity(days[i] < 0 ? 0 : (entered || reduced ? 1 : 0.08))
                    .animation(reduced ? nil : .easeOut(duration: 0.3).delay(Double(i) / Double(days.count)), value: entered)
            }
        }
        .frame(maxWidth: columns == 7 ? 194 : 308)
        .onAppear { entered = true }
        .accessibilityHidden(true)
    }
}

struct RecapPoster: View {
    let recap: RecapPayload

    private var tint: Color {
        let hue = Double((recap.trackOfYear?.trackId ?? 0) % 360) / 360
        return Color(hue: hue, saturation: 0.65, brightness: 0.96)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("musik").font(.display(28))
                Spacer()
                Text(String(recap.year)).font(.display(28))
            }
            Spacer()
            Text("\(Int(recap.stats.listenedSeconds / 60).formatted()) мин")
                .font(.display(54)).lineLimit(1).minimumScaleFactor(0.55)
            if let s = recap.story {
                Text("Разных треков · \(s.tracks)" + (s.tempo > 0 ? "    \(s.tempo) BPM" : ""))
                if let c = s.character { Text(c.name).font(.display(32)) }
            }
            Divider().overlay(.white.opacity(0.35))
            if let t = recap.trackOfYear { field("ТРЕК", "\(t.artist) — \(t.title)") }
            if let a = recap.artistOfYear { field("АРТИСТ", a.artist) }
            if let s = recap.story, !s.album.isEmpty { field("АЛЬБОМ", "\(s.albumArtist) — \(s.album)") }
            Spacer()
            Text("Так звучал мой \(String(recap.year))").font(.headline)
        }
        .foregroundStyle(Theme.cream).padding(32)
        .frame(width: 390, height: 693, alignment: .leading)
        .background {
            ZStack {
                Color.black
                RadialGradient(colors: [tint.opacity(0.72), .clear], center: .topTrailing, startRadius: 0, endRadius: 520)
                ForEach(0..<9) { i in
                    Circle().stroke(tint.opacity(0.28), lineWidth: 2)
                        .frame(width: CGFloat(180 + 26 * i)).offset(x: 160, y: -235)
                }
                RadialGradient(colors: [tint.opacity(0.4), .clear], center: .bottomLeading, startRadius: 0, endRadius: 330)
            }.clipped()
        }
        .clipped()
        .dynamicTypeSize(.large)
    }

    private func field(_ name: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(name).font(.caption.bold()).tracking(2).opacity(0.75)
            Text(value).font(.title2.bold()).lineLimit(2).minimumScaleFactor(0.72)
        }
    }
}

struct RecapShareSheet: UIViewControllerRepresentable {
    let image: UIImage
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: [image], applicationActivities: nil)
    }
    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
