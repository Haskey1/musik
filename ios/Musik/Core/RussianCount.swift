import Foundation

enum RussianCount {
    static func form(_ number: Int, _ one: String, _ few: String, _ many: String) -> String {
        let n = number.magnitude
        if (11...14).contains(n % 100) { return many }
        switch n % 10 {
        case 1: return one
        case 2...4: return few
        default: return many
        }
    }

    static func tracks(_ n: Int) -> String { form(n, "трек", "трека", "треков") }
    static func versions(_ n: Int) -> String { form(n, "версия", "версии", "версий") }
    static func plays(_ n: Int) -> String { form(n, "прослушивание", "прослушивания", "прослушиваний") }
    static func artists(_ n: Int) -> String { form(n, "артист", "артиста", "артистов") }
    static func albums(_ n: Int) -> String { form(n, "альбом", "альбома", "альбомов") }
    static func days(_ n: Int) -> String { form(n, "день", "дня", "дней") }
    static func hours(_ n: Int) -> String { form(n, "час", "часа", "часов") }
    static func minutes(_ n: Int) -> String { form(n, "минута", "минуты", "минут") }
}
