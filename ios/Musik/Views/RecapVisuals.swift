import SwiftUI
import UIKit

struct RecapHours: View {
    let story: RecapStory
    let accent: Color
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        VStack {
            RecapTimeline { time in
                let cursor = Double(story.peak) * RecapClock.ramp(time / 4.5)
                HStack(alignment: .bottom, spacing: 4) {
                    ForEach(story.hours.indices, id: \.self) { i in
                        bar(i, cursor: cursor, time: time)
                    }
                }.frame(height: 148, alignment: .bottom)
            }
            HStack {
                Text("00"); Spacer(); Text("06"); Spacer(); Text("12"); Spacer(); Text("18"); Spacer(); Text("24")
            }.font(.caption.monospacedDigit())
        }.padding().accessibilityHidden(true)
    }

    private func bar(_ i: Int, cursor: Double, time: Double) -> some View {
        let ratio = Double(story.hours[i]) / Double(max(1, story.hours.max() ?? 1))
        let rise = RecapClock.ramp((time - Double(i) * 0.088) / 0.72)
        let highlight = max(0, 1 - abs(Double(i) - cursor) / 1.65)
        let pulse = reduced ? 0 : 6 * (1 + sin(time * 3))
        return Capsule().fill(i == story.peak ? accent : Theme.cream.opacity(0.36 + 0.58 * highlight))
            .frame(height: 4 + rise * ratio * (128 + pulse * highlight))
            .shadow(color: accent.opacity(0.75 * highlight), radius: 8)
    }
}

struct RecapCalendar: View {
    let days: [Int]
    let accent: Color

    // Monday through Sunday, with real gaps between listening days.
    nonisolated static func cells(dates: [String], streak: Int, endDate: String) -> [Int] {
        let calendar = Calendar(identifier: .gregorian)
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = calendar
        formatter.dateFormat = "yyyy-MM-dd"
        guard let start = dates.first.flatMap({ formatter.date(from: $0) }),
              let end = dates.last.flatMap({ formatter.date(from: $0) }),
              let last = dates.firstIndex(of: endDate) else { return [] }
        let series = Set(dates.prefix(last + 1).suffix(streak))
        let active = Set(dates)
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
        let columns = days.count > 140 ? 21 : days.count > 70 ? 14 : 7
        let rows = max(1, (days.count + columns - 1) / columns)
        RecapTimeline { time in
            Canvas { context, size in
                let cursor = Double(days.count) * RecapClock.ramp(time / 5.2)
                let pitch = (size.width + 5) / CGFloat(columns)
                for i in days.indices where days[i] >= 0 {
                    let phase = RecapClock.ramp((cursor - Double(i)) / 2 + 0.5)
                    let scale = 0.75 + 0.25 * phase + 0.38 * sin(.pi * phase)
                    let side = (pitch - 5) * CGFloat(scale)
                    let inset = (pitch - 5 - side) / 2
                    let rect = CGRect(x: CGFloat(i % columns) * pitch + inset,
                                      y: CGFloat(i / columns) * pitch + inset, width: side, height: side)
                    let color = days[i] == 2 ? accent : Theme.cream.opacity(days[i] == 1 ? 0.52 : 0.13)
                    context.opacity = 0.09 + 0.91 * phase
                    context.fill(Path(roundedRect: rect, cornerRadius: 4), with: .color(color))
                }
            }
        }
        .aspectRatio(CGFloat(columns) / CGFloat(rows), contentMode: .fit)
        .frame(maxWidth: columns == 7 ? 194 : 308)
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
