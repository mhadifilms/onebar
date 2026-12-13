import Foundation

/// Session only. Only explicit Return/confirm can enqueue work. Browsing,
/// dismissing and typing never dispatch a command.
@MainActor final class WorkQueue {
    enum Lane {case read,control}
    enum Stage:Equatable {
        case waiting, running, stopping, stopped, ready, attention
        var active:Bool {self == .waiting || self == .running || self == .stopping}
    }
    typealias Progress = @MainActor @Sendable (String)->Void
    typealias Operation = @MainActor (@escaping Progress) async throws -> Execution
    final class Entry:Identifiable {
        let id=UUID()
        let name:String, key:Int, lane:Lane
        var folder:URL?
        var stage=Stage.waiting
        var detail="Queued"
        var operation:Operation?
        var result:Execution?
        var show:((Execution)->Void)?
        var worker:Task<Void,Never>?
        var timer:Task<Void,Never>?
        var timedOut=false
        init(name:String,key:Int,lane:Lane,operation:@escaping Operation,show:@escaping (Execution)->Void) {
            self.name=name;self.key=key;self.lane=lane;self.operation=operation;self.show=show
        }
        deinit {worker?.cancel();timer?.cancel()}
    }
    private(set) var entries=[Entry]()
    var change:()->Void = {}
    var finish:(UUID)->Void = {_ in}
    private let timeout:UInt64
    private let retention:UInt64
    init(timeout:Double = 90,retention:Double = 300) {
        self.timeout=UInt64(timeout*1e9);self.retention=UInt64(retention*1e9)
    }
    func entry(_ id:UUID) -> Entry? {entries.first{$0.id==id}}
    @discardableResult func enqueue(name:String,key:Int,lane:Lane,work:@escaping Operation,
                                    show:@escaping (Execution)->Void) throws -> UUID {
        guard !entries.contains(where:{$0.key==key && $0.stage.active}) else {throw OnebarError("Already in the queue. Press ⌘J to check it.")}
        guard entries.filter({$0.stage.active}).count<8 else {throw OnebarError("Eight jobs are active. Press ⌘J to manage them.")}
        if entries.count>=16,let old=entries.first(where:{!$0.stage.active}) {remove(old.id)}
        let item=Entry(name:name,key:key,lane:lane,operation:work,show:show)
        entries.append(item)
        pump()
        return item.id
    }
    private func pump() {
        for item in entries where item.stage == .waiting {
            let used=entries.filter { $0.lane == item.lane && ($0.stage == .running || $0.stage == .stopping) }.count
            if used >= (item.lane == .read ? 2 : 1) {continue}
            guard let run=item.operation else {continue}
            item.stage = .running;item.detail="Working…";item.operation=nil
            let id=item.id
            item.worker=Task { [weak self] in
                let outcome:Execution
                do {
                    try Task.checkCancellation()
                    outcome=try await run { [weak self] message in
                        guard let self,let row=self.entry(id),row.stage == .running else {return}
                        row.detail=message;self.change()
                    }
                } catch is CancellationError {outcome = .handoff("Stopped",nil)}
                catch let problem as OnebarError {outcome = .handoff(problem.message,nil)}
                catch {outcome = .handoff("Couldn’t verify the result. Check the destination before trying again.",nil)}
                self?.complete(id,result:outcome)
            }
            item.timer=Task { [weak self, timeout] in
                do {try await Task.sleep(nanoseconds:timeout)} catch {return}
                self?.stop(id,timeout:true)
            }
        }
        change()
    }
    private func complete(_ id:UUID,result:Execution) {
        guard let row=entry(id) else {return}
        row.timer?.cancel();row.worker=nil
        if row.stage == .stopping {
            row.stage = .stopped;row.show=nil
            let reason=row.timedOut ? "Timed out" : "Stopped"
            row.detail = row.lane == .control ? reason+" · Check the app before retrying" : reason
        } else {
            row.stage = .ready
            row.result=result
            switch result {
            case .handoff(let message,_): row.stage = .attention;row.detail=message
            case .prepared(let message),.matches(_,let message),.files(_,let message): row.detail=message
            case .count(let n,_): row.detail="\(n) accessible \(n == 1 ? "match" : "matches")"
            case .contactSheet(let sheet):row.detail=sheet.label
            case .directory(let choices): row.detail="Choose from \(choices.count) matches"
            case .choose(let nodes,_): row.detail="\(nodes.count) \(nodes.count==1 ? "control" : "controls") · Review"
            case .opened: row.detail="Done"
            }
        }
        expire(row)
        pump()
        if row.result != nil {finish(id)}
    }
    private func expire(_ item:Entry) {
        let id=item.id
        item.timer=Task { [weak self,retention] in
            do {try await Task.sleep(nanoseconds:retention)} catch {return}
            self?.remove(id)
        }
    }
    func stop(_ id:UUID,timeout:Bool = false) {
        guard let row=entry(id) else {return}
        switch row.stage {
        case .waiting:
            row.operation=nil;row.show=nil;row.stage = .stopped;row.detail="Cancelled before starting"
            expire(row)
            pump()
        case .running:
            row.timedOut=timeout;row.stage = .stopping;row.detail="Stopping…"
            row.worker?.cancel()
            change()
        default:break
        }
    }
    func remove(_ id:UUID) {
        guard let row=entry(id),!row.stage.active else {return}
        row.timer?.cancel()
        entries.removeAll{$0.id==id}
        change()
    }
    func display(_ id:UUID) {
        guard let row=entry(id),let result=row.result else {return}
        row.show?(result)
    }
    var ordered:[Entry] {
        entries.filter{$0.stage.active}+entries.reversed().filter{!$0.stage.active}
    }
}

extension WorkQueue.Stage {
    var icon:String {
        switch self {
        case .waiting:return "clock"
        case .running:return "ellipsis.circle"
        case .stopping,.stopped:return "stop.circle"
        case .ready:return "checkmark.circle"
        case .attention:return "exclamationmark.circle"
        }
    }
}
