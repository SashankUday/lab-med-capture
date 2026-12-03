# Lab Med Capture

Turn selected laboratory medicine study text into Anki notes using the Codex CLI and AnkiConnect.

**[Download for macOS or Windows](../../releases/latest)**

## Requirements

- Open [Anki](https://apps.ankiweb.net/) with [AnkiConnect](https://ankiweb.net/shared/info/2055492159) installed and enabled on its default local port. The app uses Anki's standard Basic and Cloze note types on a fresh setup.
- Install and sign in to the [Codex CLI](https://learn.chatgpt.com/docs/cli). Confirm it works with `codex login status` in your terminal.
- On macOS, install Python 3 if it isn't available. The app looks in the standard Homebrew, python.org and Apple tool locations. Windows bundles Python.

## macOS

Download the Apple silicon (`arm64`) or Intel (`x86_64`) ZIP from Releases. Unzip it and move **Lab Med Capture.app** to your Applications folder. The download is locally signed and isn't notarized. If macOS blocks its first launch, use **Privacy & Security → Open Anyway** for this app after verifying where you downloaded it.

1. Open the app, allow notifications and locate the stacked-rectangles icon in the menu bar.
2. Choose **Enable Selection Capture… → Request Access…** and turn on Lab Med Capture under **Privacy & Security → Accessibility** (called **Device Control and Data Access** on some macOS versions).
3. Highlight text and press **Control–Option–A**. If permission is granted but no text was captured, the app offers to use the clipboard and shows a preview.
4. The result banner offers **Copy IDs**, **Review Draft**, or **Override** when applicable. You can also choose **Run History…** or **Copy Last IDs** from the menu.

**Include Safari and Chrome URLs** is optional and may prompt for browser automation permission. The helper only reads the active tab URL for a capture. It can also use a URL supplied by the copied selection.

If selection capture asks for access after an update even though the switch is on, the permission may still refer to the previous build. Remove the old **Lab Med Capture** entry in System Settings, use **+** to add the installed app again, then quit and reopen it. **Enable Selection Capture…** confirms whether macOS recognises the current build. Ad hoc signatures are tied to a particular build, so this may recur when replacing the app. [Apple’s explanation of code-signing requirements](https://developer.apple.com/documentation/technotes/tn3127-inside-code-signing-requirements/)

To start the menu-bar helper automatically, add it under **System Settings → General → Login Items → Open at Login**. If a custom syllabus on your Desktop prompts for Desktop access, put a copy in Lab Med Capture’s data folder and point `profile.json` to that copy. Update the copy when you revise the original.

## Windows

Download the Windows x64 ZIP. Extract the entire folder and run **Lab Med Capture.exe**. Keep its companion files beside the executable. The app is unsigned, so Windows may ask you to review the download before running it.

Copy your selected text with **Ctrl+C**, then press **Ctrl+Alt+A** or choose **Use Clipboard…**. Confirm the preview. You can minimise the app between captures. The desktop window shows run history, results, and the **Copy IDs**, **Save Draft** and **Override** actions when available.

## Decks, references and history

By default, successful captures go into the **Lab Med Capture** deck. The app checks for duplicates within its configured deck and verifies the saved note, cards and destination through AnkiConnect. **Copy IDs** produces one line per card:

```text
nid:123 cid:456
nid:123 cid:457
```

A captured source URL, when available, appears in Run History and in a dedicated **Source** field if the chosen note type has one. Source links aren't added to **Extra** or **Back Extra**. Existing notes aren't edited.

Submitted text goes to Codex for drafting. Each run's input and result are retained locally in **Run History**, including drafts, skips, duplicates and errors. The data folder is `~/Library/Application Support/Lab Med Capture` on macOS or `%LOCALAPPDATA%\Lab Med Capture` on Windows.

### Optional profile

Put `profile.json` in the data folder to choose existing custom models, give Codex your own guidance, or use an existing syllabus deck hierarchy. The example shows all the keys. Omitted keys use the built-in defaults. Paths are local to your machine.

```json
{
  "deck": "My Study Deck",
  "cloze": "Cloze",
  "basic": "Basic",
  "use_subdecks": true,
  "syllabus": "~/Documents/study-syllabus.md",
  "guidance": ["~/Documents/card-writing-guide.md"]
}
```

A custom cloze model needs `Text`, and a custom Basic model needs `Front` and `Back`. If `use_subdecks` is true, create those subdecks in Anki before the first capture. Markdown is the portable syllabus format. PDF syllabuses require `pdftotext` on the app's path. Set the `LAB_MED_CODEX` environment variable to a Codex executable path if automatic discovery doesn't find it.

## Build from source

Run `python3 -m unittest test_capture.py` to check the shared worker. On a Mac with Apple command-line tools, run `./install.sh` while Lab Med Capture is closed. For Windows, build on Windows using Python 3.12 and PyInstaller:

```powershell
python -m pip install pyinstaller==6.22.0
python -m PyInstaller --noconfirm --windowed --onedir --name "Lab Med Capture" windows_app.py
```

The release workflow runs the worker tests on each platform, builds separate Mac ZIPs for Apple silicon and Intel, and runs a packaged Windows startup smoke test before publishing the release assets.
