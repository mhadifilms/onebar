#if !ONEBAR_PORTABLE_TESTS
import XCTest
#endif
import Foundation
@testable import onebar

final class QueueTests:XCTestCase {
    @MainActor func testQueue() async throws {
        let jobs=WorkQueue()
        var log=[String]()
        var released=false
        var displays=0
        func run(_ name:String,_ kind:WorkQueue.Lane) throws -> UUID {
            try jobs.enqueue(name:name,key:name.hashValue,lane:kind,work:{ progress in
                log.append("start "+name);progress("Doing "+name)
                while !released {try await Task.sleep(nanoseconds:10_000_000)}
                log.append("end "+name)
                return .prepared(name)
            },show:{_ in displays+=1})
        }
        let first=try run("1",.control)
        let second=try run("2",.control)
        let waiting=try run("3",.control)
        let a=try run("a",.read)
        let b=try run("b",.read)
        let c=try run("c",.read)
        do {_=try run("c",.read);XCTAssertTrue(false)} catch {XCTAssertTrue(error.localizedDescription.contains("Already"))}
        _=try run("d",.read)
        _=try run("e",.read)
        do {_=try run("f",.read);XCTAssertTrue(false)} catch {XCTAssertTrue(error.localizedDescription.contains("Eight"))}
        try await Task.sleep(nanoseconds:45_000_000)
        XCTAssertEqual(log,["start 1","start a","start b"])
        XCTAssertEqual(jobs.entry(first)?.stage,.running)
        XCTAssertEqual(jobs.entry(first)?.detail,"Doing 1")
        XCTAssertEqual(jobs.entry(second)?.stage,.waiting)
        XCTAssertEqual(jobs.entry(a)?.stage,.running)
        XCTAssertEqual(jobs.entry(b)?.stage,.running)
        XCTAssertEqual(jobs.entry(c)?.stage,.waiting)
        jobs.remove(first)
        XCTAssertNotNil(jobs.entry(first))
        jobs.stop(waiting)
        XCTAssertEqual(jobs.entry(waiting)?.stage,.stopped)
        jobs.stop(first)
        XCTAssertEqual(jobs.entry(first)?.stage,.stopping)
        try await Task.sleep(nanoseconds:50_000_000)
        XCTAssertEqual(jobs.entry(first)?.stage,.stopped)
        XCTAssertEqual(jobs.entry(second)?.stage,.running)
        XCTAssertEqual(log.last,"start 2")
        released=true
        for _ in 0..<120 where jobs.entries.contains(where:{$0.stage.active}) {try await Task.sleep(nanoseconds:10_000_000)}
        XCTAssertEqual(jobs.entry(second)?.stage,.ready)
        XCTAssertEqual(jobs.entry(c)?.stage,.ready)
        XCTAssertFalse(log.contains("end 1"))
        XCTAssertFalse(log.contains("start 3"))
        XCTAssertEqual(displays,0)
        jobs.display(second)
        XCTAssertEqual(displays,1)
        jobs.display(first)
        XCTAssertEqual(displays,1)
        let bounded=WorkQueue(timeout:0.05,retention:0.1)
        let timed=try bounded.enqueue(name:"times out",key:91,lane:.control,work:{_ in
            try await Task.sleep(nanoseconds:30_000_000_000)
            return .opened
        },show:{_ in XCTAssertTrue(false)})
        try await Task.sleep(nanoseconds:100_000_000)
        XCTAssertEqual(bounded.entry(timed)?.stage,.stopped)
        XCTAssertTrue(bounded.entry(timed)?.detail.contains("Timed out")==true)
        try await Task.sleep(nanoseconds:150_000_000)
        XCTAssertNil(bounded.entry(timed))
    }
}
