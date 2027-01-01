# KeeperLive

A native Mac app that writes a live transcript of whatever the microphone hears. The speech model runs on the Mac, so audio never leaves it, and no audio is saved. If you connect an AI that runs in the cloud, such as Claude Code, the transcript text goes to it.

**[Download it](https://meetkeeper.app/download/keeperlive)**, signed and notarized, for macOS 14.4 or later on Apple silicon. It updates itself. Or build it yourself, as below.

Tell the people on a call that it is being transcribed, and get their consent where the law asks for it.

## Build

Needs a Mac with Apple silicon, macOS 14.4 or later, and Xcode.

```bash
scripts/build-app.sh
```

The first run also downloads and compiles the speech library (transcribe.cpp, pinned) into `Vendor/`. The app is `build/KeeperLive.app`. A build of your own never updates itself. To give one to others, use your own name and bundle id in `App/Info.plist`.

## Use

1. Open the app. The first time, it downloads the speech model (about 530 MB) into `~/Library/Application Support/KeeperLive/Models`.
2. Press Start and allow the microphone.
3. Put the call on the speakers, so the microphone hears everyone.

Finished sentences are saved as they come, as plain text with `[hh:mm:ss]` times. English only for now.

Each meeting is one file, in `~/Library/Application Support/KeeperLive/Meetings`. It holds the prep and other Actions, the slides, and the transcripts. The name at the top of the window opens the others; the pencil beside it names this one. New meeting (⌘N) puts it down and begins another. A meeting with nothing in it makes no file. You can also open one from Finder. While a call is being transcribed, meetings can't be switched or renamed.

## Your AI in the call

Once, choose **Set Up Claude** in the KeeperLive menu. It adds a skill and the connection to this app in `~/.claude/skills/keeperlive`, for the Code tab of the Claude app and for Claude Code. App updates keep it current, except for a file you have changed. The same menu item removes it. The skill's source is in `claude/keeperlive`.

To add only the connection, by hand:

```bash
claude mcp add-json -s user keeperlive '{"type":"stdio","command":"/Applications/KeeperLive.app/Contents/Helpers/keeperlive-mcp","args":[]}'
```

Then tell Claude in a new local session, in the Claude app or the terminal, with KeeperLive open: "Prep for this call in KeeperLive, then monitor it." Or ahead of time: "Prep my meetings for tomorrow in KeeperLive." It makes a file for each, and you open the one you need and press Start.

During the call:

- Press Pay attention (⌘K), and what you say goes to Claude without the keyword. While it is on, the words are written in purple.
- Select words in the transcript and press Mark for AI.
- Type in the note box.
- Or press Private to make it **Public** (⇧⌘K). Then anyone on the call can say "Kyle, add that as an action", you included.

KeeperLive opens in Private, where Claude follows the call but acts only on what you press or type. In Public, anyone who says Kyle can ask for anything your Claude can reach, including your prep, past meetings and email. Opening another meeting goes back to Private. In either mode, Claude is told to send, buy, change or delete something only after you say yes in a typed note.

A green dot beside a line means Claude has been given it. Claude replies in the feed, in a tinted box, and writes in Actions. Only you see either, and neither is in the saved transcript. Pause turns the microphone off for a while.

**Presentation** is a second window, to share on the call. It shows slides your AI writes, and nothing else. Ask for them while you prep, or on the call: "Kyle, put up the three options." In the main window you go back and forward (⌥⌘← and ⌥⌘→), pick a slide, show nothing, or Freeze (⇧⌘F), which keeps the same slide up while you or your AI work on others. Notes for the speaker show only in the main window. Slides can't run scripts or reach the web.

Slides use the Claude Slides format: HTML on a 1920 by 1080 canvas, with one CSS file for the look of the whole deck. Pictures and fonts are copied into the meeting's file, and photos lose their location data. Your AI can copy a deck to Claude Slides, to edit by hand or export, and bring one back.

When a call stops, it is also saved as JSON in the meeting's file (File, Export Transcript): start time, timed lines, and the summary your AI writes from what was said. Actions, notes and AI replies are never in it.

**Send to MeetKeeper** sends that call to [MeetKeeper](https://meetkeeper.app) after you've looked over the title and summary. The first time, you approve KeeperLive in your browser. It asks for permission to file and nothing more, and the sign-in is kept in your Keychain. Sending a call again updates it there. Nothing is sent unless you press the button.

While Claude follows, the transcript, your notes and Actions go to Anthropic.

The app runs a local MCP server at `http://127.0.0.1:47821/mcp` while it is open. Only this Mac can reach it, and only with the key in `~/Library/Application Support/KeeperLive/connection.json`, which only your user can read. Claude starts `keeperlive-mcp`, which passes its calls to the open app. Its main tool is `wait_for_updates`, which answers the moment something new is said or typed. The others reply, write Actions, slides and the summary, and make and read meetings.

## Test

```bash
swift test
```

To transcribe a recording without the microphone, and measure the delay:

```bash
swift run -c release keeperlive-transcribe recording.wav --realtime
```

`KeeperLive.app/Contents/MacOS/KeeperLive --audio-file recording.wav` plays a recording into the app itself.

Keep recordings and transcripts out of this repo.

## License

MIT, see [LICENSE](LICENSE). KeeperLive uses other people's work, under their own licenses: see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## Credits

The transcription is adapted from [Yogurt](https://github.com/FrigadeHQ/yogurt) by Frigade. The speech model is Cohere Transcribe 2 Nano, run by [transcribe.cpp](https://github.com/handy-computer/transcribe.cpp).
