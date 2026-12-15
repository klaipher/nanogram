# Reachable features (the one checked list)

The App Review notes, the TestFlight beta description and notes, the listing and every build's What to Test are written
from this list and say nothing else. Each line is a feature a reviewer can reach, with its exact path. A line is added
only when the submitted build has the feature on screen; a feature the build does not have is left out of every text
(the checker `python3 tools/dev/check_store_text.py` rejects the words it lists). <!-- 5.6-rule-quote -->

| Feature | Path | Notes |
|---|---|---|
| Sign in, messages, calls, groups, channels, bots, secret chats | Sign-in screen, chat list | Phone number and Telegram login code |
| Nanogram options | Settings > Nanogram Features | Search operators, links, on-device translation, calls, voice enhancement, News |
| News | News tab in the tab bar, every account | Visible to every account. Settings > Nanogram Features > News turns the whole News part off and on |
| Voice transcription | Settings > Data and Storage > Transcription > Voice Message Transcription | On by default; on-device |
| Home Screen widgets, Lock Screen widgets, Live Activities, Shortcuts | Settings > Nanogram Features > "Widgets, Live Activities, Shortcuts", then the Home Screen widget gallery | The switch starts in the off position |
| Bot widgets | Settings > Nanogram Features > Bot Widgets, on iPhone and iPad with iOS 26 or later | Runs in the WidgetRuntime extension; the row is on screen only on iOS 26 or later on iPhone or iPad (not an iPhone app on a Mac, not visionOS) in a build that embeds the extension (`tg testflight` always does and stops otherwise). Before the user switches it on, a bot widget message shows "Bot widgets are off. Turn them on in Settings > Nanogram Features." On other devices the message shows "Bot widgets need iOS 26 or later on iPhone or iPad." |
| Send Report | Settings > Send Report | Diagnostics leave the phone only on that tap |
| Debug Settings | Settings > (bottom) > Debug Settings | Diagnostics and developer options, footer says to leave the defaults |
| Account deletion | Settings > Privacy and Security > Delete My Account section > If Away For > Delete Account Now | |
| Report and block | Chat or profile menu | |
| Apple Watch app | Watch: chats, voice messages, unread widget, "Accounts" button | Only when the watch app is embedded |
| Watch one-tap sign-in from iPhone | Watch sign-in screen shows a prompt on the paired iPhone; tap Allow there | Only when the watch app is embedded and the iPhone has a signed-in account |
| Sponsored messages in public channels | Public channels, only when Telegram's configuration enables them | Follow Telegram's server configuration exactly as in the official app; state them in the server-configuration paragraph, not as a flat path |

Server configuration (state it in the notes): Telegram's servers send the app a configuration like the official app. The
store build ignores keys that would enable purchases or the TON wallet. Some Telegram features (sponsored messages) appear according to the
configuration, as in the official app. The News tab does not depend on it.
