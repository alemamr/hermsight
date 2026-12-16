# Changelog

## Unreleased (1.0)

- Chat that catches up after a dropped connection, with approvals from the Lock Screen
- Live view of each step, plan and helper; guide, ask aside or stop
- Boards that Hermes keeps up to date, with alerts, history, goals and export
- Automations, playbooks, loose ends and a daily brief
- Manage Hermes: commands, skills, plugins, channels, memory, models, updates
- End-to-end encrypted alerts and pairing by QR code
- Widgets, Live Activity, Siri and Shortcuts, share sheet, iPad layout
- Free, with no purchases and no ads
- Code in replies is coloured, and PDFs, spreadsheets and other files Hermes hands over open on the phone
- Renamed from Handheld to Hermsight. The plugin is `hermsight-push`, the command is `hermes hermsight`, and what an earlier install kept in `~/.hermes/handheld` moves to `~/.hermes/hermsight` by itself
- Channels are set up a step at a time, with what to do on the other service first and one thing to paste per step. Telegram can make its bot for you
- Twenty-six apps connect with one tap, each checked to answer where it is listed. The phone hands the address to Hermes and never opens it
- Twelve ready-made automations that stay silent when there is nothing to say, sixteen starter playbooks and eight personalities to start from
- Skills and plugins are listed by how much Hermes uses them, with readable names and descriptions
- Memory notes can be deleted with Edit, and the usage screen shows what Hermes did with its time
- Instant alerts come first in the notification settings; ntfy moved under Advanced
- Reading aloud can be paused, carried on and stopped, shows the paragraph it has reached, and moves to any paragraph you tap. Hermes's voice starts sooner because it is fetched a paragraph at a time
- Talk to Hermes: a spoken conversation that sends what you say when you pause and reads the answer back
- Automations alert the phone whenever a run has something to say or fails, whether a script or the agent ran it. Each automation has its own switch
- The permission setting follows a change made in another Hermes app straight away
- Tables with up to three columns fit the screen and wrap; wider ones scroll sideways
- An alert sent in the moment before the phone has said how to reach it now waits for it. Before, it was dropped without a trace
- Opening the app no longer empties Notification Center. An alert leaves when its chat is opened or it is marked read
- The computer notes what became of each alert, without any of its words. `hermes hermsight check` shows the last one
- Reading aloud carries on with the phone locked or another app in front. It can be paused, carried on and moved a paragraph from the Lock Screen and from headphones. Music now pauses for it and comes back afterwards
- Stop asks before it ends what Hermes is doing. Settings can make it need a touch and hold, or act at once as before
- Reading speed from 0.75× to 2×, on the Voice screen and on the bar that shows while a reply is read
- The Voice screen lists the voices on the iPhone and the voices set up in Hermes, and switches between them. A voice added to Hermes under `tts.providers` appears there
- With a voice from Hermes, a reading starts with its first sentence alone, so a slow voice is heard sooner
- A chat that was left showing the empty space below its last message goes back to that message by itself. It could happen after sending, until the list was touched
- Pictures and files can be pasted into the message box with the same Paste you use for words: touch and hold the box, the keyboard's paste, or ⌘V. iOS never asks to allow it, because the app doesn't read the clipboard by itself
- Two chats working at once each have their own card on the Lock Screen. Before, one card switched between them with every step
- What a scheduled job reported opens in full: tap its alert or its row under results, then read, copy or share it. Before, only the first lines could be seen. A job that reported to a chat app can report to the iPhone instead
- Plugin 1.9.0: keeps the whole text of each scheduled result for two weeks, for the app to open
