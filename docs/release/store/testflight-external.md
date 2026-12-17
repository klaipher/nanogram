# TestFlight external testing

Sources: https://developer.apple.com/help/app-store-connect/test-a-beta-version/provide-test-information ; Review Guidelines 2.1 (demo account) https://developer.apple.com/app-store/review/guidelines/#performance .
API: `betaAppLocalizations` (description, feedbackEmail, marketingUrl, privacyPolicyUrl, tvOsPrivacyPolicy), `betaAppReviewDetails` (contactFirstName, contactLastName, contactPhone, contactEmail, demoAccountName, demoAccountPassword, demoAccountRequired, notes), `betaBuildLocalizations.whatsNew`.

## Beta app description

```
Nanogram is an unofficial client for the Telegram network, built on the open Telegram API. It is not made or endorsed by Telegram. Test messaging, calls, voice transcription and translation on device, Home Screen widgets and the Apple Watch app. Please report problems with Settings > Send Report.
```

## Feedback email

{{SUPPORT_EMAIL}}

## URLs

Marketing https://klaipher.github.io/nanogram-releases/ ; Privacy https://klaipher.github.io/nanogram-releases/privacy/

## Default What to Test (per build: replace with the changelog written for that upload)

Rule for every build's What to Test: list only what changed in this build and is reachable in it, one line each with its path (for example "Settings > Nanogram Features > Bot Widgets: ..."). Never mention what is absent, off or removed ("turned off", "hidden", "disabled in this build", "not available in this build"): a tester or reviewer reads that as a feature that exists and is concealed (App Review 5.6). `tools/dev/check_store_text.py` rejects those words (`tg testflight` runs it on the What to Test file). <!-- 5.6-rule-quote -->

```
Sign in with your Telegram account, send and receive messages, make a call, and try the on-device options in Settings > Nanogram Features. If something is wrong, use Settings > Send Report.
```

## Beta review notes (betaAppReviewDetails.notes)

```
Nanogram is an unofficial Telegram client using our own Telegram api_id, under the Telegram API Terms. Sign in with any phone number, including your own: Telegram sends the login code by SMS (or to another Telegram session of that number), and a new number creates a new Telegram account. No demo account is needed. The app sells nothing. Telegram's servers send a configuration like the official app; the build ignores keys that would enable purchases or the TON wallet, and some Telegram features (sponsored messages in public channels) appear according to that configuration, as in the official app. Where to find things: Debug Settings is the last row of Settings (Settings > scroll to the bottom > Debug Settings). Home Screen widgets: Settings > Nanogram Features > "Widgets, Live Activities, Shortcuts", then add the Nanogram widget from the Home Screen widget gallery. Bot Widgets (iPhone and iPad with iOS 26 or later): Settings > Nanogram Features > Bot Widgets; before it is switched on, a bot widget message shows "Bot widgets are off. Turn them on in Settings > Nanogram Features.". Telegram's servers decide whether bots can send widgets; while they do not, there is no widget to try. Video Call Codec: Settings > Nanogram Features > Video Call Codec. News: the News tab, for every account; Settings > Nanogram Features > News turns the whole News part off and on. Voice transcription (on supported devices): Settings > Data and Storage > Transcription. Apple Watch one-tap sign-in: the watch's sign-in screen asks the paired iPhone, which shows "Sign in Apple Watch?"; tap Sign In there. Send Report: Settings > Send Report. No account needs to be created. Account deletion: Settings > Privacy and Security > Delete My Account section > If Away For > Delete Account Now. Report and block exist in every chat and profile menu.
```

## Sign-in for review (owner decision 2026-12-16)

- demoAccountRequired: false (the reviewer signs in with their own number, as review-notes.md says)
- Contact: first name, last name, phone, email of the owner (betaAppReviewDetails contact fields).
