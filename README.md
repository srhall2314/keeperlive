# KeeperLive

KeeperLive is a local MCP bridge that lets your agent participate in your meetings. Your agent reads the call as it happens, answers you privately, writes down the actions, looks things up, and puts slides on a window you share. It is a free, open source Mac app, and you bring the agent you already use.

**[Download it](https://meetkeeper.app/download/keeperlive)**, signed and notarized, for macOS 14.4 or later on Apple silicon. It updates itself. Or [build it yourself](#build).

[<img src="docs/images/video.jpg" width="720" alt="Watch the KeeperLive intro video on YouTube">](https://youtu.be/ru4K7GMtqDY)

*Watch the intro on YouTube (73 seconds). The call in it is made up.*

<img src="docs/images/window.png" width="480" alt="The KeeperLive window: the live transcript with the agent's reply in it, beside Actions">

*Your window, in a sample call. Someone asked, "Kyle, show the three launch options."*

<img src="docs/images/presentation.png" width="720" alt="The presentation window with a slide of three launch options">

*The window you share, a moment later.*

- **Bring your own agent.** It connects over a local [MCP](https://modelcontextprotocol.io) server. See [which agents work](#connect-your-agent).
- **Kyle is the keyword.** It's what we call the AI when it's in the room with you. In Public mode, anyone on the call can say "Kyle, add that as an action." KeeperLive opens in Private, where only you can ask.
- **The speech model runs on your Mac.** Audio never leaves it, and none is saved. The transcript text goes to your agent, and so to the company that runs it, unless the agent uses a model on your Mac.
- **No bot joins the call.** It listens through the microphone.

Before you try it:

- Take the call on speakers. With headphones, it hears only you.
- It writes one transcript and doesn't tell voices apart.
- The first time, it downloads a speech model of about 530 MB.
- English only for now.
- Tell the people on a call that it is being transcribed, and get their consent where the law asks for it.

## Use

1. Open the app. The first time, it downloads the speech model (about 530 MB) into `~/Library/Application Support/KeeperLive/Models`.
2. Press Start and allow the microphone.
3. Put the call on the speakers, so the microphone hears everyone.

Finished sentences are saved as they come, as plain text with `[hh:mm:ss]` times. English only for now.

Each meeting is one file, in `~/Library/Application Support/KeeperLive/Meetings`. It holds the prep and other Actions, the slides, and the transcripts. The name at the top of the window opens the others; the pencil beside it names this one. New meeting (⌘N) puts it down and begins another. A meeting with nothing in it makes no file. You can also open one from Finder. While a call is being transcribed, meetings can't be switched or renamed.

### When a call starts

While KeeperLive is open, it notices when Zoom, Teams, Webex, Slack, FaceTime or a browser starts using the microphone, and asks in a small window whether to listen. It never starts by itself. When that app has let go of the microphone and it has been quiet for a while, it asks whether to stop. A browser may use the microphone for something else, so there it asks if you're on a call.

It sees only which app is using the microphone, which macOS tells any app. It doesn't read window titles, tabs or your calendar. To turn it off, or for some apps only, open Settings (⌘,).

## Connect your agent

KeeperLive runs a local MCP server while it is open, so any agent that can start one on your Mac can connect. It needs to be an agent app on this Mac, not a website or a phone app. Put KeeperLive in your Applications folder first.

| Agent | Tested | Setup |
| --- | --- | --- |
| Claude: the Code tab of the Claude app, or Claude Code | Yes | One menu item |
| OpenCode | Yes | A few lines in its config file |
| Antigravity | It connects. Not yet tested on a call | A few lines in its config file |
| Codex: the ChatGPT desktop app, CLI or IDE extension | Not yet | In its settings |

Tried another one? [Open an issue](https://github.com/srhall2314/keeperlive/issues) and say how it went.

### Claude

Choose **Set Up Claude** in the KeeperLive menu. It adds the connection and a skill for prepping calls, in `~/.claude/skills/keeperlive`. App updates keep it current, except for a file you have changed. The same menu item removes it. The skill's source is in [claude/keeperlive](claude/keeperlive).

To add only the connection, by hand:

```bash
claude mcp add-json -s user keeperlive '{"type":"stdio","command":"/Applications/KeeperLive.app/Contents/Helpers/keeperlive-mcp","args":[]}'
```

Other agents don't get the skill. They get the rules for a call from KeeperLive itself.

### OpenCode

Add this to `~/.config/opencode/opencode.json`. This is the format for OpenCode 2:

```json
{
  "mcp": {
    "servers": {
      "keeperlive": {
        "type": "local",
        "command": ["/Applications/KeeperLive.app/Contents/Helpers/keeperlive-mcp"]
      }
    }
  }
}
```

### Antigravity

Add this to `~/.gemini/config/mcp_config.json`. In Antigravity IDE, you can open that file from **…** > **MCP Servers** > **Manage MCP Servers** > **View raw config**.

```json
{
  "mcpServers": {
    "keeperlive": {
      "command": "/Applications/KeeperLive.app/Contents/Helpers/keeperlive-mcp",
      "args": []
    }
  }
}
```

### Codex

In the ChatGPT desktop app, open **Settings** > **MCP servers** > **Add server**. Name it `keeperlive`, choose **STDIO**, and give this command:

```text
/Applications/KeeperLive.app/Contents/Helpers/keeperlive-mcp
```

### Start

With KeeperLive open, tell your agent in a new session: "Prep for this call in KeeperLive, then follow it." Or ahead of time: "Prep my meetings for tomorrow in KeeperLive." It makes a file for each, and you open the one you need and press Start.

## On the call

- Press Pay attention (⌘K), and what you say goes to your agent without the keyword. While it is on, the words are written in purple.
- Select words in the transcript and press Mark for AI.
- Type in the note box.
- Or press Private to make it **Public** (⇧⌘K). Then anyone on the call can say "Kyle, add that as an action", you included.

KeeperLive opens in Private, where your agent follows the call but is told to act only on what you press or type. In Public, anyone who says Kyle can ask for anything your agent can reach, including your prep, past meetings and email. Opening another meeting goes back to Private. In either mode, your agent is told to send, buy, change or delete something only after you say yes in a typed note.

A green dot beside a line means your agent has been given it. It replies in the feed, in a tinted box, and writes in Actions. Only you see either, and neither is in the saved transcript. Pause turns the microphone off for a while.

**Presentation** is a second window, to share on the call. It shows slides your AI writes, and nothing else. Ask for them while you prep, or on the call: "Kyle, put up the three options." In the main window you go back and forward (⌥⌘← and ⌥⌘→), pick a slide, show nothing, or Freeze (⇧⌘F), which keeps the same slide up while you or your AI work on others. Notes for the speaker show only in the main window. Slides can't run scripts or reach the web.

Slides use the Claude Slides format: HTML on a 1920 by 1080 canvas, with one CSS file for the look of the whole deck. Pictures and fonts are copied into the meeting's file, and photos lose their location data. Your AI can copy a deck to Claude Slides, to edit by hand or export, and bring one back.

When a call stops, it is also saved as JSON in the meeting's file (File, Export Transcript): start time, timed lines, and the summary your AI writes from what was said. Actions, notes and AI replies are never in it.

**Send to MeetKeeper** sends that call to [MeetKeeper](https://meetkeeper.app) after you've looked over the title and summary. The first time, you approve KeeperLive in your browser. It asks for permission to file and nothing more, and the sign-in is kept in your Keychain. Sending a call again updates it there. Nothing is sent unless you press the button.

The app runs a local MCP server at `http://127.0.0.1:47821/mcp` while it is open. Only this Mac can reach it, and only with the key in `~/Library/Application Support/KeeperLive/connection.json`, which only your user can read. Your agent starts `keeperlive-mcp`, which passes its calls to the open app. Its main tool is `wait_for_updates`, which answers the moment something new is said or typed. The others reply, write Actions, slides and the summary, and make and read meetings.

## Build

Needs a Mac with Apple silicon, macOS 14.4 or later, and Xcode.

```bash
scripts/build-app.sh
```

The first run also downloads and compiles the speech library (transcribe.cpp, pinned) into `Vendor/`. The app is `build/KeeperLive.app`. A build of your own never updates itself. To give one to others, use your own name and bundle id in `App/Info.plist`.

## Test

```bash
swift test
```

To transcribe a recording without the microphone, and measure the delay:

```bash
swift run -c release keeperlive-transcribe recording.wav --realtime
```

`KeeperLive.app/Contents/MacOS/KeeperLive --audio-file recording.wav` plays a recording into the app itself. Add `--accept-offers` to have it say yes to each offer to listen or stop.

`KEEPERLIVE_TEST_COPY=1 scripts/build-app.sh "build/KeeperLive Test.app"` builds a copy to run beside the real one, with its own meetings, settings and port.

Keep recordings and transcripts out of this repo.

## License

MIT, see [LICENSE](LICENSE). KeeperLive uses other people's work, under their own licenses: see [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).

## Credits

The transcription and call detection are adapted from [Yogurt](https://github.com/FrigadeHQ/yogurt) by Frigade. The speech model is Cohere Transcribe 2 Nano, run by [transcribe.cpp](https://github.com/handy-computer/transcribe.cpp).

If KeeperLive is useful to you, please [star it on GitHub](https://github.com/srhall2314/keeperlive). It helps other people find it.
