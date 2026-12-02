# App Review notes (full App Store submission)

Sources: Review Guidelines https://developer.apple.com/app-store/review/guidelines/ , especially 1.2 (user-generated content), 3.1.1 (in-app purchase), 4.2 (minimum functionality),
5.1.1(v) (account deletion), 2.1 (demo account), 5.6 (no hidden features; the rejection this round answers). Telegram API Terms https://core.telegram.org/api/terms .
Paste into App Store Connect > App Review Information > Notes. "Sign-in required" stays unchecked: like other phone-number messengers, the reviewer signs in with their own number (no demo account; a fixed code cannot be handed over).

Before pasting, check that each line is still true for the build you submit (a false statement in the notes is itself a 5.6 problem);
the Apple Watch lines apply only when the watch app is embedded (`tg testflight` embeds it).

```
Nanogram (org.klaipher.Nanogram) is an unofficial client for the Telegram messaging network, built from Telegram's open-source iOS code. It uses the public Telegram API with its own api_id (Telegram API Terms 2.1) and says it is unofficial in the description and on the first screen of the app. It is not made by or affiliated with Telegram. The name and icon are our own.

RESPONSE TO THE PREVIOUS REVIEW (5.6)
We removed every hidden entry point from this build. Nothing in the app is reached by hidden taps or long presses, special search words or launch arguments, and no feature is switched on remotely by us.
- Debug Settings is now an ordinary row at the bottom of Settings, directly below "Send Report": Settings > (scroll to the bottom) > Debug Settings. It holds diagnostic tools (send logs, crash logs, log options, database maintenance) and developer options, with a note to leave them at their defaults. Every option there is visible to every user.
- Send Report: Settings > Send Report. Diagnostics leave the device only when the user taps it and picks a chat or app.
- Nanogram's own options: Settings > Nanogram Features (including "Widgets, Live Activities, Shortcuts", which is off until the user turns it on).
- Bot widgets (interactive content some bots put inside their messages): a visible switch, Settings > Nanogram Features > Bot Widgets, off by default. When the user turns it on, each widget runs in a separate, sandboxed app extension process (WidgetRuntime, with Enhanced Security), never inside the app itself. While it is off, such messages show an "Unsupported message" label that says where to turn bot widgets on.
- The TON wallet is not available in this build.
- Nanogram has no servers or remote configuration of its own. Telegram's servers can temporarily switch individual features off for stability, as in the official Telegram app; they cannot switch on anything that is not visible in the app.
- Apple Watch app: accounts are managed with the visible "Accounts" button (on the chat list, and on the sign-in screens when more than one account exists); an account is removed by swiping its row.

LOGIN
No demo account is needed: sign in with any phone number, including your own. Nanogram is a client for the Telegram network, so Telegram sends the one-time code by SMS (or, if the number already has Telegram on another device, as a message there), and a new number creates a new Telegram account automatically. If the code does not arrive, the Telegram servers may be rate limiting; please wait a few minutes and request it again, or contact {{SUPPORT_EMAIL}}.

PURCHASES (3.1.1)
No in-app purchases and no subscriptions: nothing is sold in the app. Telegram's Premium and Stars purchase screens are removed or disabled in this build. Stars the user already owns can still be spent, for example on gifts, and gifts the user already has can still be viewed and used. A few Telegram screens about collectible usernames and gifts link to fragment.com, Telegram's own marketplace, which opens in the browser.

USER-GENERATED CONTENT (1.2)
Chats are private between users; public groups and channels exist. Adult media is hidden by default ("Show 18+ Content" is off). Controls: Report on any message, chat, channel, user and bot (long press or profile menu); Block user (profile menu); delete own messages; mute or leave groups; Telegram's moderators act on reports and ban abusive accounts server-side. Contact for abuse: {{SUPPORT_EMAIL}}.

ACCOUNT DELETION (5.1.1(v))
In the app: Settings > Privacy and Security > Delete My Account section > If Away For > Delete Account Now (Telegram's own deletion flow).

PRIVACY
No analytics, advertising or tracking SDKs of our own; Telegram's sponsored messages in public channels appear as the Telegram API terms require. Messages and push tokens go to Telegram. Diagnostic reports are created only when the user presses Send Report. Privacy policy: https://klaipher.github.io/nanogram-releases/privacy/

PERMISSIONS
Each permission is requested only when the user uses the matching feature; background location only while Live Location is shared.

```
