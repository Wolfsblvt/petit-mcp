import Foundation
@testable import PlanetCore
import XCTest

final class CalendarReminderTests: XCTestCase {
    func testGermanReminderQuestionsAreExplicitAndReadOnly() {
        XCTAssertEqual(ReminderRequest("Welche Erinnerungen habe ich?", playerLanguage: "de-DE"), .list)
        XCTAssertEqual(ReminderRequest("Zeig mir meine Erinnerungen.", playerLanguage: "de"), .list)
        XCTAssertEqual(ReminderRequest("Hilfe zu Erinnerungen", playerLanguage: "de"), .help)
        XCTAssertNil(ReminderRequest("Welche Erinnerungen habe ich?", playerLanguage: "en"))
        XCTAssertNil(ReminderRequest("Erinnere mich daran, was ich gestern schrieb", playerLanguage: "de"))
        XCTAssertNil(ReminderRequest("Erinnere mich bitte daran, was ich gestern schrieb", playerLanguage: "de"))
    }

    func testGermanReminderCommandsRequireAnExplicitDayAndClockTime() {
        XCTAssertEqual(ReminderRequest("Erinnere mich morgen um 19 Uhr an Beat Boogie", playerLanguage: "de-DE"),
                       .scheduleOn(target: "beat boogie", day: .relative(1), hour: 19, minute: 0, changing: false))
        XCTAssertEqual(ReminderRequest("Verschieb die Erinnerung an Beat Boogie auf 2028-02-29 um 18:30 Uhr", playerLanguage: "de"),
                       .scheduleOn(target: "beat boogie", day: .date("2028-02-29"), hour: 18, minute: 30, changing: true))
        XCTAssertEqual(ReminderRequest("Lösch die Erinnerung an den Markt", playerLanguage: "de"),
                       .cancelNamed(target: "den markt"))
        XCTAssertEqual(ReminderRequest.withoutArticle("den markt", playerLanguage: "de"), "markt")
        XCTAssertNil(ReminderRequest.withoutArticle("beat boogie", playerLanguage: "de"))
        XCTAssertEqual(ReminderRequest("Cancel my reminder for Lantern Walk", playerLanguage: "de"),
                       .cancel(target: "lantern walk"))
        for unclear in ["Erinnere mich morgen an Beat Boogie", "Erinnere mich um 19 Uhr an Beat Boogie",
                        "Erinnere mich morgen um 25 Uhr an Beat Boogie", "Erinnere mich am 2027-02-29 um 19 Uhr an Beat Boogie",
                        "Erinnere mich morgen um 19 Uhr", "Lösch die Erinnerung", "Verschieb die Erinnerung an den Markt"] {
            XCTAssertEqual(ReminderRequest(unclear, playerLanguage: "de"), .help, unclear)
        }
        XCTAssertNil(ReminderRequest("Im Guide steht: Erinnere mich morgen um 19 Uhr an Beat Boogie", playerLanguage: "de"))
    }

    func testLanguageWithoutReminderPhrasesCanUseEnglishCommands() {
        XCTAssertEqual(ReminderRequest("List my reminders", playerLanguage: "und"), .list)
        XCTAssertNil(ReminderRequest("Welche Erinnerungen habe ich?", playerLanguage: "und"))
        XCTAssertNil(ReminderRequest.withoutArticle("den markt", playerLanguage: "und"))
        XCTAssertEqual(ReminderRequest.datedNames("Beat Boogie", day: "2028-02-29", playerLanguage: "de"),
                       ["Beat Boogie on 2028-02-29", "Beat Boogie am 2028-02-29"])
    }

    func testExplicitReminderDayRejectsSkippedAndRepeatedLocalTimes() throws {
        let zone = try XCTUnwrap(TimeZone(identifier: "Europe/Berlin"))
        let now = try XCTUnwrap(ISO8601DateFormatter().date(from: "2027-01-01T10:00:00Z"))
        let occasion = try XCTUnwrap(ReminderOccasion(kind: .event, sourceID: "test", title: "Test", published: "2027-11-01"))
        XCTAssertEqual(occasion.reminderOffset(on: .date("2027-10-30"), hour: 19, minute: 0, now: now, timeZone: zone), 2)
        XCTAssertNil(occasion.reminderOffset(on: .date("2027-03-28"), hour: 2, minute: 30, now: now, timeZone: zone))
        XCTAssertNil(occasion.reminderOffset(on: .date("2027-10-31"), hour: 2, minute: 30, now: now, timeZone: zone))
        XCTAssertNil(occasion.reminderOffset(on: .date("2027-11-02"), hour: 19, minute: 0, now: now, timeZone: zone))
    }

    private func date(_ stamp: String) throws -> Date {
        try XCTUnwrap(ISO8601DateFormatter().date(from: stamp))
    }

    func testDateOnlyKeepsItsPublishedDayAndRemindsAtTheChosenLocalHour() throws {
        let occasion = try XCTUnwrap(ReminderOccasion(kind: .event, sourceID: "lanterns", title: "Lantern Walk",
                                                     published: "2030-07-12"))
        let zone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let now = try date("2030-07-01T10:00:00Z")
        XCTAssertEqual(occasion.publishedLabel, "2030-07-12")
        XCTAssertEqual(occasion.notificationTime(daysBefore: 3, hour: 18, minute: 30, now: now, timeZone: zone),
                       try date("2030-07-10T01:30:00Z"))
        XCTAssertNil(occasion.notificationTime(daysBefore: 99, hour: 18, minute: 30, now: now, timeZone: zone))
    }

    func testTimedDeadlineUsesLocalCalendarDaysAndRejectsTimesAtOrAfterTheEnd() throws {
        let occasion = try XCTUnwrap(ReminderOccasion(kind: .event, sourceID: "lanterns", title: "Lantern Walk",
                                                     published: "2030-07-12T03:00:00Z"))
        let zone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let now = try date("2030-07-01T10:00:00Z")
        XCTAssertEqual(occasion.notificationTime(daysBefore: 0, hour: 19, minute: 30, now: now, timeZone: zone),
                       try date("2030-07-12T02:30:00Z"))
        XCTAssertNil(occasion.notificationTime(daysBefore: 0, hour: 20, minute: 0, now: now, timeZone: zone))
    }

    func testNonexistentLocalTimeDoesNotSlipToAnotherHourOrDay() throws {
        let occasion = try XCTUnwrap(ReminderOccasion(kind: .event, sourceID: "lanterns", title: "Lantern Walk",
                                                     published: "2030-03-10"))
        let zone = try XCTUnwrap(TimeZone(identifier: "America/Los_Angeles"))
        let now = try date("2030-03-01T10:00:00Z")
        XCTAssertNil(occasion.notificationTime(daysBefore: 0, hour: 2, minute: 30, now: now, timeZone: zone))
        XCTAssertEqual(occasion.notificationTime(daysBefore: 0, hour: 3, minute: 30, now: now, timeZone: zone),
                       try date("2030-03-10T10:30:00Z"))
    }

    func testSeasonUsesServerDayAndKeepsIdentityWhenEndMoves() throws {
        let original = try JSONDecoder().decode(CatalogueReader.GameCalendar.Window.self, from: Data(
            #"{"start":"2030-01-02T06:00:00","end":"2030-01-30T06:00:00","season":"winter"}"#.utf8))
        let updated = try JSONDecoder().decode(CatalogueReader.GameCalendar.Window.self, from: Data(
            #"{"start":"2030-01-02T06:00:00","end":"2030-02-02T06:00:00","season":"winter"}"#.utf8))
        let saved = try XCTUnwrap(original.seasonReminder)
        let current = try XCTUnwrap(updated.seasonReminder)
        XCTAssertEqual(saved.key, current.key)
        XCTAssertTrue(current.dateChanged(from: saved))
        XCTAssertEqual(current.publishedLabel, "2030-02-02 06:00:00 (game server)")
        XCTAssertEqual(current.notificationTime(daysBefore: 0, hour: 18, minute: 0,
                                                 now: try date("2030-01-01T00:00:00Z"), timeZone: .gmt),
                       try date("2030-02-02T18:00:00Z"))
        XCTAssertTrue(CatalogueReader.GameCalendar.seasonsCoveringDay(in: [current], on: "2030-01-01").isEmpty)
        XCTAssertEqual(CatalogueReader.GameCalendar.seasonsCoveringDay(in: [current], on: "2030-01-03"), [current])
    }

    func testBirthdayUsesNextActualLeapDayAndPreviousYearForDateComparison() throws {
        let table = try JSONDecoder().decode(NeighborGuide.BirthdayCalendar.self, from: Data(
            #"[{"id":"neighbor.fixture","slug":"tansy","kind":"neighbor","name":{"eng":"Tansy"},"birthday":{"value":{"month":2,"day":29}}}]"#.utf8))
        let next = try XCTUnwrap(table.reminderOccasions(from: date("2029-03-01T12:00:00Z")).first)
        let saved = try XCTUnwrap(table.reminderOccasions(occurrenceYear: 2028).first)
        XCTAssertEqual(next.published, "2032-02-29")
        XCTAssertEqual(saved.published, "2028-02-29")
        XCTAssertFalse(next.dateChanged(from: saved))
        XCTAssertTrue(table.reminderOccasions(occurrenceYear: 2030).isEmpty)
    }

    func testExplicitRequestsAndDateChangesKeepClaimsOutOfReminderCopy() throws {
        XCTAssertEqual(ReminderRequest("Remind me three days before the Winter Lights event ends"),
                       .schedule(target: "winter lights event", kind: nil, days: 3, hour: 9, minute: 0))
        XCTAssertEqual(ReminderRequest("Could you remind me one day before Tansy’s birthday at 6:15 pm?"),
                       .schedule(target: "tansy", kind: .birthday, days: 1, hour: 18, minute: 15))
        XCTAssertEqual(ReminderRequest("Remind me on the current season at 15:30"),
                       .schedule(target: "current", kind: .season, days: 0, hour: 15, minute: 30))
        XCTAssertEqual(ReminderRequest("List my reminders"), .list)
        XCTAssertEqual(ReminderRequest("Cancel my reminder for Lantern Walk"), .cancel(target: "lantern walk"))
        XCTAssertNil(ReminderRequest("When does Lantern Walk end?"))
        XCTAssertNil(ReminderRequest("Remind me what I wrote in my journal"))
        XCTAssertNil(ReminderRequest("Cancel my goal named reminder practice"))
        XCTAssertNil(ReminderRequest("The guide says to remind me three days before Lantern Walk ends."))
        let row = try JSONDecoder().decode(CatalogueReader.EventWindow.self, from: Data(
            #"{"id":"lanterns","name":{"eng":"Lantern Walk"},"start":"2030-07-01","end":"2030-07-12","untilClaimed":"yes"}"#.utf8))
        XCTAssertEqual(row.reminder?.sourceTimingLabel, "Published end · 2030-07-12")
        let undated = try JSONDecoder().decode(CatalogueReader.EventWindow.self, from: Data(
            #"{"id":"lanterns","name":{"eng":"Lantern Walk"},"start":"2030-07-01","untilClaimed":"yes"}"#.utf8))
        XCTAssertNil(undated.reminder)
    }
}
