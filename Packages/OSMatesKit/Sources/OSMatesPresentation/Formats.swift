import Foundation

// Sizes, dates, durations, percentages and power as every surface shows them, in the person's locale.
public enum Formats {
    // Memory and disks, which the person sets in whole gibibytes.
    public static func size(_ bytes: UInt64, locale: Locale = .autoupdatingCurrent) -> String {
        Int64(clamping: bytes).formatted(.byteCount(style: .memory).locale(locale))
    }

    // Files and free space, as Finder counts them.
    public static func fileSize(_ bytes: UInt64, locale: Locale = .autoupdatingCurrent) -> String {
        Int64(clamping: bytes).formatted(.byteCount(style: .file).locale(locale))
    }

    // "Today at 10:41": a cell keeps its words until the rows change, so they name the day, not the minutes since.
    public static func moment(
        _ date: Date, locale: Locale = .autoupdatingCurrent, context: Formatter.Context? = nil
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        if let context {
            formatter.formattingContext = context
        }
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        formatter.doesRelativeDateFormatting = true
        return formatter.string(from: date)
    }

    // A memory or disk field's text, which `size(parsing:)` reads back to the same whole MB: whole GB without decimals,
    // else two, or up to four where two would read back another size, as 2.001 for 2049 MB.
    public static func sizeField(_ bytes: UInt64, locale: Locale = .autoupdatingCurrent) -> String {
        let value = Double(bytes) / Double(UInt64(1) << 30)
        func text(_ digits: Int) -> String {
            value.formatted(typedNumber(locale).precision(.fractionLength(digits)))
        }
        guard value != value.rounded() else { return text(0) }
        return text((2...3).first { size(parsing: text($0), locale: locale) == bytes } ?? 4)
    }

    // Never grouped: 1.500 is one and a half to one person and fifteen hundred to another.
    private static func typedNumber(_ locale: Locale) -> FloatingPointFormatStyle<Double> {
        .number.grouping(.never).locale(locale)
    }

    // Memory or a disk as a person types it: a number of GB, or with GB or MB, rounded to whole MiB.
    public static func size(parsing text: String, locale: Locale = .autoupdatingCurrent) -> UInt64? {
        let trimmed = text.trimmingCharacters(in: .whitespaces).uppercased()
        let gibibyte = Double(UInt64(1) << 30)
        let mebibyte = Double(UInt64(1) << 20)
        let units: [(suffix: String, scale: Double)] = [
            ("GIB", gibibyte), ("GB", gibibyte), ("G", gibibyte), ("MIB", mebibyte), ("MB", mebibyte), ("M", mebibyte),
        ]
        var number = trimmed
        var scale = gibibyte
        for unit in units where trimmed.hasSuffix(unit.suffix) {
            number = String(trimmed.dropLast(unit.suffix.count)).trimmingCharacters(in: .whitespaces)
            scale = unit.scale
            break
        }
        // The whole text has to match: Foundation's parse strategy reads 1.5 as 1 where a comma marks decimals.
        guard let value = number.wholeMatch(of: typedNumber(locale))?.output, value > 0, value.isFinite else {
            return nil
        }
        let mebibytes = (value * scale / mebibyte).rounded()
        guard mebibytes >= 1, mebibytes < Double(UInt64.max >> 21) else { return nil }
        return UInt64(mebibytes) << 20
    }

    // "3 days ago", "yesterday".
    public static func relative(_ date: Date, locale: Locale = .autoupdatingCurrent) -> String {
        date.formatted(Date.RelativeFormatStyle(presentation: .named, locale: locale))
    }

    // A date with its time, where the moment matters.
    public static func precise(
        _ date: Date, locale: Locale = .autoupdatingCurrent, timeZone: TimeZone = .autoupdatingCurrent
    ) -> String {
        date.formatted(Date.FormatStyle(date: .abbreviated, time: .shortened, locale: locale, timeZone: timeZone))
    }

    // "today", "yesterday", then the date, as words inside a line.
    public static func day(
        _ date: Date, locale: Locale = .autoupdatingCurrent, timeZone: TimeZone = .autoupdatingCurrent
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.timeZone = timeZone
        formatter.dateStyle = .medium
        formatter.timeStyle = .none
        formatter.doesRelativeDateFormatting = true
        formatter.formattingContext = .middleOfSentence
        return formatter.string(from: date)
    }

    // Its largest unit only: "18 minutes".
    public static func length(_ duration: Duration, locale: Locale = .autoupdatingCurrent) -> String {
        duration.formatted(
            .units(allowed: [.hours, .minutes, .seconds], width: .wide, maximumUnitCount: 1).locale(locale))
    }

    public static func time(
        _ date: Date, locale: Locale = .autoupdatingCurrent, timeZone: TimeZone = .autoupdatingCurrent
    ) -> String {
        date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: locale, timeZone: timeZone))
    }

    public static func duration(_ duration: Duration, locale: Locale = .autoupdatingCurrent) -> String {
        duration.formatted(.units(allowed: [.hours, .minutes, .seconds], width: .abbreviated).locale(locale))
    }

    // Whole percents: a fraction of 0.347 is 35%.
    public static func percent(_ fraction: Double, locale: Locale = .autoupdatingCurrent) -> String {
        fraction.formatted(.percent.precision(.fractionLength(0)).locale(locale))
    }

    // What a machine's process draws, to a tenth of a watt.
    public static func power(_ watts: Double, locale: Locale = .autoupdatingCurrent) -> String {
        Measurement(value: watts, unit: UnitPower.watts).formatted(
            .measurement(
                width: .abbreviated, usage: .asProvided, numberFormatStyle: .number.precision(.fractionLength(1))
            )
            .locale(locale))
    }
}
