#if !ONEBAR_PORTABLE_TESTS
import XCTest
#endif
import Foundation
@testable import onebar

// Fixed queries, written before changing the search implementation. Each line
// is one search, followed by the acceptable first result(s). Alternatives are
// reserved for descriptions with more than one common interpretation.
enum SearchCorpus {
    static let emoji = """
    joy emoji|😂
    :joy:|😂
    joy|😂
    emoji joy|😂
    joystick emoji|🕹️
    emoji boy|👦
    emoji jordan flag|🇯🇴
    :joy_cat:|😹
    tears of joy emoji|😂
    emoji laughing tears|😂|🤣
    emoji crying laughing|😂|🤣
    emoji laugh cry|😂|🤣
    laughing with tears emoji|😂|🤣
    rolling on the floor laughing emoji|🤣
    :rofl:|🤣
    :laughing:|😆
    lol emoji|😂|🤣|😆
    lmao emoji|😂|🤣
    :sob:|😭
    crying emoji|😭|😢
    sad emoji|😢|😭|😔|☹️|😞
    happy emoji|😀|😃|😄|😊|😁|🙂
    emoji smiling face with hearts|🥰
    emoji heart eyes|😍
    :heart_eyes:|😍
    heart emoji|❤️
    :heart:|❤️
    purple heart emoji|💜
    emoji broken heart|💔
    emoji white heart|🤍
    heart on fire emoji|❤️‍🔥
    emoji face blowing a kiss|😘
    upside down smile emoji|🙃
    :upside_down_face:|🙃
    emoji sweat smile|😅
    wink emoji|😉
    emoji blush|😊|☺️
    :thinking:|🤔
    thinking face emoji|🤔
    mind blown emoji|🤯
    melting emoji|🫠
    salute emoji|🫡
    face palm emoji|🤦
    shrug emoji|🤷
    emoji idk|🤷
    emoji rolling eyes|🙄
    side eye emoji|👀|😒|🙄
    pleading emoji|🥺
    embarrassed emoji|😳|😅|🫣
    angry emoji|😠|😡
    tired emoji|😫|😩|🥱|😴
    sleepy emoji|😪|😴|🥱
    emoji zzz|💤
    cool emoji|😎|🆒
    nerd emoji|🤓
    clown emoji|🤡
    emoji ghost|👻
    skull emoji|💀
    emoji poop|💩
    :eyes:|👀
    eye emoji|👁️
    :+1:|👍
    :-1:|👎
    emoji -1|👎
    emoji +1|👍
    thumbs down emoji|👎
    thumbs up emoji|👍
    :thumbsup:|👍
    :thumbsdown:|👎
    thumbs up dark skin tone emoji|👍🏿
    emoji medium skin tone thumbs up|👍🏽
    waving hand light skin tone emoji|👋🏻
    emoji wave|👋
    emoji clapping|👏
    emoji high five|🙏|🙌
    praying hands emoji|🙏
    thanks emoji|🙏
    crossed fingers emoji|🤞
    emoji heart hands|🫶
    emoji handshake|🤝
    peace sign emoji|✌️
    emoji ok hand|👌
    :muscle:|💪
    biceps emoji|💪
    pointing right emoji|👉
    emoji pointing down|👇
    pinched fingers emoji|🤌
    emoji chef kiss|🤌|😘
    emoji sparkles|✨
    :fire:|🔥
    fire emoji|🔥
    :100:|💯
    :tada:|🎉
    party popper emoji|🎉
    party emoji|🎉|🥳
    balloon emoji|🎈
    present emoji|🎁
    :white_check_mark:|✅
    green check emoji|✅
    checkmark emoji|✅|✔️
    red x emoji|❌
    :x:|❌
    warning emoji|⚠️
    emoji stop sign|🛑
    :rocket:|🚀
    lightning bolt emoji|⚡
    star emoji|⭐
    glowing star emoji|🌟
    sun emoji|☀️
    rainbow emoji|🌈
    snowflake emoji|❄️
    globe emoji|🌎|🌍|🌏|🌐
    dog emoji|🐶|🐕
    service dog emoji|🐕‍🦺
    black cat emoji|🐈‍⬛
    butterfly emoji|🦋
    emoji bee|🐝
    emoji whale|🐋|🐳
    unicorn emoji|🦄
    emoji pizza|🍕
    coffee emoji|☕
    tea emoji|🍵|🫖
    cake emoji|🎂|🍰
    emoji birthday cake|🎂
    popcorn emoji|🍿
    movie camera emoji|🎥
    emoji clapperboard|🎬
    emoji film frames|🎞️
    camera flash emoji|📸
    laptop emoji|💻
    emoji headphones|🎧
    music notes emoji|🎶|🎵
    emoji light bulb|💡
    emoji money bag|💰
    emoji pushpin|📌
    link emoji|🔗
    lock emoji|🔒
    key emoji|🔑
    email emoji|📧|✉️
    emoji calendar|📅|🗓️
    hourglass emoji|⌛|⏳
    emoji clock 3|🕒
    :us:|🇺🇸
    flag us emoji|🇺🇸
    emoji usa flag|🇺🇸
    emoji american flag|🇺🇸
    emoji uk flag|🇬🇧
    flag pakistan emoji|🇵🇰
    emoji pk flag|🇵🇰
    emoji flag canada|🇨🇦
    japan flag emoji|🇯🇵
    emoji india flag|🇮🇳
    south korea flag emoji|🇰🇷
    pride flag emoji|🏳️‍🌈
    checkered flag emoji|🏁
    copyright emoji|©️
    cipyright emoji|©️
    emoji copyrigt|©️
    emoji copywrite|©️
    :copyright:|©️
    emoji trademark|™️
    registered emoji|®️
    emoji cmd|⌘
    emoji option|⌥
    emoji shift|⇧
    emoji enter|↩️|↩
    emoji laughing face|😂|😆|🤣
    emoji smiel|😄|😊|🙂|😀|😃
    emoji thnking|🤔
    emoji roket|🚀
    emoji firre|🔥
    emoji thums up|👍
    emoji brken heart|💔
    emoji cryng face|😢|😭
    emoji sunglasses face|😎
    :woman_technologist:|👩‍💻
    emoji astronaut woman|👩‍🚀
    emoji running man|🏃‍♂️
    🫡 emoji|🫡
    :smile:|😄
    show me the tears of joy emoji|😂
    copy the red heart emoji|❤️
    give me a thumbs up emoji|👍
    find an emoji for laughing|😂|😆|🤣
    emoji for celebration|🎉|🥳|🙌
    emoji for love|❤️|🥰|😍
    emoji for thank you|🙏
    :skull:|💀
    emoji flag|*
    emoji kjqxz|-
    emoji qzzv yyy|-
    """
    static let commands = """
    parsec|app Parsec
    PARSEC|app Parsec
    launch parsec|app Parsec
    open my calendar|app Calendar
    switch to chrome|app Google Chrome
    slack|app Slack
    calc|app Calculator
    calclator|app Calculator
    slcak|app Slack
    chacgpt|app ChatGPT
    todoits|app Todoist
    goog chr|app Google Chrome
    Keychain Access|app Keychain Access
    open Safari|app Safari
    ask tansy on slack where the|message Slack tansy
    ask Tansy on Slack where the export is|message Slack Tansy
    ask @tansy on slack where the export is|message Slack @tansy
    msg morgan on slack asking when shes in office|message Slack morgan
    message Jane Smith via Messenger asking about tomorrow|message Messenger Jane Smith
    dm Alex in Slack about the new cut|message Slack Alex
    slack @Sam|message Slack @Sam
    slack #test-team|message Slack #test-team
    msg #test-team on slack before lunch|message Slack #test-team
    post in #test-team on slack: sample|message Slack #test-team
    ask chatgpt dot to give me a slack summary|question ChatGPT
    ask ChatGPT to summarize these notes|question ChatGPT
    ask Writer to suggest an emoji|question Writer
    add xyz task to todoist|task Todoist xyz
    add a task to Todoist to send the cut|task Todoist send the cut
    add buy milk to Todoist|task Todoist buy milk
    create a reminder to order coffee in Todoist|task Todoist order coffee
    new note Project notes in Rocket Notebook|task Rocket Notebook Project notes
    search for release notes in Slack|search Slack release notes
    find my invoice in Notes|search Notes my invoice
    google gpt 4.1 nova and open the openai launch page|web www.google.com default
    google film grain in Safari|web www.google.com Safari
    chrome google davinci resolve|web www.google.com Google Chrome
    open openai.com in Firefox|web openai.com Firefox
    check twitter whats happening in world news|web x.com default
    search youtube for film editing|web www.youtube.com default
    search youtube for links from Slack|web www.youtube.com default
    google meet Maya tomorrow at 10am|web www.google.com default
    https://example.com|web example.com default
    open github.com|web github.com default
    open a private window in Firefox|control Firefox
    calculator scientific|control Calculator
    click Minimize in Calculator|control Calculator
    update my calendar to srtup a meeting with jordan tmr 10am pst half hr no need for invite|event 10:00 30
    schedule a meeting with Sam tomorrow at 2pm for 45 minutes|event 14:00 45
    meet Maya tomorrow at 10am for 30 min|event 10:00 30
    meet Alex Friday at noon for an hour|event 12:00 60
    set up a call with Alex tomorrow at 9:30am for an hour|event 9:30 60
    block focus time tomorrow at noon for 90 minutes|event 12:00 90
    meeting with Sam tomorrow at 14:30 for 1.5 hours|event 14:30 90
    schedule lunch tomorrow at 12pm for 1 hour|event 12:00 60
    book a meeting with Sam tomorrow from 10am to 11am|event 10:00 60
    block tomorrow 3pm to 3:45pm for review|event 15:00 45
    meeting with Sam tomorrow 25:00|no event
    schedule a meeting tomorrow|no event
    """
    static let scopes = """
    my recovery codes for dia browser|private
    login codes for work|private
    my password for the browser|private
    reference frames i copied some months back|clipboard image
    from slack the youtube vid i copied that was about film|clipboard link Slack
    clipboard from slack|clipboard - Slack
    links copied from Slack yesterday|clipboard link Slack
    youtube link from Slack|clipboard link Slack
    show me the design link from Messenger|clipboard link Messenger
    screenshots I copied last week|clipboard image
    files parsec|file
    find storyboard in Downloads|file
    my invoices.pdf|file pdf
    the meme from 10th grade of ari wearng sunglasses saying deal with it|file image
    screenshots from yesterday|file image
    photos in Pictures|file image
    ~/Downloads/|file
    recent files|file
    downloads|file
    my video from yesterday|file movie
    videos from last week|file movie
    pdfs in Documents|file pdf
    """
    static func cases(_ text:String) -> [(String,[String])] {
        text.split(separator:"\n").map { line in
            let pieces = line.components(separatedBy:"|")
            return (pieces[0],Array(pieces.dropFirst()))
        }
    }

    static func command(_ input:String) -> String {
        guard let a = planned(input).first?.action else {return "none"}
        switch a {
        case .open(let app): return "app "+app.name
        case .ui(let app,let request):
            switch request {
            case .message(let name,_): return "message "+app.name+" "+name
            case .add(_,let task): return "task "+app.name+" "+task
            case .search(let term): return "search "+app.name+" "+term
            default: return request.route.rawValue+" "+app.name
            }
        case .event(let e):
            var c=Calendar(identifier:.gregorian); c.timeZone=e.zone
            return String(format:"event %d:%02d %d",c.component(.hour,from:e.start),c.component(.minute,from:e.start),e.durationMinutes)
        case .web(let d): return "web "+(d.url.host ?? "")+" "+(d.browser?.name ?? "default")
        default: return a.route.rawValue
        }
    }
}
final class RelevanceTests:XCTestCase {
    func testFirstResults() throws {
        for (group,data) in [("emoji",SearchCorpus.emoji),("commands",SearchCorpus.commands),("scopes",SearchCorpus.scopes)] {
            var correct=0
            let cases=SearchCorpus.cases(data)
            for (text,want) in cases {
                let q=LocalQuery(text,catalog:sampleCatalog)
                let actual:String
                if group=="emoji" {
                    let best = EmojiIndex.shared.search(q).first?.0.glyph
                    actual = best == nil ? "-" : want[0]=="*" ? "*" : best!
                } else if group=="scopes" {
                    let kind=q.kind ?? (q.source != nil ? "-" : "")
                    actual=q.privateQuery && !q.canAskJev ? "private" : [q.focus?.rawValue ?? "none",kind,q.source ?? ""].filter{!$0.isEmpty}.joined(separator:" ")
                } else {
                    let result=SearchCorpus.command(text)
                    actual=want[0]=="no event" && !result.hasPrefix("event ") ? "no event" : result
                }
                if want.contains(actual) {correct+=1}
                XCTAssertTrue(want.contains(actual),"\(group) [\(text)] expected \(want.joined(separator:"/")) got \(actual)")
            }
            print("Relevance \(group): \(correct)/\(cases.count) first results")
        }
    }
}
