import Foundation
import EventKit

struct Meeting: Equatable {
    let title: String
    let start: Date
    let end: Date
    let zone: TimeZone
    var durationMinutes: Int { Int(end.timeIntervalSince(start) / 60) }
    var summary: String {
        let f = DateFormatter()
        f.locale = Locale(identifier:"en_US_POSIX")
        f.timeZone = zone
        f.dateFormat = "EEE, MMM d · h:mm a"
        let s = f.string(from:start)
        f.dateFormat = "h:mm a z"
        return s + " – " + f.string(from:end) + " · No guests"
    }

    // For "10–11am" or "11 to 1pm", use the closest earlier start or
    // later end consistent with the one explicit meridiem. A malformed
    // interval must not silently fall back to a 30-minute event.
    private static func interval(_ parts:[String]) -> (Int,Int)? {
        func minutes(_ i:Int, infer:Bool) -> [Int] {
            guard var h = Int(parts[i]), (0...23).contains(h) else {return []}
            let m = Int(parts[i+1]) ?? 0
            guard m < 60 else {return []}
            if !parts[i+2].isEmpty {
                guard (1...12).contains(h) else {return []}
                h = h % 12 + (parts[i+2].folded.hasPrefix("p") ? 12 : 0)
            } else if infer && (1...12).contains(h) {
                return [(h%12)*60+m, (h%12+12)*60+m]
            }
            return [h*60+m]
        }
        let starts=minutes(1,infer:!parts[6].isEmpty)
        let ends=minutes(4,infer:!parts[3].isEmpty)
        for start in starts.reversed() {
            if let end = ends.first(where:{$0 > start}) {return (start,end)}
        }
        return nil
    }

    static let dayPattern = #"\b(today|tonight|tomor+ow|tmr+w?|mon(?:day)?|tue(?:s(?:day)?)?|wed(?:nesday)?|thu(?:rs(?:day)?)?|fri(?:day)?|sat(?:urday)?|sun(?:day)?|20\d\d-\d\d-\d\d)\b"#

    // Clock answers and meeting creation share the same regional abbreviations.
    // In a time conversion the entire source or destination must match.
    static func regionalZone(_ text:String, exact:Bool) -> TimeZone? {
        let zones = [("p[ds]?t|pacific", "America/Los_Angeles"),("e[ds]?t|eastern","America/New_York"),
                     ("c[ds]?t|central","America/Chicago"),("m[ds]?t|mountain","America/Denver"),
                     ("utc|gmt", "UTC"), ("ist","Asia/Kolkata")]
        return zones.first { text.has((exact ? "^(" : "\\b(") + $0.0 + (exact ? ")$" : ")\\b")) }
            .flatMap { TimeZone(identifier:$0.1) }
    }

    static func parse(_ raw: String, now: Date = Date(), local: TimeZone = .current) -> Meeting? {
        let s = raw.replacingOccurrences(of:"’", with:"'")
        let zone = regionalZone(s,exact:false) ?? local
        var cal = Calendar(identifier:.gregorian)
        cal.timeZone = zone
        guard let dateParts = s.captures(dayPattern) else { return nil }
        let day = dateParts[1].folded
        let afterDay = s.replacing(#"^.*?\b"# + dateParts[1].re + #"\b"#)
        let hourPattern = #"\b(\d{1,2})(?::(\d{2}))?\s*(a\.?m\.?|p\.?m\.?)\b"#
        let rangePattern = #"(?<![\d:-])\b(\d{1,2})(?::(\d{2}))?\s*([ap]\.?m\.?)?\s*(?:to|until|[-–—])\s*(\d{1,2})(?::(\d{2}))?\s*([ap]\.?m\.?)?(?![\d:-]|\p{L})"#
        var hr = 0, mi = 0, finish:Int?
        if let span = s.captures(rangePattern),
           span[0].has(#":|[ap]\.?m|to|until"#) || afterDay.hasPrefix(span[0]) {
            guard let (begin,end) = interval(span) else {return nil}
            hr = begin / 60; mi = begin % 60; finish = end
        } else if let t = s.captures(hourPattern) {
            guard let h = Int(t[1]), (1...12).contains(h) else { return nil }
            hr = h % 12 + (t[3].folded.hasPrefix("p") ? 12 : 0)
            mi = Int(t[2]) ?? 0
        } else if let t = s.captures(#"\b(?:at\s+)?(\d{1,2}):(\d{2})\b"#) {
            hr = Int(t[1]) ?? 24; mi = Int(t[2]) ?? 0
        } else if s.has(#"\b(noon|midday)\b"#) { hr = 12 }
        else if let t = afterDay.captures(#"^(?:at\s+)?(\d{1,2})\b(?!\s*(?:min|hr|h\b))"#) {
            hr = Int(t[1]) ?? 24
        } else { return nil }
        guard (0...23).contains(hr), (0...59).contains(mi) else { return nil }
        var date = cal.startOfDay(for:now)
        if day.hasPrefix("tom") || day.hasPrefix("tmr") {
            date = cal.date(byAdding:.day,value:1,to:date)!
        } else if let index = ["sun","mon","tue","wed","thu","fri","sat"].firstIndex(of:String(day.prefix(3))) {
            let diff = (index + 1 - cal.component(.weekday,from:date) + 7) % 7
            date = cal.date(byAdding:.day, value:diff == 0 ? 7 : diff, to:date)!
        } else if day.hasPrefix("20") {
            let fmt = DateFormatter(); fmt.locale = Locale(identifier:"en_US_POSIX"); fmt.timeZone = zone
            fmt.dateFormat = "yyyy-MM-dd"; fmt.isLenient = false
            guard let d = fmt.date(from:day) else { return nil }
            date = d
        }
        guard let start = cal.date(bySettingHour:hr,minute:mi,second:0,of:date,matchingPolicy:.strict),
              cal.isDate(start, inSameDayAs:date), start > now else { return nil }
        var duration = 30
        if let finish {
            guard let end = cal.date(bySettingHour:finish/60,minute:finish%60,second:0,of:date,matchingPolicy:.strict),
                  cal.isDate(end,inSameDayAs:date) else {return nil}
            duration = Int(end.timeIntervalSince(start)/60)
        } else if let d = s.captures(#"\b(\d{1,4}|one|an?)\s*(?:hours?|hrs?|h)\s*(?:and\s+)?(?:(?:a\s+)?(half)|(\d{1,3})\s*(?:minutes?|mins?|m))\b"#) {
            let hours = Int(d[1]) ?? 1
            let minutes = Int(d[3]) ?? 30
            guard minutes < 60 else {return nil}
            duration = hours*60 + minutes
        } else if s.has(#"\b(half\s*(?:an?\s*)?(?:hr|hour)|half-hour|30m)\b"#) { duration = 30 }
        else if let d = s.captures(#"\b(\d+(?:\.\d+)?)\s*(minutes?|mins?|m|hours?|hrs?|h)\b"#) {
            duration = Int(((Double(d[1]) ?? 0) * (d[2].folded.starts(with:"h") ? 60 : 1)).rounded().clampedMinutes)
        } else if s.has(#"\b(an?|one)\s*(?:hr|hour)\b"#) { duration = 60 }
        guard duration > 0, duration <= 1440 else { return nil }
        let first = s.components(separatedBy:dateParts[0]).first ?? ""
        var title = first.replacing(#"^(?:please\s+)?(?:(?:update|add to|on|in|block) (?:my )?calendar\s*(?:to\s*)?)?(?:(?:put|create|schedule|add|set\s*up|srtup|plan|book|arrange|make|block|hold|reserve|calendar)\s+)?(?:an?\s+)?"#)
            .replacing(#"\s+(?:on|for|at|next|on my calendar)(?:\s+)?$"#)
            .replacing(#"\s+(?:at\s+)?\d{1,2}(?::\d{2})?\s*(?:am|pm)(?:\s+[a-z]{2,3})?$"#)
            .replacing(#"^[\s,:-]+|[\s,:-]+$"#)
            .replacing(#"^(?:\d+(?:\.\d+)?\s*[- ]?(?:minutes?|mins?|m|hours?|hrs?|h)|half (?:an? )?hour)(?:\s+|$)"#)
            .replacing(#"^(?:calendar )?event$"#)
        if title.isEmpty || title.folded == "meeting" {
            if let named = afterDay.captures(#"\b(?:called|named|titled)\s+(.+)$"#) {
                title = named[1].replacing(#"^["“]|["”]$"#)
            } else if let reason = afterDay.captures(#"\bfor\s+((?!(?:\d|an?\s+hour\b|one\s+hour\b|half\b|no\b|(?:an? )?invite\b))[\p{L}][\p{L}0-9' .&-]*)$"#) {
                title = reason[1]
            }
        }
        if let w = s.captures(#"\bwith\s+([\p{L}.'’-]+(?:\s+[\p{L}.'’-]+){0,3}?)(?=\s+(?:at|tmr\w*|tom\w*|today|tonight|for|on|next|p[ds]?t|no|without|half|mon\w*|tue\w*|wed\w*|thu\w*|fri\w*|sat\w*|sun\w*)\b|\s+\d|[,;]|$)"#) {
            let who = w[1].split(separator:" ").map { String($0).pretty }.joined(separator:" ")
            let what = title.replacing(#"\bwith\b.*$"#).replacing(#"^(?:a\s+)?(?:event|calendar event)$"#)
            title = (what.isEmpty ? "Meeting" : what.pretty) + " with " + who
        } else if title.isEmpty || title.folded == "event" { title = "Meeting" }
        return Meeting(title:title.pretty, start:start, end:start.addingTimeInterval(TimeInterval(duration*60)),zone:zone)
    }
}
private extension Double {
    var clampedMinutes: Double { isFinite && self > 0 && self <= 1440 ? self : 0 }
}

@MainActor protocol EventSaving {
    func save(_ meeting: Meeting) async throws -> String
}

@MainActor final class EventWriter: EventSaving {
    private lazy var store = EKEventStore()
    func save(_ meeting: Meeting) async throws -> String {
        guard meeting.start > Date() else { throw OnebarError("That time has passed. Choose a new time.") }
        let allowed = try await store.requestWriteOnlyAccessToEvents()
        guard allowed else { throw OnebarError("Allow calendar access for onebar in Privacy & Security.") }
        try Task.checkCancellation()
        guard let calendar = store.defaultCalendarForNewEvents, calendar.allowsContentModifications else {
            throw OnebarError("Set a writable default calendar in Calendar settings.")
        }
        let event = EKEvent(eventStore:store)
        event.calendar = calendar
        event.title = meeting.title
        event.timeZone = meeting.zone
        event.startDate = meeting.start
        event.endDate = meeting.end
        try store.save(event, span:.thisEvent, commit:true)
        return "Added to Calendar · " + meeting.summary
    }
}
