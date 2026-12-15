# Support

## It can't connect

Open Hermsight and tap **Fix**. It names the problem, says what to do and reconnects by itself. The usual ones:

- **Tailscale is off on this iPhone.** Open Tailscale and switch it on. Both devices need the same Tailscale account.
- **Your computer isn't answering.** Wake it. A closed laptop is asleep.
- **Hermes isn't running.** On the computer, run `hermes gateway start`.

On the computer, `hermes hermsight check` says what works and what doesn't, and changes nothing.

## Hermes on a server, in Docker or in WSL

Without a screen, the code appears in the terminal, and links appear as text to open anywhere. In Docker, Tailscale belongs on the computer around the container: the [setup guide](https://github.com/{{repo}}/blob/main/docs/SETUP.md#other-places) has the steps. If Hermes runs in a terminal window, alerts stop when that window closes; `hermes gateway install` makes it start by itself.

## The code won't scan

Each code works once and lasts about two minutes. Run `hermes hermsight` again for a new one, or use *Copy the code* under it and *Paste code* in the app.

## Alerts don't arrive

In Hermsight, open Settings, Notifications, and send a test. If it doesn't arrive, check iOS Settings, Notifications, Hermsight, and any Focus you have on. Nothing is lost meanwhile: every result is also under Today.

## Remove everything

In the app: Settings, *Where your data goes*, *Erase everything on this iPhone*. On the computer: `hermes plugins remove hermsight-push`. To end every sign-in: `hermes dashboard password`.

## Report a problem

In the app: Settings, *Report a problem*. You see the whole report before you send it.

<!--if contact-->Write to [{{contact}}](mailto:{{contact}}). <!--end--><!--if repo-->Report a bug at [github.com/{{repo}}](https://github.com/{{repo}}/issues).<!--end--> Please leave out passwords, pairing codes and the contents of your chats.
