#if ONEBAR_PORTABLE_TESTS
import Foundation
import AppKit
@testable import onebar

class XCTestCase {}
struct TestFailure: Error { let error: String }
private var assertions = 0, failures = 0
func XCTAssertTrue(_ condition:Bool, _ note:String="", file: StaticString = #fileID, line: UInt = #line) {
    assertions += 1
    if !condition { failures += 1; print("FAIL \(file):\(line) \(note)") }
}
func XCTAssertFalse(_ condition: Bool,_ note:String="",file:StaticString = #fileID,line:UInt = #line) {
    XCTAssertTrue(!condition,note,file:file,line:line)
}
func XCTAssertEqual<T:Equatable>(_ a:T,_ b:T,_ note:String="",file:StaticString = #fileID,line:UInt = #line) {
    XCTAssertTrue(a == b,note + " · \(a) ≠ \(b)",file:file,line:line)
}
func XCTAssertNil<T>(_ x:T?,_ note:String="",file:StaticString = #fileID,line:UInt = #line) {
    XCTAssertTrue(x == nil,note,file:file,line:line)
}
func XCTAssertNotNil<T>(_ x:T?,_ note:String="",file:StaticString = #fileID,line:UInt = #line) {
    XCTAssertTrue(x != nil,note,file:file,line:line)
}
func XCTAssertEqual(_ a:Float,_ b:Float,accuracy:Float,_ note:String="",file:StaticString = #fileID,line:UInt = #line) {
    XCTAssertTrue(abs(a-b) <= accuracy,note + " · \(a) vs \(b)",file:file,line:line)
}
func XCTAssertGreaterThan<T:Comparable>(_ a:T,_ b:T,_ note:String="",file:StaticString = #fileID,line:UInt = #line) {
    XCTAssertTrue(a>b,note,file:file,line:line)
}
func XCTUnwrap<T>(_ value:T?,_ note:String="",file:StaticString = #fileID,line:UInt = #line) throws -> T {
    guard let value else {throw TestFailure(error:"Unwrap failed at \(file):\(line) \(note)")}
    assertions += 1
    return value
}

@main enum TestRunner {
    @MainActor static func main() async {
        _ = NSApplication.shared
        do {
            let model = ModelTests()
            try model.testPointerParity()
            try model.testSemantics()
            print("Local model parity and semantic ranking passed")
            let commands = CommandTests()
            try commands.testAppRequests()
            try commands.testWeb()
            try commands.testCalendar()
            try commands.testRoutingPrivacy()
            let search=SearchTests()
            try RelevanceTests().testFirstResults()
            try search.testEmoji()
            try search.testFiles()
            try await search.testLocalFileFallback()
            try search.testRecallFilters()
            try await search.testEncryptedPasteboard()
            try await search.testVision()
            let ui=ExecutorTests()
            try ui.testSafety()
            try await ui.testBoundedMessage()
            try await ui.testAppActions()
            try await PanelTests().testSearchToClipboard()
            let context = ContextTests()
            try context.testReferenceOrder()
            try await context.testDirectory()
            try await context.testSelection()
            try context.testHelperSelection()
            try await context.testContextPanel()
            try await PanelTests().testPrivateDefaults()
        } catch { print("FAIL",error); failures += 1 }
        print("\(assertions) assertions, \(failures) failures")
        exit(failures == 0 ? 0 : 1)
    }
}
#endif
