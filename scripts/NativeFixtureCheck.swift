import AppKit
import ApplicationServices
@testable import onebar

@main enum NativeFixtureCheck {
    @MainActor static func main() async {
        _ = NSApplication.shared
        guard CommandLine.arguments.count == 4,let pid=Int32(CommandLine.arguments[1]),
              UUID(uuidString:CommandLine.arguments[2]) != nil else {exit(2)}
        let helper = CommandLine.arguments[3] == "--helper"
        if helper { UserDefaults.standard.register(defaults:["allowHelper":true]) }
        let app=DesktopApp("Test Selection Fixture",id:"local.onebar.repro.fixture")
        func attach() async throws -> UITransport {
            if helper {
                guard NSRunningApplication(processIdentifier:pid)?.bundleIdentifier == app.bundleID,
                      let driver = try await HelperBridge.attach(app:app,pid:pid,allowStart:false) else {throw DesktopProblem.permission}
                return driver
            }
            guard AXIsProcessTrusted() else {throw DesktopProblem.permission}
            return NativeAccessibility(pid:pid)
        }
        guard let driver = try? await attach() else {
            print(helper ? "The local helper must already be running and authorized." : "Accessibility unavailable for the test runner.")
            exit(2)
        }
        let executor=Executor(app:app,driver:driver,pid:pid)
        executor.requireForeground=false
        do {
            let state=try await driver.read(menu:[])
            guard state.label=="onebar isolated AX fixture "+CommandLine.arguments[2],state.inputs.count==1 else {throw DesktopProblem.stale}
            let selection=try await driver.selection(.text,from:app)
            let expected = String(repeating:"Selected scene notes. ",count:36) + "Last word."
            guard selection.value==expected else {throw DesktopProblem.unverified}
            print("Selected text only verified (\(expected.count) characters)")
            guard case .directory(let choices) = try await executor.lookup("@tan"),
                  choices.map(\.target) == ["Tansy Reed","Tanya Chen"] else {throw DesktopProblem.unverified}
            print("Two matching contacts in the native picker")
            let live=try await driver.read(menu:[])
            guard live.inputs.count == 1,live.inputs[0].value=="tan" else {throw DesktopProblem.unverified}
            let chosen = choices[1]
            let fresh=Executor(app:app,driver:try await attach(),pid:pid)
            fresh.requireForeground=false
            guard case .prepared = try await fresh.choose(chosen,body:selection.value) else {throw DesktopProblem.unverified}
            let after = try await fresh.driver.read(menu:[])
            guard let draft = Executor.addressed(after,to:"Tanya Chen"),
                  Executor.verifiedInput(after,text:selection.value,expected:draft) else {throw DesktopProblem.unverified}
            let ordinary = try await driver.read(menu:[])
            guard let preview = ordinary.inputs.first,preview.verifiedInputHash == nil,
                  helper || preview.value.count == 520 else {throw DesktopProblem.unverified}
            print("Second choice and exact unsent draft verified")
        } catch {
            print("Native fixture check failed.",error.localizedDescription)
            if let state = try? await driver.read(menu:[]),state.label=="onebar isolated AX fixture "+CommandLine.arguments[2] {
                for item in state.controls where item.menu.isEmpty && (item.role=="AXButton" || item.editable) {
                    print(item.role,item.label,item.value.count,"chars",item.focused ? "focused":"")
                }
            }
            exit(1)
        }
    }
}
