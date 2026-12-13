# onebar

Press **⌘Space** and type `search Slack for rough cut`. Keep working while onebar searches the running app. Read the matching messages in the bar, work out `4:5 at 1080 wide` or review a new task for Todoist.

[Download for Apple silicon](https://github.com/mhadifilms/onebar/releases/download/v0.2.0/onebar-0.2.0-macos-arm64.zip) · [Watch the demo](https://github.com/mhadifilms/onebar/releases/download/v0.2.0/onebar-0.2.0-demo.mp4) · [Build from source](#build-from-source)

[![onebar showing three sample search results for a rough cut, with the selected message expanded](docs/onebar.png)](https://github.com/mhadifilms/onebar/releases/download/v0.2.0/onebar-0.2.0-demo.mp4)

## Install

onebar 0.2.0 is a prototype for **macOS 26 or later on Apple silicon**. It includes the local models. You can start without an account or API key.

**This download is signed with Developer ID and has not been notarized by Apple.** macOS may block the first launch. You can [build it locally](#build-from-source) or check the [release checksum](https://github.com/mhadifilms/onebar/releases/download/v0.2.0/onebar-0.2.0-macos-arm64.zip.sha256) and follow [Apple’s guidance for opening downloaded apps](https://support.apple.com/en-us/102445). Only open an app you trust.

1. Unzip the download, move **onebar.app** to Applications and open it.
2. Click the magnifying glass in the menu bar to see your shortcut. If Spotlight or another launcher owns **⌘Space**, onebar tries **⌃⌥⌘Space**, then **⌃⇧Space**. Free up the shortcut in the other app or in **System Settings → Keyboard → Keyboard Shortcuts → Spotlight**, then choose **Retry ⌘Space** in onebar.
3. Try `joy emoji` and press **Return** to copy 😂. Press **⌘,** for Settings.

**On first launch**, onebar starts remembering new copies and looking for text in local files. You can pause both in Settings. Jev needs your own TypeSafe key. [See what stays on your Mac](#privacy-and-app-controls).

## Try it

| Type | What happens |
| --- | --- |
| `saf` then **Tab** | Complete Safari and narrow to websites. |
| `google night train photography in Safari` | Search in Safari. Leave off the browser name to use your default. |
| `~/Documents/` or `find storyboard in Downloads` | Browse a folder or search for a file. |
| `file containing lavender symposium` | Find a document by its contents when you forget its name. |
| `screenshot with the revised budget` | Search text in saved screenshots and images you copied. |
| `video showing copper island` | Preview a matching video frame or subtitle with its time. |
| `YouTube link from Slack` | Find a link onebar remembered when you copied it from Slack. |
| `cipyright emoji` | Find ©️ even with a typo. |
| `4:5 at 1080 wide` | Get the dimensions for a portrait export, 1080 × 1350 px. |
| `1.5 min at 60fps` | Get the frame count, 5400 frames. |
| `how long to upload 80 GB at 50 Mbps?` | Estimate 3 hr 33 min 20 sec at a constant rate, before network overhead. |
| `3pm PT tomorrow in London` | See the local time and date in London. |
| `we split a $95 meal six ways with 18% tip` | See the cost per person, $18.68. |
| `Clock stopwatch`, then `Clock start` | Confirm each control in turn to start the stopwatch in Clock. |
| `search Slack for rough cut` | Run the search in Slack and read matching messages in onebar. |
| `find links about the cut in Slack` | Filter the returned messages for web links. Press Return to copy one. |
| `show me today's tasks in Todoist` | Read the Today list if the running app exposes it. |
| `add marker in Resolve` | Find the matching control or menu item and review it before it runs. |
| `⌘Z in Photoshop` | See which menu command has that shortcut. Confirm to choose it. |
| `Slack #stu` or `Slack @sa` | Look for accessible channels or people in the running app. |
| `ask Sam on Slack if he can review the cut` | Review the wording and recipient. You send the draft in Slack. |
| `ask ChatGPT to summarize this` | Preview a prompt with your selected text. |
| `add a task to book the studio in Todoist` | Review the task. onebar can add it if the app exposes an unambiguous task form. |
| `meet Sam Friday at 2pm for 45 min` | Review a calendar block. Confirm to save it to your default calendar without inviting anyone. |

**↑↓** selects a result. **Tab** completes it. **Return** performs the displayed action. **Esc** goes back or closes the panel. In a message, click the app, recipient or message to edit it. **⌥Return** reveals files in Finder. **⇧⌘Delete** removes a saved clipboard entry. Press **⌘J** to check queued searches and actions. **⌘.** stops the selected job or the one you just started. Once you type another query, **⌘.** opens the queue so you can choose which job to stop.

Use **⇧←** or **⇧→** to extend a selection. Hold **⌥** with those keys to select a word at a time. **⌘A**, **⌘X**, **⌘C**, **⌘V**, **⌘Z** and **⇧⌘Z** work in the search field. With no text selected, **⌘C** copies the inline answer.

Math, unit conversions, time zones and common word problems work offline. For some questions with two quantities, Jev can suggest which calculation to use. onebar shows the formula and calculates the answer on your Mac.

The demo records the native onebar panel. For privacy, the Slack and Todoist examples use sample data in an isolated Mac test app. onebar uses macOS Accessibility to search it and create the reviewed task. The calculations run locally.

## Search a running app

Type `find messages about the edit in Slack` and press **Return**. onebar looks for a search field in the running app, submits the topic and reads back the rows it can verify. Use **↑↓** to read each result in full or **Return** to copy it. You can keep typing while it works and come back to the results with **⌘J**.

The app can remember the search and stay on its results screen. onebar only sees rows the app makes available to macOS. **Quick search** shows matches from suggestions, such as tasks and projects in Todoist. onebar skips commands in that list. **Current window only** means onebar found matching text but couldn’t verify a full search. A name in a request narrows the results to rows that include that name. A mention alone doesn’t establish who wrote a message.

App controls need an accessible window. Some apps keep running after you close the last window. Leave a window open in the background for onebar to use. onebar won’t launch a closed app or reopen a window to run a command. Some controls can bring their own app forward. If focus changes, onebar stops. It leaves existing drafts alone and reads messaging lists such as Unread only when they’re already available. For shortcuts, onebar checks the named menu item again after review and never sends keystrokes.

## Find files by what you remember

Start typing. Spotlight searches filenames and document text straight away. onebar uses Apple Vision to recognize text in local images, scanned PDF pages and sample frames from videos. It also checks SRT and VTT subtitles. It doesn’t transcribe audio. A brief shot between samples can be missed.

Recognition starts automatically and works through recent files first. You can keep searching while it runs. Spotlight sometimes confirms the words without their order. Those results say **Matching words**. A verified passage shows the matching text.

**Settings → File search → Search Options** lets you exclude folders or include extra local folders. You can select multiple folders at once. To include Desktop, Documents and Downloads for recognition, select your home folder in the picker. onebar skips hidden folders, libraries, cloud placeholders and likely secrets. Files marked executable can only be previewed or revealed in Finder after onebar checks the media format.

## Privacy and app controls

onebar runs in Swift with AppKit and SwiftUI. The bundled [TUA-1 and Potion models](THIRD_PARTY_NOTICES.md) help rank controls and search matches. It uses the controls that running apps expose to macOS. No per-app connectors or training are required.

- **Files** stay on your Mac. onebar keeps a working index in memory and encrypts its media cache with a device Keychain key. Turn recognition off to clear the cache and keep searching with Spotlight. Sensitive filename searches require authentication before revealing a result.
- **Clipboard history** starts on. New copies are encrypted locally, up to 3,000 entries or 512 MB. macOS may ask for paste access. onebar skips items marked private and filters likely secrets, but it can miss some. Pause history before copying sensitive material. You can clear saved copies in Settings.
- **Jev** ranking starts on and requires your own TypeSafe key. Add it in **Settings → Jev → Add API Key**. onebar stores it in this Mac’s Keychain. You can replace or remove it under **Manage Key**. With no saved key, onebar can use `TYPESAFE_API_KEY` from the launch environment or `~/.config/typesafe/env`. Disconnecting leaves those sources alone. Without a key, local search and controls still work.
- **Automatic ranking** sends TypeSafe a redacted command pattern and possible action categories. For math, that pattern uses placeholders for the numbers. **⌘Return** sends the eligible typed command, including any numbers. Explicit app and clipboard searches and detected sensitive searches skip Jev. File contents, clipboard matches and screen contents stay local.
- **App controls** use native Accessibility. Grant access in **System Settings → Privacy & Security** under **Accessibility** or **Device Control and Data Access**. You review changes first. Messages stay as drafts. If onebar can’t verify an action, check the app before retrying.
- **Calendar** requests write-only access when you confirm an event.
- **Online actions** use your browser or the app you choose. A request to follow an official result can also check the publisher’s public sitemap.

## Build from source

Use Swift 6.2 or later and the macOS 26 SDK or newer. The build downloads pinned model files from Hugging Face and verifies them against [the manifest](Resources/MODELS.sha256).

```sh
git clone https://github.com/mhadifilms/onebar.git
cd onebar
./scripts/install.sh
```

The installer builds a release bundle and opens it from `~/Applications`. Use `./scripts/install.sh --no-launch` to install without opening it, or `./scripts/build.sh` to build only. A fresh source install uses an ad hoc signature by default. If you change the signing identity, macOS may ask you to grant access again.

```sh
./scripts/test.sh             # Parser, local models, search, privacy and panel behavior
./scripts/audit-search.sh     # First results for emoji, shortcodes and installed apps
./scripts/test-native.sh      # Optional isolated Accessibility test
./scripts/test-native.sh --search Slack design  # Runs a real background search and prints counts only
ONEBAR_TEST_SPOTLIGHT=1 ./scripts/test.sh  # Also test live imports with temporary files in your home folder
```

To uninstall, turn off **Open at login** and file recognition, clear any history you want removed and remove your saved Jev key. Quit from the menu bar and move the app to the Trash.

## License

[MIT](LICENSE). The bundled data and models retain their [upstream licenses](THIRD_PARTY_NOTICES.md).
