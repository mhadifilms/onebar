# onebar

Press **⌘Space** to find something on your Mac or control an app. With Clock open, type `Clock stopwatch` to switch tabs, then `Clock start` to start the stopwatch. You can review each action before onebar clicks.

[Download for Apple silicon](https://github.com/mhadifilms/onebar/releases/download/v0.1.0/onebar-0.1.0-macos-arm64.zip) · [Watch the demo](https://github.com/mhadifilms/onebar/releases/download/v0.1.0/onebar-launch.mp4) · [Build from source](#build-from-source)

[![onebar in dark mode, showing Sam as the Slack recipient and the draft “can you review the cut?”](docs/onebar.png)](https://github.com/mhadifilms/onebar/releases/download/v0.1.0/onebar-launch.mp4)

## Install

The first release is a prototype for **macOS 26 or later on Apple silicon**. It includes the local models. You can start without an account or API key.

**This download is signed with Developer ID and has not been notarized by Apple.** macOS may block the first launch. You can [build it locally](#build-from-source) or check the [release checksum](https://github.com/mhadifilms/onebar/releases/download/v0.1.0/onebar-0.1.0-macos-arm64.zip.sha256) and follow [Apple’s guidance for opening downloaded apps](https://support.apple.com/en-us/102445). Only open an app you trust.

1. Unzip the download, move **onebar.app** to Applications and open it.
2. Click the magnifying glass in the menu bar to see your shortcut. If Spotlight or another launcher owns **⌘Space**, onebar tries **⌃⌥⌘Space**, then **⌃⇧Space**. Free up the shortcut in the other app or in **System Settings → Keyboard → Keyboard Shortcuts → Spotlight**, then choose **Retry ⌘Space** in onebar.
3. Try `joy emoji` and press **Return** to copy 😂. Open **⌘,** to turn on clipboard history or launch at login.

## Try it

| Type | What happens |
| --- | --- |
| `saf` then **Tab** | Complete Safari and narrow to websites. |
| `google night train photography in Safari` | Search in Safari. Leave off the browser name to use your default. |
| `~/Documents/` or `find storyboard in Downloads` | Browse a folder or search for a file. |
| `YouTube link from Slack` | Find a link onebar remembered when you copied it from Slack. |
| `cipyright emoji` | Find ©️ even with a typo. |
| `Clock stopwatch`, then `Clock start` | Confirm each control in turn to start the stopwatch in Clock. |
| `search Font Book for Avenir` | Filter the fonts installed on your Mac. |
| `Slack #stu` or `Slack @sa` | Look for accessible channels or people in the running app. |
| `ask Sam on Slack if he can review the cut` | Review the wording and recipient. You send the draft in Slack. |
| `ask ChatGPT to summarize this` | Preview a prompt with your selected text. |
| `add a task to book the studio in Todoist` | Open the task composer and try to fill the title. You save it there. |
| `meet Sam Friday at 2pm for 45 min` | Review a calendar block. Confirm to save it to your default calendar without inviting anyone. |

**↑↓** selects a result. **Tab** completes it. **Return** performs the displayed action. **Esc** goes back or closes the panel. In a message, click the app, recipient or message to edit it. **⌥Return** reveals files in Finder. **⇧⌘Delete** removes a saved clipboard entry.

In the demo, onebar uses macOS Accessibility to start the stopwatch in Clock and search Font Book. The Slack examples, clipboard entry and files use sample data. The message and calendar event stop at review.

## What stays on your Mac

onebar is built with Swift, AppKit and SwiftUI. It discovers installed apps and uses macOS Accessibility to read the controls they expose. The local [TUA-1 and Potion models](THIRD_PARTY_NOTICES.md) help rank controls and search matches. There’s no per-app training or sign-in.

- **Files and emoji** use Spotlight, local folder searches, Vision and the bundled emoji index. Matches depend on indexing and file access. Sensitive filename searches hide names and paths until you authenticate.
- **Clipboard history** starts off. Enable **Remember copies on this Mac** in Settings to record new copies. History is encrypted with a local Keychain key and limited to 3,000 entries or 512 MB. onebar skips marked private items and some likely secrets. Pause history before copying sensitive material. You can clear saved items in Settings.
- **App controls** need permission in **System Settings → Privacy & Security → Accessibility**. Apps vary in what they expose. If onebar can’t verify a recipient or text field, you may need to finish in the app. The optional BackgroundComputerUse adapter starts off and requires a separately installed local helper.
- **Calendar** requests write-only access when you confirm an event.
- **Online actions** use your browser or the app you choose. A request to follow an official result can also check the publisher’s public sitemap.
- **Jev from TypeSafe** is optional. Set `TYPESAFE_API_KEY` in the launch environment or in `~/.config/typesafe/env` to make it available. **⌘Return** sends an eligible typed command to TypeSafe. Automatic ranking starts off. If enabled, it sends a command pattern and possible action categories. Detected sensitive searches and explicit clipboard searches skip Jev.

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
```

To uninstall, disable **Open at login**, clear any history you want removed, quit from the menu bar and move the app to the Trash.

## License

[MIT](LICENSE). The bundled data and models retain their [upstream licenses](THIRD_PARTY_NOTICES.md).
