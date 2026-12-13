#if !ONEBAR_PORTABLE_TESTS
import XCTest
#endif
import Foundation
@testable import onebar

let sampleCatalog: Catalog = {
    let browser = DesktopApp("Default Viewer",id:"com.example.default",browser:true)
    let apps = ["Messenger","Writer","Slack","Todoist","ChatGPT","Notes","Calculator","Photos","Calendar","Passwords","News","Obsidian","Rocket Notebook","Finder","Messages","TextEdit","Parsec","Keychain Access","Google Password Manager"].map {
        DesktopApp($0,id:"com.example."+$0.norm)
    }
    return Catalog(apps:apps + [browser,DesktopApp("Firefox",id:"org.example.browser",browser:true),
                               DesktopApp("Google Chrome",id:"org.example.chrome",browser:true),
                               DesktopApp("Safari",id:"com.apple.safari",browser:true),
                               DesktopApp("Dia",id:"org.example.dia",browser:true)],defaultBrowser:browser)
}()

func planned(_ text:String,hint:Route? = nil) -> [Suggestion] {
    let local = LocalQuery(text,catalog:sampleCatalog,suggested:hint)
    return Planner(catalog:sampleCatalog).suggestions(text,local:local,hint:hint).sorted { $0.score > $1.score }
}

final class CommandTests:XCTestCase {
    func testAppRequests() throws {
        let one=DesktopApp("Frame Studio 2026",id:"org.example.one",aliases:["Frame Studio"])
        let two=DesktopApp("Frame Studio 2027",id:"org.example.two",aliases:["Frame Studio"])
        func variants(_ paths:Set<String>,text:String="frame studio add marker")->[Suggestion] {
            let catalog=Catalog(apps:[one,two],defaultBrowser:nil,runningPaths:paths)
            return Planner(catalog:catalog).suggestions(text,local:LocalQuery(text,catalog:catalog))
        }
        for paths:Set<String> in [[],[one.url.path,two.url.path]] {
            let choices=variants(paths)
            XCTAssertEqual(choices.count,2)
            for choice in choices {
                guard case .complete(let command)=choice.action else {XCTAssertTrue(false);continue}
                guard case .ui(let target,.choose("add marker"))=variants(paths,text:command).first?.action else {XCTAssertTrue(false,command);continue}
                XCTAssertEqual(choice.row.application,target.url)
            }
        }
        guard case .ui(let active,.choose("add marker"))=variants([two.url.path]).first?.action else {XCTAssertTrue(false);return}
        XCTAssertEqual(active,two)
        let direct = URL(fileURLWithPath:"/Applications/Studio.app")
        let personal = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/Studio.app")
        let nested = URL(fileURLWithPath:"/Applications/Studio/Helpers/Agent.app")
        let embedded = direct.appendingPathComponent("Contents/Helpers/Agent.app")
        XCTAssertTrue(Catalog.isLaunchable(direct,backgroundOnly:true,runningRegular:false))
        XCTAssertTrue(Catalog.isLaunchable(personal,backgroundOnly:true,runningRegular:false))
        XCTAssertFalse(Catalog.isLaunchable(nested,backgroundOnly:true,runningRegular:false))
        XCTAssertTrue(Catalog.isLaunchable(nested,backgroundOnly:true,runningRegular:true))
        XCTAssertTrue(Catalog.isLaunchable(nested,backgroundOnly:false,runningRegular:false))
        XCTAssertFalse(Catalog.isLaunchable(embedded,backgroundOnly:false,runningRegular:true))
        XCTAssertFalse(Catalog.isLaunchable(direct.deletingPathExtension(),backgroundOnly:false,runningRegular:true))
        for text in ["par","pars","parse","parsec","PARSEC","open Parsec","switch to parsec","launch Parsec","Parsec.app","open Parsec.app"] {
            let result = planned(text).first
            guard case .open(let target) = result?.action else {XCTAssertTrue(false,"Missing app for "+text); continue}
            XCTAssertEqual(target.url.path,"/Applications/Parsec.app",text)
            XCTAssertEqual(result?.isExactApp,text.count >= 6,text)
        }
        XCTAssertTrue(planned("chrome").first?.isExactApp == true)
        XCTAssertEqual(planned("https://parsec.app").first?.action.route,.web)
        XCTAssertEqual(planned("uninstalled.app").first?.action.route,.web)
        for text in ["files parsec","clipboard parsec","parsec emoji","~/Downloads/Parsec.app","my recovery codes for dia browser"] {
            XCTAssertFalse(planned(text).contains(where:\.isExactApp),text)
        }
        let requests:[(String,String,UIRequest)] = [
            ("send Morgan a message on Slack asking when she’ll be in the office","Slack",.message(person:"Morgan",body:"when will you be in the office?")),
            ("message Morgan on Slack if she is coming in","Slack",.message(person:"Morgan",body:"are you coming in?")),
            ("ask Ana if they have time in Messenger","Messenger",.message(person:"Ana",body:"do you have time?")),
            ("Slack ask Tansy where the file is","Slack",.message(person:"Tansy",body:"where the file is?")),
            ("Messenger Jamie when are you in office","Messenger",.message(person:"Jamie",body:"when are you in office?")),
            ("add post production meeting tomorrow 10am to Todoist","Todoist",.add(kind:"task",text:"post production meeting tomorrow 10am")),
            ("add a task to Todoist to schedule meeting tomorrow at 2pm","Todoist",.add(kind:"task",text:"schedule meeting tomorrow at 2pm")),
            ("ask tansy on slack where the","Slack",.message(person:"tansy",body:"where the")),
            ("ask Tansy on Slack","Slack",.message(person:"Tansy",body:"")),
            ("ask Alex Rivera via Messenger where is the file","Messenger",.message(person:"Alex Rivera",body:"where is the file?")),
            ("ask Taylor on Messenger when they are coming in","Messenger",.message(person:"Taylor",body:"when are you coming in?")),
            ("ask Alex in Messenger if they can open Notes","Messenger",.message(person:"Alex",body:"can you open Notes?")),
            ("ask @Calendar in Messenger where the tests run","Messenger",.message(person:"@Calendar",body:"where the tests run?")),
            ("ask @ana-smith on Messenger about this","Messenger",.message(person:"@ana-smith",body:"about this")),
            ("Slack @ta","Slack",.message(person:"@ta",body:"")),
            ("Slack #team-ops","Slack",.message(person:"#team-ops",body:"")),
            ("Messenger #test-team: sample text","Messenger",.message(person:"#test-team",body:"sample text")),
            ("msg #release-notes on Slack saying test","Slack",.message(person:"#release-notes",body:"test")),
            ("message #product-design on Messenger","Messenger",.message(person:"#product-design",body:"")),
            ("post in #test-room on Messenger: sample","Messenger",.message(person:"#test-room",body:"sample")),
            ("ask in #test-room on Messenger where the","Messenger",.message(person:"#test-room",body:"where the")),
            ("Slack @","Slack",.message(person:"@",body:"")),
            ("Slack #","Slack",.message(person:"#",body:"")),
            ("dm Jane Reed on Messenger hello","Messenger",.message(person:"Jane Reed",body:"hello")),
            ("ask Writer to explain the notes","Writer",.ask(feature:"",prompt:"explain the notes")),
            ("ask chatgpt dot to give me a slack summary","ChatGPT",.ask(feature:"dot",prompt:"give me a slack summary")),
            ("msg morgan on slack asking when shes in office","Slack",.message(person:"morgan",body:"when are you in office?")),
            ("add xyz task to todoist","Todoist",.add(kind:"task",text:"xyz")),
            ("new note Plan a screening in Rocket Notebook","Rocket Notebook",.add(kind:"note",text:"Plan a screening")),
            ("add Slack release review task to Todoist","Todoist",.add(kind:"task",text:"Slack release review")),
            ("find Calendar screenshots in Obsidian","Obsidian",.search("Calendar screenshots")),
            ("message Taylor via Messenger asking if they can open Notes","Messenger",.message(person:"Taylor",body:"can you open Notes?")),
            ("msg Taylor on Messenger asking if they can help","Messenger",.message(person:"Taylor",body:"can you help?")),
            ("message Jane Reed via Messages saying See you soon!","Messages",.message(person:"Jane Reed",body:"See you soon!")),
            ("ask Writer to revise this paragraph","Writer",.ask(feature:"",prompt:"revise this paragraph")),
            ("ask Writer to suggest an emoji","Writer",.ask(feature:"",prompt:"suggest an emoji")),
            ("add a task to review the clipboard in Todoist","Todoist",.add(kind:"task",text:"review the clipboard")),
            ("search for Call Sheet in Obsidian","Obsidian",.search("Call Sheet")),
            ("click Minimize in Calculator","Calculator",.choose("Minimize")),
            ("Safari new private window","Safari",.choose("new private window")),
            ("open a private window in Firefox","Firefox",.choose("New Private Window")),
            ("Rocket Notebook actions","Rocket Notebook",.inspect)
        ]
        for (q,name,action) in requests {
            guard case .ui(let target,let actual) = planned(q).first?.action else { XCTAssertTrue(false,"no app action for "+q);continue }
            XCTAssertEqual(target.name,name,q)
            XCTAssertEqual(actual,action,q)
        }
        XCTAssertEqual(planned("ask tansy on slack where the",hint:.question).first?.action.route,.message)
        XCTAssertEqual(planned("ask ChatGPT dot to give me a slack summary",hint:.message).first?.action.route,.question)
        XCTAssertFalse(planned("ask Tansy on Slack for recovery codes").contains { $0.action.route == .message })
        for app in ["Photos","Notes","Calculator","TextEdit","Safari","Google Chrome","Slack","Rocket Notebook","Keychain Access","Google Password Manager"] {
            for prefix in ["","open "] {
                let q = prefix + app
                guard case .open(let target) = planned(q).first?.action else {XCTAssertTrue(false,"app not first for "+q);continue}
                XCTAssertEqual(target.name,app,q)
            }
        }
        XCTAssertEqual(sampleCatalog.matching("Goog Chr").first?.0.name,"Google Chrome","word prefix")
        XCTAssertEqual(sampleCatalog.matching("ritEr").first?.0.name,"Writer")
        XCTAssertEqual(sampleCatalog.matching("calclator").first?.0.name,"Calculator")
        XCTAssertEqual(planned("open my calendar").first?.action.route,.app)
        let picks = planned("Slack morgan")
        XCTAssertTrue(picks.contains(where:{ if case .ui(_, .search("morgan")) = $0.action {return true};return false }))
        XCTAssertFalse(picks.contains(where:{$0.action.route == .web}))
    }

    func testWeb() throws {
        let launch = "google gpt 4.1 nova and open the openai launch page"
        for (command,browser) in [(launch,nil), (launch+" in Safari","Safari"), ("Firefox "+launch,"Firefox"), (launch+" using Chrome","Google Chrome")] {
            guard case .web(let web) = planned(command).first?.action else {XCTAssertTrue(false,command); continue}
            XCTAssertEqual(web.browser?.name,browser)
            XCTAssertEqual(web.officialHost,"openai.com")
            XCTAssertEqual(web.search,"gpt 4.1 nova")
            XCTAssertTrue(web.url.isWeb && web.url.host == "www.google.com")
        }
        guard case .web(let news) = planned("check twitter whats happening in world news").first?.action else {XCTAssertTrue(false,"no news");return}
        XCTAssertEqual(news.url.absoluteString,"https://x.com/search?q=world%20news&f=live")
        XCTAssertEqual(news.search,"world news")
        XCTAssertNil(news.browser)
        for url in ["javascript:ignore","file:///example","https://user:pass@example.org/a","untrusted scheme://x","customapp://open"] {
            XCTAssertNil(Website.address(url))
        }
        XCTAssertEqual(Website.address("example.org/path")?.absoluteString,"https://example.org/path")
        XCTAssertTrue(Website.search("C++ & A#").absoluteString.contains("C%2B%2B%20%26%20A%23"))
        let r = LinkResolver(search:"gpt 4.1 nova",domain:"openai.com",description:"openai launch page")
        let valid = URL(string:"https://openai.com/index/introducing-gpt-4-1-nova/")!
        let bad = ["https://wrongopenai.com","https://openai.com.evil.example","http://openai.com","https://openai.com:8080"].map { (URL(string:$0+"/launch-gpt-4-1-nova/")!,"") }
        XCTAssertNil(r.select(bad))
        XCTAssertNil(r.select([(URL(string:"https://openai.com/index/introducing-gpt-4-0-nova/")!,"")]))
        XCTAssertEqual(r.select(bad+[(valid,"")]),valid)
        XCTAssertNil(r.select([(valid,""),(URL(string:"https://openai.com/news/announcing-gpt-4-1-nova/")!,"")]))
        guard case .web(let override) = planned("open example.org in Firefox").first?.action else {XCTAssertTrue(false,"Missing browser override");return}
        XCTAssertEqual(override.browser?.name,"Firefox")
        XCTAssertEqual(override.url.host,"example.org")
        for url in ["typesafe.ai","https://name.test/reel.mov","google my reel.mov","visit reel.mov","Firefox reel.mov","example.com"] {
            XCTAssertEqual(planned(url).first?.action.route,.web,url)
        }
    }

    func testCalendar() throws {
        let fixed=ISO8601DateFormatter().date(from:"2026-12-12T07:05:00Z")!
        let command="update my calendar to srtup a meeting with jordan tmr 10am pst half hr no need for invite"
        let meeting = try XCTUnwrap(Meeting.parse(command,now:fixed,local:TimeZone(identifier:"Asia/Kolkata")!))
        XCTAssertEqual(meeting.title,"Meeting with Jordan")
        XCTAssertEqual(meeting.durationMinutes,30)
        XCTAssertEqual(ISO8601DateFormatter().string(from:meeting.start),"2026-12-12T18:00:00Z")
        XCTAssertTrue(meeting.summary.contains("No guests"))
        XCTAssertEqual(planned(command).first?.action.route,.event)
        XCTAssertNil(Meeting.parse("schedule a meeting tomorrow at 25:59",now:fixed))
        XCTAssertNil(Meeting.parse("appointment today 11am PST",now:fixed))
        XCTAssertNil(Meeting.parse("schedule an event next week",now:fixed))
        XCTAssertNil(Meeting.parse("event 2027-03-14 at 02:30 PT",now:fixed))
        XCTAssertNil(Meeting.parse("hold tomorrow at noon for 999999999999999999999 hours",now:fixed))
        XCTAssertEqual(Meeting.parse("schedule meeting with Riley tomorrow at noon for an hour",now:fixed)?.durationMinutes,60)
        XCTAssertEqual(Meeting.parse("add coffee tomorrow at 1:30pm ET for 45 min",now:fixed)?.durationMinutes,45)
        XCTAssertEqual(Meeting.parse("meeting with Tom Monday at noon",now:fixed)?.title,"Meeting with Tom")
        XCTAssertEqual(Meeting.parse("block tomorrow from 2pm until 3:30pm for editing",now:fixed)?.title,"Editing")
        XCTAssertEqual(Meeting.parse("schedule 30 minutes with Sam tomorrow at 10 PST",now:fixed)?.title,"Meeting with Sam")
        XCTAssertEqual(Meeting.parse("add calendar event tomorrow at 9am called team sync",now:fixed)?.title,"Team sync")
        for duration in ["1h30m","1 hr 30 min","1 hour and 30 minutes","an hour and a half"] {
            XCTAssertEqual(Meeting.parse("book a meeting with Jordan tomorrow at 10:30 for "+duration,now:fixed)?.durationMinutes,90,duration)
        }
        for (times,start,minutes) in [("3–4pm",15,60),("11 to 1pm",11,120),("14:30-16:00",14,90),
                                      ("10am until 10:20am",10,20),("12pm—1:45pm",12,105),
                                      ("3pm to 4",15,60),("9:30am to 12pm",9,150)] {
            let m = try XCTUnwrap(Meeting.parse("block review tomorrow \(times) UTC",now:fixed),times)
            var utc = Calendar(identifier:.gregorian)
            utc.timeZone=TimeZone(identifier:"UTC")!
            XCTAssertEqual(utc.component(.hour,from:m.start),start,times)
            XCTAssertEqual(m.durationMinutes,minutes,times)
            XCTAssertEqual(m.title,"Review",times)
        }
        for times in ["3pm-2pm","3pm-3pm","9:65am-10am","10:00-24:00","10am-13pm"] {
            XCTAssertNil(Meeting.parse("block review tomorrow \(times) UTC",now:fixed),times)
        }
        XCTAssertNil(Meeting.parse("schedule 2027-03-14 1:30am-2:30am PT",now:fixed))
        XCTAssertEqual(Meeting.parse("schedule 2027-03-14 1:30am-3:30am PT",now:fixed)?.durationMinutes,60)
    }

    func testRoutingPrivacy() throws {
        let q = "msg Dani on Messenger asking when they are in Dublin"
        let shape = try XCTUnwrap(Jev.shape(q,local:LocalQuery(q,catalog:sampleCatalog),proposals:[.message,.app],exactHistory:false))
        let state = shape.values.joined(separator:" ").folded
        XCTAssertFalse(state.contains("dani") || state.contains("dublin") || state.contains("messenger"))
        XCTAssertNil(shape["command"])
        let follow="google SampleProject yellow rabbit and open the example.org launch page"
        let sequence=try XCTUnwrap(Jev.shape(follow,local:LocalQuery(follow,catalog:sampleCatalog),proposals:[.web],exactHistory:false))
        XCTAssertEqual(sequence["localHint"],"web")
        XCTAssertEqual(sequence["searchThenOpenWebResult"],"yes")
        XCTAssertFalse(sequence.values.joined(separator:" ").folded.has(#"sampleproject|yellow|rabbit|example\.org"#))
        let long = String(repeating:"q",count:430)
        XCTAssertFalse(LocalQuery(long,catalog:sampleCatalog).canAskJev)
        for s in ["my recovery codes for dia browser","my password for example.com","auth token for a site","secret","023456","seed phrase","private key","OTP", "sk-123456789abcdefghijk"] {
            let local = LocalQuery(s,catalog:sampleCatalog)
            XCTAssertTrue(local.privateQuery,s)
            XCTAssertNil(Jev.shape(s,local:local,proposals:[.web],exactHistory:false))
            XCTAssertFalse(planned(s).contains { [.web,.control,.message,.task,.clipboard].contains($0.action.route) })
        }
        let json = #"{"answers":{"action":{"type":"choice","choice":"emoji","confidence":0.98,"probabilities":{"emoji":0.99,"none":0.01}},"medium":{"type":"choice","choice":"image","probabilities":{"image":0.9}},"recall":{"type":"noul","noul":0.9}}}"#
        let answer = try Jev.parse(Data(json.utf8))
        XCTAssertEqual(answer.route,.emoji)
        XCTAssertTrue(answer.strong && answer.quoted)
        XCTAssertEqual(answer.kind,"image")
        XCTAssertNil(try? Jev.parse(Data(json.replacingOccurrences(of:"emoji",with:"arbitrary-control").utf8)))
        XCTAssertNil(try? Jev.parse(Data(json.replacingOccurrences(of:"0.99",with:"1.6").utf8)))
        XCTAssertNil(try? Jev.parse(Data(#"{"answers":{"action":{"type":"text","choice":"open"}}}"#.utf8)))
    }
}
