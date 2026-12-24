import Foundation

extension Date {
    // The time alone for today.
    var shortMoment: String {
        Calendar.current.isDateInToday(self)
            ? formatted(.dateTime.hour().minute()) : formatted(.dateTime.month().day().hour().minute())
    }

    var lastUpdated: String { String(localized: "Last updated \(shortMoment)") }
}
