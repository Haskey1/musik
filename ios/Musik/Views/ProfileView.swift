import SwiftUI

/// The sub-screens of the profile. The tab itself is only a short menu; every group of
/// settings lives on its own screen (see ProfileSections.swift).
enum ProfileSection: String, Hashable {
    case taste, statistics, playback, storage, hidden, share, server, replacements
}

struct ProfileView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var offline: OfflineStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @ScaledMetric(relativeTo: .largeTitle) private var headerSize: CGFloat = 35
    @ScaledMetric(relativeTo: .title) private var tasteTitleSize: CGFloat = 33

    @State private var profile: Profile?
    @State private var replacementsToReview = 0

    private let titleColor = Color(hex: 0xFFF5EB)
    private let cardColor = Color(hex: 0x201A16)
    private let borderColor = Color(hex: 0x372B23)

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                header.padding(.bottom, 12)
                tasteCard.padding(.bottom, 8)
                shortcuts.padding(.bottom, 18)
                settings.padding(.bottom, 8)
                replacementLink
            }
            .padding(.horizontal, 18)
            .padding(.bottom, 18)
        }
        .resetScrollOnReselect(tab: 3)
        .foregroundStyle(Theme.cream)
        .background {
            EllipticalGradient(colors: [Color(hex: 0x412719), Theme.background],
                               center: .topLeading, endRadiusFraction: 0.53)
                .ignoresSafeArea()
        }
        .navigationTitle("Профиль")
        .toolbar(.hidden, for: .navigationBar)
        .refreshable { await loadProfile() }
        .task { await loadProfile() }
    }

    private var header: some View {
        HStack(spacing: 12) {
            Text("Профиль")
                .font(.system(size: headerSize, weight: .bold))
                .tracking(-0.055 * headerSize)
                .foregroundStyle(titleColor)
                .accessibilityAddTraits(.isHeader)

            Spacer(minLength: 0)

            NavigationLink(value: Route.profile(.server)) {
                Image(systemName: "person")
                    .font(.system(size: 17, weight: .medium))
                    .frame(width: 44, height: 44)
                    .background(Color(hex: 0x3A271B), in: Circle())
                    .overlay { Circle().strokeBorder(Color(hex: 0x674632)) }
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Сервер и аккаунт")
        }
        .frame(minHeight: 60)
    }

    private var tasteCard: some View {
        let shape = RoundedRectangle(cornerRadius: 22, style: .continuous)

        return NavigationLink(value: Route.profile(.taste)) {
            VStack(alignment: .leading, spacing: 9) {
                Label("Радио", systemImage: "dot.radiowaves.left.and.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Theme.accentBright)

                Text("Твой\nмузыкальный вкус")
                    .font(.custom("Georgia", fixedSize: tasteTitleSize))
                    .tracking(-0.04 * tasteTitleSize)
                    .fixedSize(horizontal: false, vertical: true)

                HStack(alignment: .bottom, spacing: 12) {
                    VStack(alignment: .leading, spacing: 7) {
                        Text(tasteStatus)
                            .font(.caption)
                            .fixedSize(horizontal: false, vertical: true)
                        if let confidence {
                            GeometryReader { geometry in
                                Capsule()
                                    .fill(Theme.accentBright)
                                    .frame(width: geometry.size.width * CGFloat(confidence))
                            }
                            .background(Color(hex: 0x79543D), in: Capsule())
                            .clipShape(Capsule())
                            .frame(width: 92, height: 3)
                        }
                    }

                    Spacer(minLength: 0)

                    Image(systemName: "arrow.up.right")
                        .font(.system(size: 16, weight: .medium))
                        .frame(width: 20, height: 20)
                }
                .foregroundStyle(Color(hex: 0xF4D0B4))
                .padding(.top, 5)
            }
            .multilineTextAlignment(.leading)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background {
                LinearGradient(stops: [
                    .init(color: Color(hex: 0x56341F), location: 0),
                    .init(color: Color(hex: 0x372418), location: 0.7),
                    .init(color: Color(hex: 0x2B1D15), location: 1)
                ], startPoint: .topLeading, endPoint: .bottomTrailing)
                .overlay(alignment: .topTrailing) {
                    recordGrooves
                        .accessibilityHidden(true)
                }
                .allowsHitTesting(false)
            }
            .clipShape(shape)
            .overlay { shape.strokeBorder(Color(hex: 0x775035)) }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Радио, твой музыкальный вкус")
        .accessibilityValue(confidence.map {
            "\(tasteStatus), \($0.formatted(.percent.precision(.fractionLength(0))))"
        } ?? tasteStatus)
    }

    private var recordGrooves: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            var grooves = Path()
            for radius in stride(from: CGFloat(5), through: 95, by: 9) {
                grooves.addEllipse(in: CGRect(x: center.x - radius, y: center.y - radius,
                                              width: radius * 2, height: radius * 2))
            }
            context.stroke(grooves, with: .color(Color(hex: 0xFFAE6C).opacity(0.31)), lineWidth: 1)
        }
        .frame(width: 190, height: 190)
        .mask { LinearGradient(colors: [.white, .white.opacity(0.2)], startPoint: .topLeading, endPoint: .bottomTrailing) }
        .offset(x: 57, y: -19)
    }

    private var shortcuts: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 8))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 8))

        return layout {
            shortcut(.statistics, "Статистика", "chart.bar.xaxis", subtitle: "Неделя и год")
            shortcut(.share, "Share radio", "waveform", subtitle: "Эфир для друзей")
        }
    }

    private func shortcut(_ section: ProfileSection, _ title: String, _ icon: String,
                          subtitle: String) -> some View {
        let shape = RoundedRectangle(cornerRadius: 17, style: .continuous)

        return NavigationLink(value: Route.profile(section)) {
            VStack(alignment: .leading, spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Theme.accentBright)
                    .frame(height: 16)
                    .padding(.bottom, 3)
                    .accessibilityHidden(true)
                Text(title).font(.subheadline.weight(.semibold))
                Text(subtitle).font(.caption2).foregroundStyle(Theme.muted)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, minHeight: 58, alignment: .topLeading)
            .padding(12)
            .background(cardColor, in: shape)
            .overlay { shape.strokeBorder(borderColor) }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }

    private var settings: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)

        return VStack(alignment: .leading, spacing: 7) {
            Text("Настройки")
                .font(.caption.weight(.semibold))
                .foregroundStyle(Theme.muted)
                .padding(.leading, 3)
                .accessibilityAddTraits(.isHeader)

            VStack(spacing: 0) {
                row(.playback, "Воспроизведение", "play", subtitle: "Качество, переходы, вибрация")
                settingsDivider
                row(.storage, "Загрузки и память", "arrow.down.to.line", subtitle: storageSubtitle)
                settingsDivider
                row(.hidden, "Скрыто и реже", "eye.slash", subtitle: "Треки и артисты")
            }
            .background(cardColor, in: shape)
            .clipShape(shape)
            .overlay { shape.strokeBorder(borderColor) }
        }
    }

    private var settingsDivider: some View {
        Rectangle()
            .fill(borderColor)
            .frame(height: 1)
            .padding(.leading, 49)
            .accessibilityHidden(true)
    }

    private var replacementLink: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        let subtitle = replacementsToReview == 0 ? "Поиск и проверка версий"
            : "\(replacementsToReview) \(tracksWord(replacementsToReview)) на проверке"

        return row(.replacements, "Замены треков", "arrow.triangle.2.circlepath", subtitle: subtitle)
            .background(cardColor, in: shape)
            .overlay { shape.strokeBorder(borderColor) }
    }

    private func row(_ section: ProfileSection, _ title: String, _ icon: String,
                     subtitle: String) -> some View {
        NavigationLink(value: Route.profile(section)) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Theme.accentBright)
                    .frame(width: 29, height: 29)
                    .background(Color(hex: 0x39271E), in: RoundedRectangle(cornerRadius: 9))
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.subheadline.weight(.semibold))
                    Text(subtitle).font(.caption2).foregroundStyle(Theme.muted)
                }
                .fixedSize(horizontal: false, vertical: true)

                Spacer(minLength: 0)

                Image(systemName: "chevron.right")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundStyle(Theme.muted)
                    .frame(width: 12)
                    .accessibilityHidden(true)
            }
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .frame(minHeight: 50)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }

    private var tasteStatus: String {
        let status = Labels.maturity(profile?.maturity ?? player.maturity)
        return status.prefix(1).uppercased() + String(status.dropFirst())
    }

    private var confidence: Double? {
        profile.map { min(1, max(0, $0.confidence ?? 0)) }
    }

    private var storageSubtitle: String {
        let n = offline.savedTracks.count
        return n == 0 ? "Ничего не сохранено" : "\(n) \(tracksWord(n)) · \(formatBytes(offline.totalBytes))"
    }

    private func loadProfile() async {
        async let replacements = try? app.api.trackReplacements()
        profile = (try? await app.api.profile()) ?? profile
        if let latest = await replacements {
            replacementsToReview = latest.filter { $0.status == "review" }.count
        }
    }
}
