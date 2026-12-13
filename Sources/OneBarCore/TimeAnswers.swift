import Foundation

/// Read-only answers. Every grammar matches the entire question so a date
/// inside a task, meeting, filename or message can't become the action.
enum TimeAnswers {
    private static let locale = Locale(identifier:"en_US_POSIX")
    private static let zones: [String:TimeZone] = {
        var map=[String:TimeZone](),ambiguous=Set<String>()
        for id in TimeZone.knownTimeZoneIdentifiers where id.contains("/") && !id.hasPrefix("Etc/") {
            guard let zone=TimeZone(identifier:id),let city=id.split(separator:"/").last else {continue}
            map[id.lowercased()]=zone
            let key=String(city).replacingOccurrences(of:"_",with:" ").folded
            if map[key] != nil {ambiguous.insert(key)}
            map[key]=zone
        }
        for key in ambiguous {map.removeValue(forKey:key)}
        for (id,aliases) in [
            ("America/Los_Angeles",["la","sf","san francisco","bay area","california","seattle","las vegas","san diego","vancouver wa"]),
            ("Pacific/Honolulu",["hawaii"]),("America/New_York",["nyc","ny","boston","miami","washington dc","atlanta"]),
            ("America/Chicago",["dallas","austin","houston"]),
            ("America/Denver",["salt lake city"]),
            ("Europe/London",["uk","united kingdom"]),
            ("Europe/Berlin",["germany","munich"]),
            ("Europe/Paris",["france"]),
            ("Asia/Kolkata",["india","mumbai","delhi","new delhi","bangalore","bengaluru","kolkata","hyderabad","chennai"]),
            ("Asia/Karachi",["lahore","islamabad","pakistan"]),
            ("Asia/Tokyo",["japan"]),("Asia/Shanghai",["china","beijing"]),
            ("Asia/Dubai",["uae","abu dhabi"]),("Asia/Riyadh",["mecca","makkah","medina"]),
            ("Asia/Seoul",["south korea"]),("Australia/Sydney",["canberra"])
        ] {
            for city in aliases {map[city]=TimeZone(identifier:id)}
        }
        return map
    }()

    private static func zone(_ raw:String,local:TimeZone) -> TimeZone? {
        let key=raw.replacing(#" (?:time|timezone|time zone)$"#)
        if ["local","here","my","my local","my timezone"].contains(key) {return local}
        return Meeting.regionalZone(key,exact:true) ?? zones[key]
    }

    private static func calendar(_ zone:TimeZone) -> Calendar {
        var cal=Calendar(identifier:.gregorian)
        cal.timeZone=zone
        cal.locale=locale
        return cal
    }

    private static func format(_ day:Date,_ zone:TimeZone,_ pattern:String) -> String {
        let f=DateFormatter()
        f.locale=locale; f.calendar=calendar(zone); f.timeZone=zone
        f.dateFormat=pattern
        return f.string(from:day)
    }

    private static let days=["sun","mon","tue","wed","thu","fri","sat"]
    private static let weekdays=["sunday","monday","tuesday","wednesday","thursday","friday","saturday"]
    private static let months=["january","february","march","april","may","june","july","august","september","october","november","december"]

    private static func day(_ text:String,relativeTo now:Date,in cal:Calendar,previous:Bool=false) -> Date? {
        let today=cal.startOfDay(for:now)
        switch text {
        case "today","now":return today
        case "tomorrow","tmr","tmrw":return cal.date(byAdding:.day,value:1,to:today)
        case "yesterday":return cal.date(byAdding:.day,value:-1,to:today)
        default:break
        }
        let weekday=text.replacing(#"^(?:next|last) "#)
        if let i=weekdays.firstIndex(of:weekday) ?? days.firstIndex(of:weekday) {
            let forward=(i+1-cal.component(.weekday,from:today)+7)%7
            let past=text.hasPrefix("last ") || (previous && !text.hasPrefix("next "))
            let offset=past ? forward-7 : (forward==0 ? 7:forward)
            return cal.date(byAdding:.day,value:offset,to:today)
        }
        let year:Int?, month:Int, date:Int
        if let iso=text.captures(#"^(\d{4})-(\d\d?)-(\d\d?)$"#),let m=Int(iso[2]),let d=Int(iso[3]) {
            year=Int(iso[1]); month=m; date=d
        } else if let named=text.captures(#"^([a-z]{3,9}) (\d{1,2})(?:st|nd|rd|th)?(?:,? (\d{4}))?$"#),
                  let m=months.firstIndex(where:{$0==named[1] || $0.prefix(3)==named[1]}),let d=Int(named[2]) {
            year=Int(named[3]);month=m+1;date=d
        } else {return nil}
        func exact(_ y:Int) -> Date? {
            guard (1...9999).contains(y),
                  let dateValue=cal.date(from:DateComponents(year:y,month:month,day:date)),
                  cal.component(.month,from:dateValue)==month,
                  cal.component(.day,from:dateValue)==date else {return nil}
            return dateValue
        }
        if let year {return exact(year)}
        let y=cal.component(.year,from:today)
        // No year supplied. Allow the next/previous leap day as well.
        for offset in 0...8 {
            if let d=exact(y+(previous ? -offset : offset)),previous ? d<=today : d>=today {return d}
        }
        return nil
    }

    static func answer(_ input:String,now:Date=Date(),local:TimeZone = .current) -> LocalAnswer? {
        guard input.utf8.count<=160, input.utf8.count>=5,
              input.has(#"\b(?:time|date|days?|weeks?|months?|hours?|until|since|today|tomorrow|yesterday|noon|midnight)\b|\d\s*(?:[ap]m\b|:\d\d)"#) else {return nil}
        var s=input.folded.replacing(#"\s+"#,with:" ").replacing(#"[?.]+$"#)
            .replacing(#"^(?:what(?:'s| is| will be| was)|tell me|show me|convert) (?:the )?"#)
            .replacing(#"^what (?=(?:day|time|date)\b)"#)
            .replacing(#"^how long (until|since) "#,with:"days $1 ")
            .replacing(#"^(?:date|day) (?:is it |will it be )?in "#,with:"in ")
        if s.has(#"^in \d{1,5} (?:days?|weeks?|months?|hours?)$"#) {
            s=String(s.dropFirst(3))+" from now"
        }
        let cal=calendar(local)
        func display(_ date:Date,_ detail:String) -> LocalAnswer {
            LocalAnswer(value:format(date,local,"EEEE, MMMM d, yyyy"),detail:detail,symbol:"calendar")
        }
        if ["today's date","date today","current date","date is it","date is it today","day is it","day is it today","day is today","day of the week is it"].contains(s) {
            return display(now,"Today")
        }
        if let c=s.captures(#"^(?:day(?: of the week)?|date) (?:is |was |will |on )?(.+?)(?: be| fall on)?$"#),
           let d=day(c[1],relativeTo:now,in:cal) {
            return display(d,"Day of the week")
        }
        if let c=s.captures(#"^(?:in )?(\d{1,5}) (day|week|month|hour)s?(?: (from now|from today|after today|ago|before today|from tomorrow|from yesterday))$"#),
           let n=Int(c[1]) {
            let unit:Calendar.Component = c[2]=="hour" ? .hour : c[2]=="week" ? .weekOfYear : c[2]=="month" ? .month : .day
            let count=["before today","ago"].contains(c[3]) ? -n:n
            guard c[2] != "hour" || ["from now","ago"].contains(c[3]) else {return nil}
            let offset=c[3]=="from tomorrow" ? 1 : (c[3]=="from yesterday" ? -1 : 0)
            guard let base=cal.date(byAdding:.day,value:offset,to:now),let target=cal.date(byAdding:unit,value:count,to:base) else {return nil}
            if unit == .hour {return clock(target,in:local)}
            return display(target,c[0].pretty)
        }
        if let c=s.captures(#"^(?:how many )?days? (?:left )?(until|til|till|since|between) (.+)$"#) {
            let parts=c[2].components(separatedBy:" and ")
            guard parts.count==(c[1]=="between" ? 2:1),let a=day(parts[0],relativeTo:now,in:cal,previous:c[1]=="since"),
                  let b=parts.count==1 ? cal.startOfDay(for:now):day(parts[1],relativeTo:now,in:cal),
                  let delta=cal.dateComponents([.day],from:b,to:a).day else {return nil}
            let n=c[1]=="between" ? abs(delta) : (c[1]=="since" ? -delta:delta)
            let labels=[a,b].sorted().map{format($0,local,"MMM d, yyyy")}.joined(separator:" to ")
            return LocalAnswer(value:"\(n) "+(abs(n)==1 ? "day":"days"),detail:labels,symbol:"calendar")
        }
        if ["time now","current time","time is it","time is it now","time is it right now"].contains(s) {return clock(now,in:local)}
        let location=s.captures(#"^(?:current )?time (?:is it |is it now |right now )?(?:in |at )?(.+?)(?: right now| now)?$"#)?[1] ??
            s.captures(#"^(.+) time(?: now)?$"#)?[1]
        if let location,let dest=zone(location,local:local) {return clock(now,in:dest)}
        return conversion(s,now:now,local:local)
    }

    private static func clock(_ instant:Date,in zone:TimeZone,source:String?=nil) -> LocalAnswer {
        let name=zone.identifier.split(separator:"/").last.map{String($0).replacingOccurrences(of:"_",with:" ")} ?? zone.identifier
        let detail=(source.map{$0+" → "} ?? "") + name + " · " + format(instant,zone,"EEE, MMM d")
        return LocalAnswer(value:format(instant,zone,"h:mm a z"),detail:detail,symbol:"clock")
    }

    private static func conversion(_ input:String,now:Date,local:TimeZone) -> LocalAnswer? {
        var text=input.replacing(#"^time (?:is |will )?(?:it be )?"#)
            .replacing(#" (?:is )?what time in "#,with:" to ")
        guard let target=text.captures(#"^(.+) (?:in|to|into|as) ([a-z_ /]+)$"#),let dest=zone(target[2],local:local) else {return nil}
        text=target[1]
        var when="today"
        let pattern="(?:tomorrow|tmr|tmrw|today|yesterday|"+weekdays.joined(separator:"|")+")"
        if let d=text.captures("^("+pattern+")(?: at)? (.+)$") {when=d[1];text=d[2]}
        else if let d=text.captures("^(.+?) ("+pattern+")$") {when=d[2];text=d[1]}
        text=text.replacing(#"^noon\b"#,with:"12pm").replacing(#"^midnight\b"#,with:"12am")
        guard let c=text.captures(#"^(\d{1,2})(?::(\d{2}))?\s*(am|pm)?(?: (?:in )?([a-z_ /]+))?$"#),var h=Int(c[1]),
              !c[2].isEmpty || !c[3].isEmpty else {return nil}
        let m=Int(c[2]) ?? 0
        guard m<60,h<24 else {return nil}
        if !c[3].isEmpty {
            guard (1...12).contains(h) else {return nil}
            h=h%12+(c[3]=="pm" ? 12:0)
        }
        guard let source=c[4].isEmpty ? local : zone(c[4],local:local) else {return nil}
        let cal=calendar(source)
        guard let date=day(when,relativeTo:now,in:cal),
              let start=cal.date(bySettingHour:h,minute:m,second:0,of:date,matchingPolicy:.strict,repeatedTimePolicy:.first),
              cal.isDate(date,inSameDayAs:start),
              let last=cal.date(bySettingHour:h,minute:m,second:0,of:date,matchingPolicy:.strict,repeatedTimePolicy:.last),
              last==start else {return nil}
        return clock(start,in:dest,source:format(start,source,"EEE h:mm a z"))
    }
}
