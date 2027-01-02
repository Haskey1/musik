import XCTest

#if targetEnvironment(simulator)
@MainActor
final class DesignReviewUI: XCTestCase {
    let app = XCUIApplication()

    private func start(large: Bool = false) {
        continueAfterFailure = false
        app.launchArguments = ["-baseURL", "http://127.0.0.1:19877", "-sessionId", "qa"]
        if large { app.launchArguments += ["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryXXL"] }
        app.launch()
        XCTAssertTrue(app.tabBars.firstMatch.waitForExistence(timeout: 20))
    }

    private func capture(_ name: String) {
        let shot = XCTAttachment(screenshot: app.screenshot())
        shot.name = name
        shot.lifetime = .keepAlways
        add(shot)
    }

    private func visible(_ element: XCUIElement) {
        let condition = NSPredicate(format: "exists == true AND hittable == true")
        let ready = XCTNSPredicateExpectation(predicate: condition, object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 6), .completed, element.description)
    }

    func testLargeTextAndSearch() {
        start(large: true)
        visible(app.buttons["Включить радио"].firstMatch)
        capture("xxl")
        app.tabBars.firstMatch.buttons["Библиотека"].tap()
        let search = app.buttons["Найти в библиотеке"].firstMatch
        visible(search)
        // Tap 19 pt from the centre, outside the glyph but within a 44 pt target.
        search.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .withOffset(CGVector(dx: -19, dy: 0)).tap()
        let field = app.textFields.firstMatch
        visible(field)
        field.tap()
        field.typeText("999999")
        visible(app.staticTexts["Ничего не найдено"].firstMatch)
        app.buttons["Закрыть поиск"].firstMatch.tap()
        visible(search)
    }

    func testPager() {
        start()
        let morning = app.buttons["Утренний выпуск"].firstMatch
        let radio = app.buttons["Радио"].firstMatch
        let play = app.buttons["Включить радио"].firstMatch
        visible(play)
        capture("home")
        morning.tap()
        visible(app.buttons["Слушать"].firstMatch)
        XCTAssertTrue(morning.isSelected)
        capture("morning")
        radio.tap()
        visible(play)
        XCTAssertTrue(radio.isSelected)
        let left = app.coordinate(withNormalizedOffset: CGVector(dx: 0.18, dy: 0.30))
        let right = app.coordinate(withNormalizedOffset: CGVector(dx: 0.87, dy: 0.30))
        left.press(forDuration: 0.12, thenDragTo: right)
        visible(app.buttons["Слушать"].firstMatch)
        XCTAssertTrue(morning.isSelected)
        right.press(forDuration: 0.12, thenDragTo: left)
        visible(play)
        XCTAssertTrue(radio.isSelected)
    }

    func testLastMorningTrackClearsMiniPlayer() {
        checkLastMorningTrack(large: false)
    }

    func testLastMorningTrackClearsMiniPlayerAtXXL() {
        checkLastMorningTrack(large: true)
    }

    private func checkLastMorningTrack(large: Bool) {
        start(large: large)
        let mini = app.buttons["mini-player-open"].firstMatch
        visible(mini)
        let morning = app.buttons["Утренний выпуск"].firstMatch
        visible(morning)
        morning.tap()
        let archive = app.buttons["Список треков и архив"].firstMatch
        visible(archive)
        archive.tap()
        visible(app.buttons["Сохранить выпуск на телефон"].firstMatch)
        app.swipeUp()
        app.swipeUp()
        let menu = app.buttons["Действия с треком «Трек 9»"].firstMatch
        visible(menu)
        visible(mini)
        XCTAssertLessThanOrEqual(menu.frame.maxY, mini.frame.minY)
        capture(large ? "morning-end-xxl" : "morning-end")
        menu.tap()
        visible(app.buttons["Радио от трека"].firstMatch)
    }

    func testAccountEdgeAndLyrics() {
        start()
        let mini = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Проверка длинного'")).firstMatch
        visible(mini)
        mini.tap()
        let menu = app.buttons["Меню трека"].firstMatch
        visible(menu)
        menu.tap()
        app.buttons["Текст"].firstMatch.tap()
        visible(app.staticTexts["Текста нет"].firstMatch)
        // The empty pane is short. A full downward flick may dismiss the sheet.
        let lower = app.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.62))
        let end = app.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.78))
        lower.press(forDuration: 0.1, thenDragTo: end, withVelocity: .slow, thenHoldForDuration: 0.4)
        visible(menu)
        menu.tap()
        app.buttons["Дальше"].firstMatch.tap()
        visible(app.staticTexts["Дальше в радио"].firstMatch)
        app.swipeDown()
        let close = app.buttons["Свернуть плеер"].firstMatch
        visible(close)
        close.tap()
        app.tabBars.firstMatch.buttons["Профиль"].tap()
        let account = app.buttons["Сервер и аккаунт"].firstMatch
        visible(account)
        account.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            .withOffset(CGVector(dx: -19, dy: 0)).tap()
        visible(app.buttons["Выйти"].firstMatch)
    }

    func testPlayerAndTabs() {
        start()
        let mini = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Проверка длинного'")).firstMatch
        visible(mini)
        mini.tap()
        let close = app.buttons["Свернуть плеер"].firstMatch
        visible(close)
        for name in ["Предыдущий трек", "Следующий трек", "Дизлайк и пропустить"] {
            let item = app.buttons[name].firstMatch
            visible(item)
            XCTAssertGreaterThanOrEqual(item.frame.width, 44, name)
            XCTAssertGreaterThanOrEqual(item.frame.height, 44, name)
        }
        capture("player")
        app.swipeUp()
        visible(app.staticTexts["Дальше в радио"].firstMatch)
        capture("queue")
        app.swipeDown()
        visible(close)
        close.tap()
        visible(mini)
        let top = app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.28))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.45, dy: 0.76))
            .press(forDuration: 0.1, thenDragTo: top, withVelocity: .slow, thenHoldForDuration: 0.4)
        let days = app.staticTexts["Дни недели"].firstMatch
        visible(days)
        capture("shelves")
        let tabs = app.tabBars.firstMatch.buttons
        tabs["Библиотека"].tap()
        for title in ["Артисты", "Альбомы", "Любимое", "Треки"] {
            let item = app.buttons[title].firstMatch
            visible(item)
            item.tap()
            XCTAssertTrue(item.isSelected, title)
            XCTAssertGreaterThanOrEqual(item.frame.height, 44)
        }
        capture("library")
        tabs["Сохранённые"].tap()
        visible(app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Сохранить на телефон'")).firstMatch)
        capture("saved")
        tabs["Профиль"].tap()
        visible(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Поделиться радио'")).firstMatch)
        capture("profile")
        tabs["Главная"].tap()
        visible(days)
    }
}
#endif
