import AppKit
import SwiftUI
import ServiceManagement

@MainActor struct Preferences:View {
    unowned var owner:AppDelegate
    @ObservedObject private var index:ContentIndex
    private var history:State<Bool>
    private var login:State<Bool>
    private var smart:State<Bool>
    private var access=State(initialValue:AXIsProcessTrusted())
    private var source=State(initialValue:Jev.keySource)
    private var notice=State(initialValue:"")
    private var clearing=State(initialValue:false)
    private var editingLocations=State(initialValue:false)
    private var editingKey=State(initialValue:false)

    init(owner:AppDelegate) {
        self.owner=owner
        index=owner.coordinator.contentIndex
        history=State(initialValue:!owner.watcher.paused)
        login=State(initialValue:SMAppService.mainApp.status == .enabled)
        smart=State(initialValue:UserDefaults.standard.bool(forKey:Jev.enabledKey))
    }

    private func refresh() {
        access.wrappedValue=AXIsProcessTrusted()
        history.wrappedValue = !owner.watcher.paused
        owner.updateStatus()
        Task { @MainActor in
            if let current=try? await Jev.shared.configure(.refresh) {source.wrappedValue=current}
        }
    }

    private var general:some View {
        Section("General") {
            LabeledContent("Show onebar") {
                Text(owner.shortcut.label).font(.system(.body,design:.rounded).weight(.semibold))
                if !owner.shortcut.isPrimary {
                    Button("Retry ⌘Space") {owner.register();owner.showSettings()}
                }
            }
            Toggle("Open at login",isOn:login.projectedValue).onChange(of:login.wrappedValue) { _,on in
                do {
                    if on {try SMAppService.mainApp.register()} else {try SMAppService.mainApp.unregister()}
                    if SMAppService.mainApp.status == .requiresApproval {SMAppService.openSystemSettingsLoginItems()}
                } catch {notice.wrappedValue="Review onebar in Login Items."}
            }
            LabeledContent("App controls") {
                if access.wrappedValue {
                    Label("Accessibility enabled",systemImage:"checkmark.circle.fill")
                        .foregroundStyle(.secondary)
                } else {
                    Button("Allow Access…") {
                        _=AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt":true] as CFDictionary)
                    }
                }
            }.help("Run reviewed actions in running apps using macOS Accessibility. Messages stay as drafts.")
        }
    }

    private var files:some View {
        Section("File search") {
            Toggle("Recognize text in images, scans and videos",
                   isOn:Binding(get:{index.locations.enabled}, set:{ enabled in
                var choices=index.locations
                choices.enabled=enabled
                owner.coordinator.applyLocations(choices)
            }))
            HStack {
                Text(index.status).font(.callout).foregroundStyle(.secondary).lineLimit(1)
                Spacer()
                Button("Search Options…") {editingLocations.wrappedValue=true}
            }
        }
    }

    private var clipboard:some View {
        Section("Clipboard") {
            Toggle("Remember copies on this Mac",isOn:history.projectedValue)
                .onChange(of:history.wrappedValue) { _,v in owner.watcher.paused = !v }
            HStack {
                if history.wrappedValue && owner.watcher.needsAccess {
                    Button("Check Access") {owner.watcher.tick(manual:true);notice.wrappedValue=owner.watcher.status}
                } else {
                    Text(history.wrappedValue ? "Encrypted locally · Up to 3,000 items" : "History paused")
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Clear History…") {clearing.wrappedValue=true}
            }
        }
    }

    private var ranking:some View {
        Section("Jev") {
            Toggle("Automatically rank actions",isOn:smart.projectedValue)
                .onChange(of:smart.wrappedValue) { _,v in UserDefaults.standard.set(v,forKey:Jev.enabledKey) }
            HStack {
                Text(source.wrappedValue.title).font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button(source.wrappedValue.available ? "Manage Key…" : "Add API Key…") {
                    owner.watcher.enteringKey=true
                    editingKey.wrappedValue=true
                }
            }
            Text(source.wrappedValue.available ?
                 "Automatic ranking sends TypeSafe a redacted pattern. For math, the numbers stay on your Mac. ⌘Return sends what you typed." :
                 "Add your own TypeSafe key to use Jev. Search works without a key.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }
    }

    var body: some View {
        Form {
            general
            files
            clipboard
            ranking
            if !notice.wrappedValue.isEmpty {Text(notice.wrappedValue).foregroundStyle(.secondary)}
        }
        .formStyle(.grouped)
        .frame(width:508).frame(minHeight:360,idealHeight:658,maxHeight:.infinity)
        .onAppear {refresh()}
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for:NSWindow.didBecomeKeyNotification)) { _ in
            access.wrappedValue=AXIsProcessTrusted()
        }
        .sheet(isPresented:editingLocations.projectedValue) {
            LocationEditor(coordinator:owner.coordinator,close:{editingLocations.wrappedValue=false})
        }
        .sheet(isPresented:editingKey.projectedValue,onDismiss:{owner.watcher.enteringKey=false}) {
            KeyEditor(source:source.projectedValue,close:{editingKey.wrappedValue=false})
        }
        .alert("Clear onebar’s clipboard history?",isPresented:clearing.projectedValue) {
            Button("Cancel",role:.cancel) {}
            Button("Clear History",role:.destructive) {
                Task { @MainActor in
                    do {try await ClipboardVault.shared.clear();notice.wrappedValue="Clipboard history cleared."}
                    catch {notice.wrappedValue="Couldn’t clear clipboard history."}
                }
            }
        } message: {Text("This removes onebar’s saved copies. Your current clipboard stays intact.")}
    }
}

@MainActor private struct LocationEditor:View {
    let coordinator:Coordinator
    let close:()->Void
    private var draft:State<SearchLocations>
    private var issue=State(initialValue:"")
    private var rebuild=State(initialValue:false)

    init(coordinator:Coordinator,close:@escaping ()->Void) {
        self.coordinator=coordinator;self.close=close
        draft=State(initialValue:coordinator.searchLocations)
    }
    private func select(excluding:Bool) {
        let picker=NSOpenPanel()
        picker.canChooseFiles=false;picker.canChooseDirectories=true
        picker.canCreateDirectories=false;picker.allowsMultipleSelection=true;picker.resolvesAliases=false
        picker.directoryURL=draft.wrappedValue.home
        picker.prompt=excluding ? "Exclude" : "Include"
        picker.message=excluding ? "Choose folders to hide from onebar file searches." :
            "Select folders, or select your home folder to include Desktop, Documents and Downloads together."
        picker.begin { response in
            guard response == .OK else {return}
            var scope=draft.wrappedValue
            var skipped=false
            for folder in picker.urls {
                if excluding {
                    if !scope.exclude(folder) {skipped=true}
                } else if folder.standardizedFileURL.path == scope.home.path {
                    for name in SearchLocations.protectedNames {
                        let root=scope.home.appendingPathComponent(name,isDirectory:true)
                        if !scope.isExcluded(root),!scope.include(root) {skipped=true}
                    }
                } else if !scope.include(folder) {skipped=true}
            }
            draft.wrappedValue=scope
            issue.wrappedValue=skipped ? "Some locations are restricted, unavailable or excluded." : ""
        }
    }
    private func list(_ roots:[URL],excluding:Bool) -> some View {
        ForEach(roots,id:\.path) { folder in
            HStack {
                Label((folder.path as NSString).abbreviatingWithTildeInPath,systemImage:"folder")
                    .lineLimit(1).truncationMode(.middle).help(folder.path)
                Spacer()
                Button {
                    if excluding {draft.wrappedValue.unexclude(folder)}
                    else {draft.wrappedValue.forget(folder)}
                } label: {Image(systemName:"minus.circle")}
                    .buttonStyle(.borderless)
                    .accessibilityLabel("Remove "+folder.lastPathComponent)
            }
        }
    }
    var body:some View {
        VStack(spacing:0) {
            Form {
                Section("Search this Mac") {
                    Text("Spotlight finds names and document text automatically. onebar also reads text in local images, scanned PDFs, subtitles and sampled video frames.")
                        .fixedSize(horizontal:false,vertical:true)
                    Text("Recognition runs on this Mac. onebar encrypts cached results and clears them when you turn recognition off.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }
                Section("Extra locations") {
                    Text("Include local folders Spotlight misses. To recognize media in Desktop, Documents and Downloads together, choose your home folder.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    list(draft.wrappedValue.included,excluding:false)
                    Button("Include Folders…") {select(excluding:false)}
                }
                Section("Excluded from search") {
                    list(draft.wrappedValue.excluded,excluding:true)
                    Button("Exclude Folders…") {select(excluding:true)}
                }
                if !issue.wrappedValue.isEmpty {Text(issue.wrappedValue).foregroundStyle(.secondary)}
            }.formStyle(.grouped)
            HStack {
                if draft.wrappedValue.enabled {
                    Button(rebuild.wrappedValue ? "Will rebuild on save" : "Rebuild Index") {rebuild.wrappedValue=true}
                        .disabled(rebuild.wrappedValue)
                }
                Spacer()
                Button("Cancel",action:close).keyboardShortcut(.cancelAction)
                Button("Done") {
                    if draft.wrappedValue != coordinator.searchLocations || rebuild.wrappedValue {
                        coordinator.applyLocations(draft.wrappedValue,clear:rebuild.wrappedValue)
                    }
                    close()
                }.keyboardShortcut(.defaultAction)
            }.padding(18)
        }.frame(width:474,height:480)
    }
}

@MainActor private struct KeyEditor:View {
    @Binding var source:JevKeyStore.Source
    let close:()->Void
    private var secret=State(initialValue:"")
    private var status=State(initialValue:"")
    private var saving=State(initialValue:false)
    private var removing=State(initialValue:false)

    private func apply(_ change:JevKeyStore.Change) {
        guard !saving.wrappedValue else {return}
        saving.wrappedValue=true
        secret.wrappedValue=""
        Task { @MainActor in
            defer {saving.wrappedValue=false}
            do {
                source=try await Jev.shared.configure(change)
                if source == .locked {status.wrappedValue=source.title}
                else if case .reconnect=change,!source.available {status.wrappedValue="No configured key found."}
                else {close()}
            } catch {status.wrappedValue=error.localizedDescription}
        }
    }
    var body:some View {
        VStack(alignment:.leading,spacing:14) {
            Text("Your TypeSafe key").font(.headline)
            Text("onebar saves your key in this Mac’s Keychain. It never shows the saved value.")
                .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            SecureField(source.available ? "New API key" : "TypeSafe API key",text:secret.projectedValue)
                .textFieldStyle(.roundedBorder).controlSize(.large).accessibilityLabel("TypeSafe API key")
            if !status.wrappedValue.isEmpty {Text(status.wrappedValue).foregroundStyle(.secondary)}
            HStack {
                if source.available {
                    Button(source == .keychain ? "Remove Key…" : "Disconnect…",role:.destructive) {removing.wrappedValue=true}
                } else if source == .disconnected {
                    Button("Use Configured Key") {apply(.reconnect)}
                }
                Spacer()
                Button("Cancel",action:close).keyboardShortcut(.cancelAction)
                Button("Save Key") {apply(.save(secret.wrappedValue))}
                    .keyboardShortcut(.defaultAction)
                    .disabled(JevKeyStore.validated(secret.wrappedValue)==nil)
            }
        }
        .padding(22).frame(width:420)
        .disabled(saving.wrappedValue)
        .onDisappear {secret.wrappedValue=""}
        .alert("Disconnect Jev from onebar?",isPresented:removing.projectedValue) {
            Button("Cancel",role:.cancel) {}
            Button("Disconnect",role:.destructive) {apply(.disconnect)}
        } message: {
            Text(source == .keychain ? "This removes onebar’s key from Keychain. It won’t revoke the key at TypeSafe." :
                 "onebar will stop reading the configured key. The original stays where it is.")
        }
    }
}
