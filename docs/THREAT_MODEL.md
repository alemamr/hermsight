# Threat model

What is protected: conversations, files and commands on the person's computer; the ability to run commands there; and the fact of what they're doing.

| Threat | What stops it | What's left |
|---|---|---|
| Someone on the network | TLS; plain HTTP refused except to the local machine or a private address | Plain HTTP on a private address is readable on that network; Tailscale is the default for this reason |
| The relay operator, or someone who breaks in | Contents encrypted end to end; nothing stored or logged | Can see that an alert was sent, when, to which push token and from which IP address, while it passes; with the relay's keys, could send junk alerts to a phone whose token they know. There is no list of tokens to steal, and the keys can be replaced |
| Apple | Same encryption | Sees that a notification was delivered, as with every app |
| Someone who photographs the pairing code | Single use, two minutes, bound to a secret | Within two minutes, if they're faster than the owner. `hermes dashboard password` ends every sign-in |
| A malicious pairing link | Shows the computer's name and asks first; HTTPS only | The person could agree anyway |
| A web page opening the setup page on the computer | Loopback only, unguessable path, `Host` checked, no framing | None known |
| A prompt-injected agent writing a hostile board | Web links only; buttons show the exact message and ask; no HTML or scripts are run | Misleading text on a board |
| A hostile page Hermes made or saved | It runs in one web view that gets its files from the person's computer through the app, limited to the page's own folder, and to pictures. A page in a shared folder, such as Hermes's own, gets no data files. A content policy and a blocking list each stop every request to the internet, and WebRTC, which passes both, is removed before the page's code runs. What a page saves stays on the phone in a data store of its own, so one page can't read another's, and signing out erases it; the camera, microphone and motion are refused. Leaving for the browser, and putting words in a message, each need a tap on the app's own question | A page can show misleading text. If the person agrees to load libraries, a fixed list of nine public sites sees the phone's address and which file was asked for |
| A link in a reply that leads somewhere hostile | Nothing loads until the person taps. The button names the real site whatever its title says, addresses with a user name in them are never made into buttons, and the page opens in Apple's browser view, with the site's name on screen and no access to the app, its chats or its sign-in. Only a page on the computer the app is connected to fills the screen; it is held to that one address, gets nothing from the app, and needs a yes in the app before it can use the microphone | The person can still trust a bad site, as in any browser. The site sees the phone's address |
| Someone else watching or driving Hermes’s browser through the browser view | Pictures and touches are plugin calls on the app’s signed-in, encrypted connection to the person’s own Hermes, the same sign-in that can already run commands there. They never pass through the relay. A touch also needs a one-time key handed out when control is taken; it stops working when control is handed back or taken again. The browser’s DevTools port is reached only from the computer itself and is never opened to the network | Anything signed in to that Hermes can ask, as it can already chat and approve |
| Control left with a phone nobody is holding | Looking is all the view does until Take control. Control goes back at once when the app is put away, 45 seconds after the app stops asking, and after 3 minutes without a touch. The last two are enforced on the computer | Up to 3 minutes with the view open and the phone unattended and unlocked |
| The view showing more than Hermes’s own browser | The plugin finds the browser by the profile folder in Hermes’s own config and refuses outright when Hermes is set to use the person’s own Chrome profile. Tabs are named by title and site, never the whole address | Whatever Hermes’s own browser is signed in to is on show to the person whose browser it is |
| Pictures of pages left behind on the phone | One picture at a time, in memory only; dropped when the view closes and blanked before iOS takes its app-switcher picture | A screenshot the person takes themselves |
| Hermes and the person both driving the page | While the person has the browser, every Hermes browser tool is refused with fixed words that carry nothing from the page | Once handed back, Hermes reads the page as it reads any page |
| A stolen, unlocked phone | Optional Face ID with a full-screen cover; approvals need device authentication | An unlocked phone without Face ID on |
| A stolen, locked phone | iOS data protection; device-only Keychain; previews can be hidden | Data is readable after first unlock by someone who breaks iOS |
| An iCloud or Finder backup | Caches excluded, secrets device-only | Ordinary settings, and what pages saved, such as progress in a game |
| Two clients refreshing the sign-in at once | Single-flight; the share sheet gets a token it can't renew | None known |
| Spreadsheet formulas in an export | Neutralised | None known |
| Something on the same computer, as the same user | Files readable only by that user | It can already read Hermes itself |
| A supply-chain attack | No third-party packages in the app, plugin or relay | Xcode, Python, Node, and Hermes's own dependencies (the plugin uses Hermes's `cryptography`) |

**Out of scope:** a compromised iPhone or computer, Hermes's own security, and Tailscale's.

Found something? See [SECURITY.md](../SECURITY.md).
