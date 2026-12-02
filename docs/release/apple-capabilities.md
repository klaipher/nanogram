# Nanogram: Apple capabilities checklist

App: **org.klaipher.Nanogram** · Team **YGTMYL879P** · App Store Connect Apple ID **6829268176** · distributed through TestFlight, not on the App Store yet.
Targets that ship in the app (`Telegram/BUILD`): main app, `.Share`, `.NotificationContent`, `.NotificationService`, `.SiriIntents`, `.Widget`, `.BroadcastUpload` (plus `.watchkitapp` when the watch app is embedded, and `.WidgetRuntime` when `WidgetRuntime.mobileprovision` is in the provisioning folder: see "WidgetRuntime extension" below).
Checked 2026-11-02 against official Telegram's entitlements in `Telegram/BUILD` (the `TelegramEntitlements` `plist_fragment` lists what the main app is signed with). Every extension has explicit entitlements built by `extension_entitlements` in `Telegram/entitlements.bzl` (the `*Entitlements` `plist_fragment` next to each `ios_extension`), so no extension signs with whatever its profile happens to carry. **The reverse rule:** a key added to an extension's `extras` must also be in that extension's provisioning profile (its own App ID, e.g. `org.klaipher.Nanogram.NotificationService`), or the signed extension fails to install or upload; the same goes for the main app.

**Portal path used below.** "Portal > Nanogram" means: developer.apple.com > Account > **Certificates, Identifiers & Profiles** > **Identifiers** > `org.klaipher.Nanogram` > **Capabilities** tab (Apple's steps word it as "click **Edit**") > tick the box > **Save** > **Confirm** if a warning dialog appears.
Apple's steps: https://developer.apple.com/help/account/identifiers/enable-app-capabilities

**Every time you change a capability, the old provisioning profiles stop working.** Apple: "Provisioning profiles that contain a modified App ID become invalid. You'll need to regenerate the provisioning profiles that use that App ID." (same link). After any change, regenerate the App Store / ad hoc profiles and put them in your signing profiles folder before you run `tg testflight` or `tg device`.

## Summary

| # | Item | Status | Action | Where |
|---|------|--------|--------|-------|
| 1 | Communication Notifications | ✅ Done | Nothing | Portal > Nanogram > Communication Notifications |
| 2 | Notification filtering | ✅ Granted 2026-11-30 (`.NotificationService` App ID only) | Portal tick on `org.klaipher.Nanogram.NotificationService` + regenerated extension profiles; repo done | Portal > `org.klaipher.Nanogram.NotificationService` > Notification Filtering |
| T | Time Sensitive Notifications | ✅ Done 2026-11-14 | Nothing: both App IDs have the capability (checked through the App Store Connect API) and `Telegram/BUILD` grants the entitlement to the app and `.NotificationService` | Portal > Nanogram > Time Sensitive Notifications |
| M | Increased Memory Limit | Owner declined | None; do not add `com.apple.developer.kernel.increased-memory-limit` | Portal > Nanogram > Increased Memory Limit |
| 3 | Siri | ❌ Off | **Do now** (5 min) | Portal > Nanogram > **Siri** + `enable_siri: true` |
| 4 | CarPlay (Communication) | ❌ Off | Later (after Siri) | developer.apple.com/contact/carplay/ (redirects to /contact/request/carplay/) |
| 5 | iCloud | ❌ Off | Skip for now | Portal > Nanogram > **iCloud** + container |
| 6 | Unrestricted VoIP pushes | ❌ Off | Skip | No form exists |
| 7 | Associated domains (t.me links) | ❌ Off | Impossible | Controlled by Telegram's t.me server |
| 8 | Apple Pay merchant IDs | ❌ Off | Impossible | Belong to Telegram's team |
| 9 | Sign in with Apple | ❌ Off | Skip | Portal > Nanogram > Sign in with Apple |
| 10 | Background GPU Access | ❌ Off | Skip | Xcode/portal capability "Background GPU Access" |
| W | WidgetRuntime extension (bot widgets) | ❌ No App ID / profile yet | **Owner:** register `org.klaipher.Nanogram.WidgetRuntime` with Enhanced Security (portal only), then `device_signing.py profiles` and `appstore-signing` | Portal > Identifiers > + > App IDs > App > `org.klaipher.Nanogram.WidgetRuntime` > Enhanced Security |
| C1 | `appstore_id` | 686449807 (Telegram's) | Change at App Store release | `~/.config/telegram-ios/device-configuration.json` |
| C2 | `is_appstore_build` | false | Set true for a public build | same file |

## Already done

- **#1 Communication Notifications**, done 2026-11-02. The portal capability is ticked, and `Telegram/BUILD` grants `com.apple.developer.usernotifications.communication` to `org.klaipher.Nanogram` (`communication_notifications_bundle_ids`).

## Ready, switched on later

- **T Time Sensitive Notifications** (`com.apple.developer.usernotifications.time-sensitive`). The ringing call notification (system integration off, or a CallKit refusal) is Time Sensitive (`IncomingCallPushPresentation.applyDelivery`). Self-service, no Apple review. After the portal tick on **both** `org.klaipher.Nanogram` and `org.klaipher.Nanogram.NotificationService` and regenerated profiles, add the key to the main app (`TelegramEntitlements`) and to the NotificationService extension (`extras` of `NotificationServiceEntitlements`), and to the `tools/dev/device_signing.py` generated project. Signing fails if either profile lacks it. Time Sensitive lets a notification through a Focus the user allows it in and the scheduled summary; it does not bypass the silent switch (only Critical Alerts do).
- **M Increased Memory Limit** (`com.apple.developer.kernel.increased-memory-limit`). Owner declined on 2026-11-13: the key is not added anywhere.

## Waiting on Apple

- (Optional, later) **#4 CarPlay messaging**, once you request it.

---

## Details

### 1. Communication Notifications (`com.apple.developer.usernotifications.communication`) ✅
- **Gives the user:** notifications that show the sender's avatar, like iMessage does (the NotificationService extension's `INSendMessageIntent` only works with this entitlement).
- **Status:** done. **Type:** self-service. Apple lists it as a standard iOS capability: https://developer.apple.com/help/account/reference/supported-capabilities-ios
- **Where:** Portal > Nanogram > **Communication Notifications**.
- **Note:** the App Store Connect API **cannot** set it, because its `CapabilityType` list has no communication-notifications value (https://developer.apple.com/documentation/appstoreconnectapi/capabilitytype). It has to be done in the portal, and that is how it was done. The API **can** set `SIRIKIT`, `ICLOUD` and `APPLE_ID_AUTH` (same page).
- **Verify:** `codesign -d --entitlements :- Payload/Nanogram.app` on the exported IPA shows the key.

### 2. Notification filtering (`com.apple.developer.usernotifications.filtering`) ✅
- **Gives the user:** the notification extension can silently drop a push (service pushes such as a chat read on another device, deleted messages, read reactions and stories; a call CallKit took), and it can hand an incoming call to CallKit (`CXProvider.reportNewIncomingVoIPPushPayload`, which needs this entitlement), so a call to a closed app rings full screen. Apple: "allows a notification service extension to receive remote notifications without displaying the notification to the user" (https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.usernotifications.filtering).
- **Status:** granted 2026-11-30 for **`org.klaipher.Nanogram.NotificationService` only** (Apple's email: "Associated app IDs: org.klaipher.Nanogram.NotificationService"). Do not add it to the main App ID: the main app never filters (its VoIP pushes go to CallKit through PushKit, which needs no such key).
- **Owner steps:** Portal > Identifiers > `org.klaipher.Nanogram.NotificationService` > **Capabilities** > enable the newly granted capability (Notification/NSE Filtering) > Save; then regenerate the extension's profiles: `python3 tools/dev/device_signing.py profiles` (development) and `python3 tools/dev/device_signing.py appstore-signing` (the App Store profiles TestFlight exports sign with). Signing or the export fails until both carry the key; `tg testflight` checks both before building.
- **Repo (done):** `Telegram/BUILD` signs the extension with it (`notification_service_filtering_bundle_ids`, `NotificationServiceEntitlements` extras); the main app keeps upstream's official-only `notification_filtering_fragment`. `tools/dev/device_signing.py` asks for it on the extension's development profile. Pinned by `tools/dev/tests/test_platform_hardening.py` (`NotificationFilteringTests`) and `test_device_signing.py`. The extension has no switch: like upstream it always reports calls to CallKit when system integration is on and returns empty content to silence a push.
- **Incoming calls.** System integration on: CallKit, as upstream (the app CallKit launches acknowledges and ends the call). System integration off, or a CallKit refusal that is not CallKit's own answer (`ringsAfterCallKitError`: unknown error, unentitled build; block list and Do Not Disturb stand): the call rings as the extension's notification (ringtone, Time Sensitive, Answer/Decline, caller hidden while locked) and is acknowledged so the caller sees Ringing; for the ringtone's 30 s the extension asks the server whether the call still rings and takes the ring down when it does not (a decline or answer on another device sends no push), and a missed-call push, the call's service message, the app or the 90 s sweep take it down too. Diagnostics: `nse call <id> ...` lines in the critical log (`nse-critlog-*`).
- **Verify:** `codesign -d --entitlements :- Payload/Nanogram.app/PlugIns/NotificationService*.appex` shows the key and `Payload/Nanogram.app` does not. `security cms -D -i <profile>.mobileprovision` shows it in the extension profile (https://developer.apple.com/help/account/reference/provisioning-with-managed-capabilities). On a device: no banner for a chat read on another device; a call to the closed app rings full screen.

### 3. Siri (`com.apple.developer.siri`) — do now
- **Gives the user:** "Hey Siri, send a message to Anna on Nanogram", Siri reading messages aloud, and Siri contact suggestions. It is also **required before CarPlay** (#4).
- **Status:** off (`enable_siri: false`). **Type:** self-service. "Siri" is listed as a standard iOS capability (https://developer.apple.com/help/account/reference/supported-capabilities-ios). Apple: "The App Store requires the presence of this entitlement for iOS or watchOS apps containing Intents app extensions that handle any Siri requests other than shortcut requests" (https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.siri). Nanogram already ships the `.SiriIntents` extension.
- **Where:** Portal > Nanogram > **Siri**. Or use the App Store Connect API: `POST /v1/bundleIdCapabilities` with `capabilityType: SIRIKIT` (https://developer.apple.com/documentation/appstoreconnectapi/post-v1-bundleidcapabilities).
- **Then:** in `~/.config/telegram-ios/device-configuration.json`, set `"enable_siri": true`. This turns on `siri_fragment` in `Telegram/BUILD` and also compiles `APP_CONFIG_IS_SIRI_ENABLED=true` (`submodules/BuildConfig/BUILD`). Use a JSON boolean `true`, not the string `"true"`. Regenerate the main-app profile. `NSSiriUsageDescription` is already in the Info.plist (`Telegram/BUILD`).
- **Verify:** the IPA entitlements show `com.apple.developer.siri`. `GET /v1/bundleIds/{id}/bundleIdCapabilities` lists `SIRIKIT` (https://developer.apple.com/documentation/appstoreconnectapi/get-v1-bundleids-_id_-bundleidcapabilities). On the iPhone, the app's Settings page shows a Siri section (exact menu names vary by iOS version; unverified).
- **Recommendation:** **do now.** It's cheap, the extension already exists, and CarPlay depends on it.

### 4. CarPlay (`com.apple.developer.carplay-messaging` in official Telegram; `com.apple.developer.carplay-communication` is the current key) — later
- **Gives the user:** Nanogram messages read aloud and replied to by voice in the car (CarPlay).
- **Status:** off. **Type:** needs Apple's approval. Apple: "you must request the appropriate entitlement for your app's category at https://developer.apple.com/contact/carplay … Apple reviews each application using predefined criteria" (https://developer.apple.com/documentation/carplay/requesting-carplay-entitlements). Apple also says "Messaging and VoIP apps that support SiriKit intents can be updated to appear in CarPlay" (https://developer.apple.com/carplay/).
- **Where:** https://developer.apple.com/contact/carplay/ (on https://developer.apple.com/carplay/ it's the "Request CarPlay app entitlement" link; it redirects to https://developer.apple.com/contact/request/carplay/ and needs sign-in). Pick the **Communication** category: Apple's entitlement table (requesting-carplay-entitlements link above) lists `com.apple.developer.carplay-communication` for "Communication" and has no separate Messaging category. `carplay-messaging`, which official Telegram uses, is the pre-iOS 14 key (https://developer.apple.com/documentation/carplay/supporting-previous-versions-of-ios). The form's exact category names are (unverified).
- **Then (after approval):** Portal > Nanogram > enable the CarPlay capability that appears there. Apple's CarPlay page calls the tab **Additional Capabilities**, and the capability-requests help page calls it **Capabilities**. In `Telegram/BUILD`, `carplay_fragment` currently applies only to `official_bundle_ids`; add `org.klaipher.Nanogram`, and make the key match what Apple granted (`carplay-communication` vs `carplay-messaging`). Regenerate the profile. Siri (#3) must already be on.
- **Verify:** the IPA entitlements show the granted CarPlay key. In Simulator choose I/O > External Displays > CarPlay (Apple's steps); where Nanogram shows up there is (unverified).
- **Recommendation:** **later**, after Siri is on. Approval times, and whether a live App Store page helps the request, are (unverified).

### 5. iCloud (CloudKit + iCloud Documents + key-value storage) — skip for now
- **Gives the user:** lets the app keep its own data in the user's iCloud. Low value for Nanogram, because picking files from iCloud Drive through the Files picker works without it.
- **Status:** off (`enable_icloud: false`). **Type:** self-service ("iCloud: CloudKit", "iCloud: iCloud documents" and "iCloud: iCloud key-value storage" are all standard capabilities: https://developer.apple.com/help/account/reference/supported-capabilities-ios).
- **Where:** Portal > Nanogram > **iCloud** > **Edit**, then assign or create the container `iCloud.org.klaipher.Nanogram`. Apple's steps are under "Enable iCloud" at https://developer.apple.com/help/account/identifiers/enable-app-capabilities (Edit > select the containers > Continue; if none exist, "Create iCloud Container"). The App Store Connect API value is `ICLOUD`, but the container is easiest to assign in the portal.
- **Then:** set `"enable_icloud": true` in the config. `Telegram/BUILD` (`icloud_fragment`) then emits CloudKit + CloudDocuments, container `iCloud.{bundle}`, key-value store `{team}.{bundle}`, and an environment based on the APS environment. The container name must match exactly. Regenerate the profile.
- **Verify:** the IPA entitlements show `com.apple.developer.icloud-services` and `icloud-container-identifiers = iCloud.org.klaipher.Nanogram`.
- **Recommendation:** **skip** unless a feature actually needs it.

### 6. Unrestricted VoIP pushes (`com.apple.developer.pushkit.unrestricted-voip`) — skip
- **Gives the user:** lets the app wake through a VoIP push without showing a CallKit call (official Telegram has it).
- **Status:** off. **Type:** Apple only grants it in rare cases. **No request form.** An Apple DTS engineer wrote: "There isn't any submission point for this entitlement … it's really only granted if there simply isn't ANY other way for the app to function" (https://developer.apple.com/forums/thread/663956).
- **Repo:** `Telegram/BUILD` (`unrestricted_voip_fragment`) gives it only to `official_bundle_ids`. Leave it that way.
- **Recommendation:** **skip.** Normal push notifications plus the NotificationService extension already cover messaging.

### 7. Associated domains: `applinks:t.me`, `telegram.me` — impossible
- **Gives the user:** tapping a t.me link would open Nanogram directly.
- **Why impossible:** iOS only honours the link if the domain's `https://t.me/.well-known/apple-app-site-association` lists your app ID. Fetched 2026-11-02, its `applinks` section lists only `X834Q8SBVP.org.telegram.TelegramEnterprise`, `C67CF9S4VU.ph.telegra.Telegraph` and `X834Q8SBVP.org.telegram.Telegram-iOS`. Telegram controls that file.
- **Repo:** `associated_domains_fragment` is correctly limited to official IDs. Leave it.
- **Recommendation:** **impossible.** t.me links open in Safari, which can hand off to Nanogram through the `tg://` URL scheme.

### 8. Apple Pay merchant IDs (Telegram's payment providers) — impossible
- **Gives the user:** Apple Pay in bot payments.
- **Why impossible:** Apple's steps assign merchant IDs by picking them from your account's Merchant ID table, or "Create Merchant ID" if there are none ("Enable Apple Pay" at https://developer.apple.com/help/account/identifiers/enable-app-capabilities). There is no way to add another team's merchant ID. The `merchant.*.telegramios` IDs belong to Telegram's team and its payment providers.
- **Repo:** `apple_pay_merchants` is already empty for non-`ph.telegra.Telegraph` builds.
- **Recommendation:** **impossible.** Card payments through the provider's web form still work.

### 9. Sign in with Apple (`com.apple.developer.applesignin`) — skip
- **Gives the user:** Apple-ID login. Telegram logs in by phone number, so it isn't used.
- **Type:** self-service (Portal > Nanogram > **Sign in with Apple**; App Store Connect API value `APPLE_ID_AUTH`: https://developer.apple.com/documentation/appstoreconnectapi/capabilitytype). App Review Guideline 4.8 applies only to apps that use a third-party or social login service (Facebook, Google, etc.), and even then it asks for an equivalent privacy-preserving login option rather than naming Sign in with Apple (https://developer.apple.com/app-store/review/guidelines/#login-services). Phone-number login is not third-party login.
- **Repo:** `signin_fragment` is limited to `store_bundle_ids`. Leave it.
- **Recommendation:** **skip.**

### 10. Background GPU Access (`com.apple.developer.background-tasks.continued-processing.gpu`, iOS 26) — skip
- **Gives the user:** long GPU jobs, such as video export, can keep running after the app goes to the background.
- **Status:** off. **Type:** appears to be self-service. Apple: "add this entitlement to your app by adding the Background GPU Access capability to your target in Xcode" (https://developer.apple.com/documentation/bundleresources/entitlements/com.apple.developer.background-tasks.continued-processing.gpu). Apple DTS: "No 'extra' approval or configuration is needed … it's currently only supported on iPad's with an M3 or better (and not supported on any iPhone)" (https://developer.apple.com/forums/thread/801229). It is **not** in Apple's list of standard iOS portal capabilities (https://developer.apple.com/help/account/reference/supported-capabilities-ios), so first check whether Portal > Nanogram shows a **Background GPU Access** checkbox. If it doesn't, add it once through Xcode's Signing & Capabilities for this App ID (whether that route works for this manually-signed App ID is unverified).
- **Then:** `Telegram/BUILD`: extend `background_gpu_fragment` to `org.klaipher.Nanogram`, then regenerate the profile.
- **Recommendation:** **skip.** It does nothing on any iPhone today. It would only help on M3+ iPads, where Nanogram's `BGContinuedProcessingTask` use (`submodules/TelegramUI/Sources/SharedWakeupManager.swift`) could get GPU time.

### W. WidgetRuntime extension (bot widgets; owner decision 2026-12-02)
- **Gives the user:** Settings > Nanogram Features > Bot Widgets (off by default) runs a bot's message widget in this separate, sandboxed extension process, never in the app. Without the extension in the build, every widget message shows the "Unsupported message" pill even with the switch on.
- **App ID:** `org.klaipher.Nanogram.WidgetRuntime` (`widget_runtime_extension` in `Telegram/BUILD`, `<app bundle id>.WidgetRuntime`), an ExtensionKit extension whose host extension point is `org.klaipher.Nanogram.widgetRuntime` (`Extensions/Nanogram.appexpt`, `EXRequiresEnhancedSecurity`). Capability: **Enhanced Security**. Its entitlements (`extension.bzl`, `<name>_HardenedProcess`): `com.apple.security.hardened-process` = true, `com.apple.security.hardened-process.dyld-ro` = true, `com.apple.security.hardened-process.enhanced-security-version-string` = "1", `com.apple.security.hardened-process.hardened-heap` = true, `com.apple.security.hardened-process.checked-allocations` = true (memory tagging enforced, no soft mode), `com.apple.security.hardened-process.platform-restrictions-string` = "2". No app group, keychain or push entitlements.
- **Repo:** done. `Telegram/BUILD` embeds `:WidgetRuntimeExtension` and `:WidgetRuntimeExtension_ExtensionPoint` when `telegram_has_widget_runtime_extension`, which Make.py sets when `WidgetRuntime.mobileprovision` is in the build configuration's provisioning folder (`copy_profiles_from_directory` maps the `.WidgetRuntime` App ID to that name). No profile: the build has no extension and widgets show the pill. `tools/dev/device_signing.py` lists it in `OPTIONAL_EXTENSIONS`: `profiles` and `appstore-signing` make its profiles once the App ID exists and warn and go on while it does not.
- **Owner steps** (developer.apple.com, the team that owns `org.klaipher.Nanogram`):
  1. Certificates, Identifiers & Profiles > Identifiers > **+** > **App IDs** > Continue > **App** > Continue.
  2. Description `Nanogram WidgetRuntime`; Bundle ID **Explicit** `org.klaipher.Nanogram.WidgetRuntime`.
  3. Capabilities: tick **Enhanced Security** (nothing else: no App Groups, no Push). Continue > Register. The API cannot switch this capability on, so this step is the portal's.
     If the identifier is already listed (Xcode's automatic signing in `profiles` may have registered it without the capability), open it, tick **Enhanced Security** and Save instead.
  4. With the iPhone connected and unlocked: `python3 tools/dev/device_signing.py profiles` (development profiles; `WidgetRuntime.mobileprovision` appears next to the others) and `python3 tools/dev/device_signing.py appstore-signing` (App Store profiles for the TestFlight export).
- **Then:** a TestFlight build (`tg testflight`); check the `.ipa` has `Nanogram.app/Extensions/WidgetRuntime.appex` and `Nanogram.app/Extensions/Nanogram.appexpt`, that App Store validation accepts the upload, and that a bot widget runs with Settings > Nanogram Features > Bot Widgets on.

### Config items (`~/.config/telegram-ios/device-configuration.json`)
- **C1 `appstore_id`:** currently `686449807`, which is **official Telegram's** App Store ID. It is compiled in as `APP_CONFIG_APPSTORE_ID` (`submodules/BuildConfig/BUILD`), so in-app App Store links point to Telegram. Change it to **`6829268176`** once Nanogram's App Store page is live. **Later.**
- **C2 `is_appstore_build`:** currently `false`, compiled in as `APP_CONFIG_IS_APPSTORE_BUILD` (`submodules/BuildConfig/BUILD`). Set it to `true` only for the public App Store release build. **Later.**

## Verifying everything at once
1. **Exported IPA:** `unzip -q Nanogram.ipa -d x && codesign -d --entitlements :- x/Payload/Nanogram.app`, then repeat for each `x/Payload/Nanogram.app/PlugIns/*.appex`.
2. **Provisioning profile:** `security cms -D -i <profile>.mobileprovision`, then look at the `Entitlements` dict (https://developer.apple.com/help/account/reference/provisioning-with-managed-capabilities).
3. **App ID via API:** `GET /v1/bundleIds/{id}/bundleIdCapabilities` (https://developer.apple.com/documentation/appstoreconnectapi/get-v1-bundleids-_id_-bundleidcapabilities). Communication Notifications won't appear there because the API has no type for it, so check it in the portal instead.
