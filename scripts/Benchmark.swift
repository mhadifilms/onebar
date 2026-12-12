import Foundation

/// A release-mode timing check on synthetic controls. No desktop permissions, network or app launches.
@main enum Benchmark {
    static func main() throws {
        guard CommandLine.arguments.count == 2 else { throw OnebarError("Pass the Models folder.") }
        let root = URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)
        let pointer = try Pointer(root:root.appendingPathComponent("tua"))
        let potion = try Potion(root:root.appendingPathComponent("potion"))
        let names = ["Inbox","Projects","Settings","Add task","Search","Favorites","Today","Activity",
                     "Explore","New message","Contacts","Layout","Help","Zoom In","Window","Move",
                     "Sidebar","Edit","New window","Custom","History","Show All","File","View"]
        let controls = names.enumerated().map { i,label in
            PointerItem(kind:i == 4 ? .textbox : .button,label:label,focused:i == 4,
                        bounds:CGRect(x:0.05,y:0.05+Double(i)*0.037,width:0.32,height:0.03))
        }
        let prompt = "Click New message"
        var ms = [Double]()
        for run in 0..<105 {
            let t = ProcessInfo.processInfo.systemUptime
            let result = pointer.predict(prompt,items:controls)
            let elapsed = (ProcessInfo.processInfo.systemUptime-t)*1_000
            guard result.click.count == names.count,result.click.allSatisfy(\.isFinite) else {throw OnebarError("Invalid pointer output.")}
            if run >= 5 {ms.append(elapsed)}
        }
        ms.sort()
        print(String(format:"TUA-1 · %d synthetic controls · 100 warm inferences · median %.2f ms · p95 %.2f ms",controls.count,ms[49],ms[94]))
        let query = potion.encode("film director")
        let clip = potion.encode("cinema and movies")
        guard query.count == 256,Weights.dot(clip,query).isFinite else {throw OnebarError("Invalid embedding output.")}
        print("Potion · 256-dimensional embedding and dot product verified")
    }
}
