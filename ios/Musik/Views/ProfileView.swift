import SwiftUI

/// The sub-screens of the profile. The tab itself is only a short menu; every group of
/// settings lives on its own screen (see ProfileSections.swift).
enum ProfileSection: String, Hashable {
    case taste, statistics, playback, storage, hidden, share, server, replacements, services
}

struct ProfileView: View {
    @EnvironmentObject var app: AppState
    @EnvironmentObject var player: PlayerController
    @EnvironmentObject var offline: OfflineStore
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    @State private var profile: Profile?
    @State private var replacementsToReview = 0

    private let cardColor = CollectionStyle.surface
    private let borderColor = CollectionStyle.border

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
        .collectionScreen("Профиль", root: true)
        .refreshable { await loadProfile() }
        .task { await loadProfile() }
    }

    private var header: some View {
        CollectionHeader(title: "Профиль") {
            NavigationLink(value: Route.profile(.server)) {
                Image(systemName: "person").tapTarget()
            }
            .accessibilityLabel("Сервер и аккаунт")
        }
    }

    private var tasteCard: some View {
        NavigationLink(value: Route.profile(.taste)) {
            CollectionHero(icon: "dot.radiowaves.left.and.right", label: "Радио",
                           title: "Твой\nмузыкальный вкус", detail: tasteStatus,
                           linked: true, progress: confidence)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Радио, твой музыкальный вкус")
        .accessibilityValue(confidence.map {
            "\(tasteStatus), уверенность рекомендаций \($0.formatted(.percent.precision(.fractionLength(0))))"
        } ?? tasteStatus)
    }

    private var shortcuts: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(spacing: 8))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 8))

        return layout {
            shortcut(.statistics, "Статистика", "chart.bar.xaxis", subtitle: "Неделя и год")
            shortcut(.share, "Поделиться радио", "waveform", subtitle: "Эфир для друзей")
        }
    }

    private func shortcut(_ section: ProfileSection, _ title: String, _ icon: String,
                          subtitle: String) -> some View {
        NavigationLink(value: Route.profile(section)) {
            CollectionShortcut(icon: icon, title: title, subtitle: subtitle)
        }
        .buttonStyle(.plain)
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
                row(.services, "Сервисы", "link", subtitle: "Яндекс Музыка и VK Музыка")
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
                    .background(Color(light: 0xF7E3D1, dark: 0x39271E), in: RoundedRectangle(cornerRadius: 9))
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
        Self.displayConfidence(profile?.confidence)
    }

    static func displayConfidence(_ value: Double?) -> Double? {
        guard let value, value.isFinite else { return nil }
        return min(1, max(0, value))
    }

    private var storageSubtitle: String {
        let n = offline.saved.count
        return n == 0 ? "Ничего не сохранено" : "\(n) \(tracksWord(n)) · \(formatBytes(offline.totalBytes))"
    }

    private func loadProfile() async {
        async let replacements = try? app.api.trackReplacements()
        profile = (try? await app.api.profile()) ?? profile
        let latest = await replacements
        if let latest {
            replacementsToReview = latest.filter { $0.status == "review" }.count
        }
    }
}
