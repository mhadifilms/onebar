#if !ONEBAR_PORTABLE_TESTS
import XCTest
#endif
import Foundation
@testable import onebar

final class TimeAnswerTests:XCTestCase {
    func testDateAndTimeQuestions() throws {
        let now=try XCTUnwrap(ISO8601DateFormatter().date(from:"2026-12-13T04:00:00Z"))
        let local=try XCTUnwrap(TimeZone(identifier:"America/Los_Angeles"))
        func answer(_ q:String) -> LocalAnswer? {TimeAnswers.answer(q,now:now,local:local)}
        for (q,expected) in [
            ("what time is it in Tokyo?","1:00 PM"),("London time","4:00 AM"),
            ("time in NYC","11:00 PM"),("what time is it","8:00 PM"),("what time is it in Mumbai","9:30 AM"),
            ("3pm PT tomorrow in London","11:00 PM"),("what is 10am PST in IST?","11:30 PM"),
            ("tomorrow at noon PT in Hawaii","10:00 AM"),("7:30pm India to Pacific","6:00 AM"),
            ("5pm in New York is what time in Berlin","11:00 PM"),("21:45 UTC to London","9:45 PM"),
            ("10am PT to my time","10:00 AM"),("11pm PT to Tokyo","4:00 PM"),
            ("18:30 in SF to London","2:30 AM"),("in 3 hours","11:00 PM")] {
            let r=answer(q)
            XCTAssertTrue(r?.value.hasPrefix(expected)==true,"\(q) = \(r?.value ?? "nil")")
            XCTAssertEqual(r?.symbol,"clock",q)
        }
        XCTAssertTrue(answer("11pm PT to Tokyo")?.detail.contains("Dec 13")==true)
        let dates=[
            "what date is it?":"Saturday, December 12, 2026",
            "what day is 2027-05-12":"Wednesday, May 12, 2027",
            "what day is february 29":"Tuesday, February 29, 2028",
            "how many days until 2027-01-01":"20 days","how long until Friday":"6 days",
            "days since sunday":"6 days","days between 2025-01-01 and 2026-01-01":"365 days",
            "days until tomorrow":"1 day","how many days until Dec 15":"3 days",
            "in 2 days":"Monday, December 14, 2026","what's the date in 3 weeks":"Saturday, January 2, 2027",
            "14 days from today":"Saturday, December 26, 2026","3 days ago":"Wednesday, December 9, 2026"
        ]
        for (q,value) in dates {XCTAssertEqual(answer(q)?.value,value,q)}
        for q in ["time in fake place","what time is it in","time in Slack","time in calendar",
                  "email Bob about tomorrow at 5pm in London","what day is 2026-02-29","30pm PT to Paris",
                  "9am PT to nowhere","meeting tomorrow at 3pm PT in London","show me today's tasks in Todoist",
                  "search Slack for time in London","add 5pm in Japan","days between today","3pm PT in London and make an event",
                  "11pm PT to Tokyo /bin/zsh","what's the date of my interview","what day is 2026-15-12",
                  "5pm","today","tomorrow","my shift on friday","time machine","copyright emoji"] {
            XCTAssertNil(answer(q),q)
        }
        // Spring gap and autumn fold must not be guessed.
        for (stamp,q) in [("2026-03-08T12:00:00Z","2:30am PT to London"),("2026-11-01T12:00:00Z","1:30am PT to London")] {
            let date=try XCTUnwrap(ISO8601DateFormatter().date(from:stamp))
            XCTAssertNil(TimeAnswers.answer(q,now:date,local:local),q)
        }
    }
}
