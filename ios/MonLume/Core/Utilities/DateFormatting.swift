import Foundation

extension Date {
    /// "30 Dec 2026". Device locale and time zone.
    var short: String { formatted(.dateTime.day().month(.abbreviated).year()) }
}
