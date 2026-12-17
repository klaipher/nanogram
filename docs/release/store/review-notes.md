# App Review notes (full App Store submission)

Sources: Review Guidelines https://developer.apple.com/app-store/review/guidelines/ , especially 1.2 (user-generated content), 3.1.1 (in-app purchase), 4.2 (minimum functionality),
5.1.1(v) (account deletion), 2.1 (demo account), 5.6 (no concealed features; the rejection this round answers). Telegram API Terms https://core.telegram.org/api/terms .
Paste into App Store Connect > App Review Information > Notes. "Sign-in required" stays unchecked: like other phone-number messengers, the reviewer signs in with their own number (no demo account; a fixed code cannot be handed over).

Write these notes from docs/release/store/reachable-features.md (one checked list; the reviewer cannot open repo files, so never point to one in the pasted text), and say only what is reachable, with its exact path; never say what is absent, off or removed. `python3 tools/dev/check_store_text.py` must pass. Before pasting, check that each line is still true for the build you submit (a false statement in the notes is itself a 5.6 problem);
the Apple Watch lines apply only when the watch app is embedded (`tg testflight` embeds it).

```
Nanogram (org.klaipher.Nanogram) is an unofficial client for the Telegram messaging network, built from Telegram's open-source iOS code. It uses the public Telegram API with its own api_id (Telegram API Terms 2.1) and says it is unofficial in the description and on the first screen of the app. It is not made by or affiliated with Telegram. The name and icon are our own.

WHAT IS IN THE APP, AND WHERE (App Review 5.6)
Everything below is reachable from the normal screens. No feature needs a secret gesture, a special search word or a launch argument; a long press opens the standard context menus, as in Telegram.
- Debug Settings is an ordinary row at the bottom of Settings, directly below "Send Report": Settings > (scroll to the bottom) > Debug Settings. It holds diagnostic tools (send logs, crash logs, log options, database maintenance) and developer options, with a note to leave them at their defaults. Every option there is visible to every user.
- Send Report: Settings > Send Report. Diagnostics leave the device only when the user taps it and picks a chat or app.
- Nanogram's own options: Settings > Nanogram Features (search operators, links, on-device translation, voice enhancement, News, the Transcribe on Server button, Widgets, Bot Widgets, Video Call Codec).
- On-device translation works where Telegram offers translation for a chat (for Telegram Premium accounts, and in channels that have automatic translation): the translated text is made on the device. Settings > Nanogram Features > Translation chooses it.
- Video Call Codec: Settings > Nanogram Features > Video Call Codec. "Auto" (the default) works as Telegram does; "Save Battery" makes video calls send with the phone's hardware codec.
- News: the News tab is in the tab bar for every account. Settings > Nanogram Features > News turns the whole News part off and on.
- Voice transcription: Settings > Data and Storage > Transcription (the "Voice Message Transcription" section). The row is shown on devices that can run the on-device speech models while Telegram offers them.
- Home Screen widgets: Settings > Nanogram Features > "Widgets, Live Activities, Shortcuts" is the switch for the chats widget (Home Screen and Lock Screen), the Saved Messages control, Live Activities and the Shortcuts actions. After it is on, add the Nanogram widget from the Home Screen widget gallery.
- Bot widgets (interactive content some bots put inside their messages), on iPhone and iPad with iOS 26 or later: Settings > Nanogram Features > Bot Widgets. The switch starts in the off position. When the user switches it on, each widget runs in a separate, sandboxed app extension process (WidgetRuntime, with Enhanced Security), never inside the app itself. Before the user switches it on, such a message shows the note "Bot widgets are off. Turn them on in Settings > Nanogram Features." in place of the widget. Telegram's servers decide whether bots may send widgets; at the time of this submission they refuse them (a bot's sendWidget call fails with INPUT_MEDIA_WIDGET_NOT_ALLOWED), so a reviewer will not meet a bot widget.
- Apple Watch app: accounts are managed with the visible "Accounts" button (on the chat list, and on the sign-in screens when more than one account exists); an account is removed by swiping its row. One-tap sign-in: the watch's sign-in screen asks the paired iPhone, and the iPhone shows "Sign in Apple Watch?"; tapping Sign In signs the watch in (it works while the watch app is open on its QR sign-in screen).

TELEGRAM'S SERVER CONFIGURATION
Nanogram has no servers or remote configuration of its own. Telegram's servers send the app a configuration, as they do to the official Telegram app. The App Store build ignores the keys in it that would enable purchases or the TON wallet. Some Telegram features appear according to that configuration, exactly as in the official app: sponsored messages in public channels (which Telegram's API terms require clients to show), the Voice Message Transcription row in Data and Storage on devices that can run the on-device models, translation (above), and bot widgets, which Telegram's servers can switch off; a bot widget message then shows "Nanogram can't show this bot widget". Telegram may also show tips above the chat list, as in the official app.

LOGIN
No demo account is needed: sign in with any phone number, including your own. Nanogram is a client for the Telegram network, so Telegram sends the one-time code by SMS (or, if the number already has Telegram on another device, as a message there), and a new number creates a new Telegram account automatically. If the code does not arrive, the Telegram servers may be rate limiting; please wait a few minutes and request it again, or contact {{SUPPORT_EMAIL}}.

PURCHASES (3.1.1)
No in-app purchases and no subscriptions: nothing is sold in the app. The app has no Premium or Stars purchase screens. Stars the user already owns can still be spent, for example on gifts, and gifts the user already has can still be viewed and used. A few Telegram screens about collectible usernames and gifts link to fragment.com, Telegram's own marketplace, which opens in the browser.

USER-GENERATED CONTENT (1.2)
Chats are private between users; public groups and channels exist. Adult media is covered by a blur until the user chooses to reveal it. Controls: Report on any message, chat, channel, user and bot (long press or profile menu); Block user (profile menu); delete own messages; mute or leave groups; Telegram's moderators act on reports and ban abusive accounts server-side. Contact for abuse: {{SUPPORT_EMAIL}}.

ACCOUNT DELETION (5.1.1(v))
In the app: Settings > Privacy and Security > Delete My Account section > If Away For > Delete Account Now (Telegram's own deletion flow).

PRIVACY
No analytics, advertising or tracking SDKs of our own; Telegram's sponsored messages in public channels appear as the Telegram API terms require. Messages and push tokens go to Telegram. Diagnostic reports are created only when the user presses Send Report. Privacy policy: https://klaipher.github.io/nanogram-releases/privacy/

PERMISSIONS
Each permission is requested only when the user uses the matching feature; background location only while Live Location is shared.

```
