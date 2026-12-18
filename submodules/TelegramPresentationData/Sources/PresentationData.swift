import Foundation
import UIKit
import SwiftSignalKit
import Postbox
import TelegramCore
import Contacts
import Display
import TelegramUIPreferences
import HardenedMedia
import AppBundle
import Sunrise
import PresentationStrings
import NanogramBranding

public struct PresentationDateTimeFormat: Equatable {
    public let timeFormat: PresentationTimeFormat
    public let dateFormat: PresentationDateFormat
    public let dateSeparator: String
    public let dateSuffix: String
    public let requiresFullYear: Bool
    public let decimalSeparator: String
    public let groupingSeparator: String
    
    public init() {
        self.timeFormat = .regular
        self.dateFormat = .monthFirst
        self.dateSeparator = "."
        self.dateSuffix = ""
        self.requiresFullYear = false
        self.decimalSeparator = "."
        self.groupingSeparator = "."
    }
    
    public init(timeFormat: PresentationTimeFormat, dateFormat: PresentationDateFormat, dateSeparator: String, dateSuffix: String, requiresFullYear: Bool, decimalSeparator: String, groupingSeparator: String) {
        self.timeFormat = timeFormat
        self.dateFormat = dateFormat
        self.dateSeparator = dateSeparator
        self.dateSuffix = dateSuffix
        self.requiresFullYear = requiresFullYear
        self.decimalSeparator = decimalSeparator
        self.groupingSeparator = groupingSeparator
    }
}

public struct PresentationAppIcon: Equatable {
    public let name: String
    public let imageName: String
    public let isDefault: Bool
    public let isPremium: Bool
    
    public init(name: String, imageName: String, isDefault: Bool = false, isPremium: Bool = false) {
        self.name = name
        self.imageName = imageName
        self.isDefault = isDefault
        self.isPremium = isPremium
    }
}

public enum PresentationTimeFormat {
    case regular
    case military
}

public enum PresentationDateFormat {
    case monthFirst
    case dayFirst
}

public struct PresentationChatBubbleCorners: Equatable, Hashable {
    public var mainRadius: CGFloat
    public var auxiliaryRadius: CGFloat
    public var mergeBubbleCorners: Bool
    public var hasTails: Bool
    // Mirrors PresentationChatBubbleSettings.bubbleMode. Only the app's presentation data carries false: every other
    // constructor keeps the default, so surfaces outside the chat keep their bubbles.
    public var bubbleMode: Bool
    // Mirrors PresentationChatBubbleSettings.serifMessageFont: message text is set in New York.
    public var serifMessageText: Bool
    
    public init(mainRadius: CGFloat, auxiliaryRadius: CGFloat, mergeBubbleCorners: Bool, hasTails: Bool = true, bubbleMode: Bool = true, serifMessageText: Bool = false) {
        self.mainRadius = mainRadius
        self.auxiliaryRadius = auxiliaryRadius
        self.mergeBubbleCorners = mergeBubbleCorners
        self.hasTails = hasTails
        self.bubbleMode = bubbleMode
        self.serifMessageText = serifMessageText
    }
    
    /// The corners the app's presentation data takes from the stored settings.
    public init(settings: PresentationChatBubbleSettings) {
        self.init(mainRadius: CGFloat(settings.mainRadius), auxiliaryRadius: CGFloat(settings.auxiliaryRadius), mergeBubbleCorners: settings.mergeBubbleCorners, bubbleMode: settings.bubbleMode, serifMessageText: settings.serifMessageFont)
    }
}

public final class PresentationData: Equatable {
    public let strings: PresentationStrings
    public let theme: PresentationTheme
    public let autoNightModeTriggered: Bool
    public let chatWallpaper: TelegramWallpaper
    public let chatFontSize: PresentationFontSize
    public let chatBubbleCorners: PresentationChatBubbleCorners
    public let listsFontSize: PresentationFontSize
    public let dateTimeFormat: PresentationDateTimeFormat
    public let nameDisplayOrder: PresentationPersonNameOrder
    public let nameSortOrder: PresentationPersonNameOrder
    public let reduceMotion: Bool
    public let largeEmoji: Bool
    
    public init(strings: PresentationStrings, theme: PresentationTheme, autoNightModeTriggered: Bool, chatWallpaper: TelegramWallpaper, chatFontSize: PresentationFontSize, chatBubbleCorners: PresentationChatBubbleCorners, listsFontSize: PresentationFontSize, dateTimeFormat: PresentationDateTimeFormat, nameDisplayOrder: PresentationPersonNameOrder, nameSortOrder: PresentationPersonNameOrder, reduceMotion: Bool, largeEmoji: Bool) {
        self.strings = strings
        self.theme = theme
        self.autoNightModeTriggered = autoNightModeTriggered
        self.chatWallpaper = chatWallpaper
        self.chatFontSize = chatFontSize
        self.chatBubbleCorners = chatBubbleCorners
        self.listsFontSize = listsFontSize
        self.dateTimeFormat = dateTimeFormat
        self.nameDisplayOrder = nameDisplayOrder
        self.nameSortOrder = nameSortOrder
        self.reduceMotion = reduceMotion
        self.largeEmoji = largeEmoji
    }
    
    public func withUpdated(theme: PresentationTheme) -> PresentationData {
        return PresentationData(strings: self.strings, theme: theme, autoNightModeTriggered: self.autoNightModeTriggered, chatWallpaper: self.chatWallpaper, chatFontSize: self.chatFontSize, chatBubbleCorners: self.chatBubbleCorners, listsFontSize: self.listsFontSize, dateTimeFormat: self.dateTimeFormat, nameDisplayOrder: self.nameDisplayOrder, nameSortOrder: self.nameSortOrder, reduceMotion: self.reduceMotion, largeEmoji: self.largeEmoji)
    }
    
    public func withUpdated(chatWallpaper: TelegramWallpaper) -> PresentationData {
        return PresentationData(strings: self.strings, theme: self.theme, autoNightModeTriggered: self.autoNightModeTriggered, chatWallpaper: chatWallpaper, chatFontSize: self.chatFontSize, chatBubbleCorners: self.chatBubbleCorners, listsFontSize: self.listsFontSize, dateTimeFormat: self.dateTimeFormat, nameDisplayOrder: self.nameDisplayOrder, nameSortOrder: self.nameSortOrder, reduceMotion: self.reduceMotion, largeEmoji: self.largeEmoji)
    }
    
    public func withUpdate(listsFontSize: PresentationFontSize) -> PresentationData {
        return PresentationData(strings: self.strings, theme: self.theme, autoNightModeTriggered: self.autoNightModeTriggered, chatWallpaper: self.chatWallpaper, chatFontSize: self.chatFontSize, chatBubbleCorners: self.chatBubbleCorners, listsFontSize: listsFontSize, dateTimeFormat: self.dateTimeFormat, nameDisplayOrder: self.nameDisplayOrder, nameSortOrder: self.nameSortOrder, reduceMotion: self.reduceMotion, largeEmoji: self.largeEmoji)
    }
    
    public static func ==(lhs: PresentationData, rhs: PresentationData) -> Bool {
        return lhs.strings === rhs.strings && lhs.theme === rhs.theme && lhs.autoNightModeTriggered == rhs.autoNightModeTriggered && lhs.chatWallpaper == rhs.chatWallpaper && lhs.chatFontSize == rhs.chatFontSize && lhs.chatBubbleCorners == rhs.chatBubbleCorners && lhs.listsFontSize == rhs.listsFontSize && lhs.dateTimeFormat == rhs.dateTimeFormat && lhs.reduceMotion == rhs.reduceMotion && lhs.largeEmoji == rhs.largeEmoji
    }
}

public func dictFromLocalization(_ value: Localization) -> [String: String] {
    var dict: [String: String] = [:]
    for entry in value.entries {
        switch entry {
            case let .string(key, value):
                dict[key] = value
            case let .pluralizedString(key, zero, one, two, few, many, other):
                if let zero = zero {
                    dict["\(key)_zero"] = zero
                }
                if let one = one {
                    dict["\(key)_1"] = one
                }
                if let two = two {
                    dict["\(key)_2"] = two
                }
                if let few = few {
                    dict["\(key)_3_10"] = few
                }
                if let many = many {
                    dict["\(key)_many"] = many
                }
                dict["\(key)_any"] = other
        }
    }
    // Nanogram: the packs say "Telegram" where they mean this app.
    return nanogramBrandedStrings(dict)
}

private func currentDateTimeFormat() -> PresentationDateTimeFormat {
    let locale = Locale.current
    let dateFormatter = DateFormatter()
    dateFormatter.locale = locale
    dateFormatter.dateStyle = .none
    dateFormatter.timeStyle = .medium
    dateFormatter.timeZone = TimeZone.current
    let dateString = dateFormatter.string(from: Date())
    
    let timeFormat: PresentationTimeFormat
    if dateString.contains(dateFormatter.amSymbol) || dateString.contains(dateFormatter.pmSymbol) {
        timeFormat = .regular
    } else {
        timeFormat = .military
    }
    
    let dateFormat: PresentationDateFormat
    var dateSeparator = "/"
    var dateSuffix = ""
    var requiresFullYear = false
    if let dateString = DateFormatter.dateFormat(fromTemplate: "MdY", options: 0, locale: locale) {
        for separator in [". ", ".", "/", "-", "/"] {
            if dateString.contains(separator) {
                if separator == ". " {
                    dateSuffix = "."
                    dateSeparator = "."
                    requiresFullYear = true
                } else {
                    dateSeparator = separator
                }
                break
            }
        }
        if dateString.contains("M\(dateSeparator)d") {
            dateFormat = .monthFirst
        } else {
            dateFormat = .dayFirst
        }
    } else {
        dateFormat = .dayFirst
    }

    let decimalSeparator = locale.decimalSeparator ?? "."
    let groupingSeparator = locale.groupingSeparator ?? ""
    return PresentationDateTimeFormat(timeFormat: timeFormat, dateFormat: dateFormat, dateSeparator: dateSeparator, dateSuffix: dateSuffix, requiresFullYear: requiresFullYear, decimalSeparator: decimalSeparator, groupingSeparator: groupingSeparator)
}

private func currentPersonNameSortOrder() -> PresentationPersonNameOrder {
    switch CNContactsUserDefaults.shared().sortOrder {
        case .givenName:
            return .firstLast
        default:
            return .lastFirst
    }
}

public final class InitialPresentationDataAndSettings {
    public let presentationData: PresentationData
    public let automaticMediaDownloadSettings: MediaAutoDownloadSettings
    public let autodownloadSettings: AutodownloadSettings
    public let callListSettings: CallListSettings
    public let inAppNotificationSettings: InAppNotificationSettings
    public let mediaInputSettings: MediaInputSettings
    public let mediaDisplaySettings: MediaDisplaySettings
    public let stickerSettings: StickerSettings
    public let chatSettings: ChatSettings
    public let experimentalUISettings: ExperimentalUISettings
    
    public init(presentationData: PresentationData, automaticMediaDownloadSettings: MediaAutoDownloadSettings, autodownloadSettings: AutodownloadSettings, callListSettings: CallListSettings, inAppNotificationSettings: InAppNotificationSettings, mediaInputSettings: MediaInputSettings, mediaDisplaySettings: MediaDisplaySettings, stickerSettings: StickerSettings, chatSettings: ChatSettings, experimentalUISettings: ExperimentalUISettings) {
        self.presentationData = presentationData
        self.automaticMediaDownloadSettings = automaticMediaDownloadSettings
        self.autodownloadSettings = autodownloadSettings
        self.callListSettings = callListSettings
        self.inAppNotificationSettings = inAppNotificationSettings
        self.mediaInputSettings = mediaInputSettings
        self.mediaDisplaySettings = mediaDisplaySettings
        self.stickerSettings = stickerSettings
        self.chatSettings = chatSettings
        self.experimentalUISettings = experimentalUISettings
    }
}

public func currentPresentationDataAndSettings(accountManager: AccountManager<TelegramAccountManagerTypes>, systemUserInterfaceStyle: WindowUserInterfaceStyle) -> Signal<InitialPresentationDataAndSettings, NoError> {
    struct InternalData {
        var localizationSettings: PreferencesEntry?
        var presentationThemeSettings: PreferencesEntry?
        var automaticMediaDownloadSettings: PreferencesEntry?
        var autodownloadSettings: PreferencesEntry?
        var callListSettings: PreferencesEntry?
        var inAppNotificationSettings: PreferencesEntry?
        var mediaInputSettings: PreferencesEntry?
        var mediaDisplaySettings: PreferencesEntry?
        var experimentalUISettings: PreferencesEntry?
        var contactSynchronizationSettings: PreferencesEntry?
        var stickerSettings: PreferencesEntry?
        var chatSettings: PreferencesEntry?
        
        init(
            localizationSettings: PreferencesEntry?,
            presentationThemeSettings: PreferencesEntry?,
            automaticMediaDownloadSettings: PreferencesEntry?,
            autodownloadSettings: PreferencesEntry?,
            callListSettings: PreferencesEntry?,
            inAppNotificationSettings: PreferencesEntry?,
            mediaInputSettings: PreferencesEntry?,
            mediaDisplaySettings: PreferencesEntry?,
            experimentalUISettings: PreferencesEntry?,
            contactSynchronizationSettings: PreferencesEntry?,
            stickerSettings: PreferencesEntry?,
            chatSettings: PreferencesEntry?
        ) {
            self.localizationSettings = localizationSettings
            self.presentationThemeSettings = presentationThemeSettings
            self.automaticMediaDownloadSettings = automaticMediaDownloadSettings
            self.autodownloadSettings = autodownloadSettings
            self.callListSettings = callListSettings
            self.inAppNotificationSettings = inAppNotificationSettings
            self.mediaInputSettings = mediaInputSettings
            self.mediaDisplaySettings = mediaDisplaySettings
            self.experimentalUISettings = experimentalUISettings
            self.contactSynchronizationSettings = contactSynchronizationSettings
            self.stickerSettings = stickerSettings
            self.chatSettings = chatSettings
        }
    }
    
    return accountManager.transaction { transaction -> InternalData in
        let localizationSettings = transaction.getSharedData(SharedDataKeys.localizationSettings)
        let presentationThemeSettings = transaction.getSharedData(ApplicationSpecificSharedDataKeys.presentationThemeSettings)
        let automaticMediaDownloadSettings = transaction.getSharedData(ApplicationSpecificSharedDataKeys.automaticMediaDownloadSettings)
        let autodownloadSettings = transaction.getSharedData(SharedDataKeys.autodownloadSettings)
        let callListSettings = transaction.getSharedData(ApplicationSpecificSharedDataKeys.callListSettings)
        let inAppNotificationSettings = transaction.getSharedData(ApplicationSpecificSharedDataKeys.inAppNotificationSettings)
        let mediaInputSettings = transaction.getSharedData(ApplicationSpecificSharedDataKeys.mediaInputSettings)
        let mediaDisplaySettings = transaction.getSharedData(ApplicationSpecificSharedDataKeys.mediaDisplaySettings)
        let experimentalUISettings = transaction.getSharedData(ApplicationSpecificSharedDataKeys.experimentalUISettings)
        let contactSynchronizationSettings = transaction.getSharedData(ApplicationSpecificSharedDataKeys.contactSynchronizationSettings)
        let stickerSettings = transaction.getSharedData(ApplicationSpecificSharedDataKeys.stickerSettings)
        let chatSettings = transaction.getSharedData(ApplicationSpecificSharedDataKeys.chatSettings)
        
        return InternalData(
            localizationSettings: localizationSettings,
            presentationThemeSettings: presentationThemeSettings,
            automaticMediaDownloadSettings: automaticMediaDownloadSettings,
            autodownloadSettings: autodownloadSettings,
            callListSettings: callListSettings,
            inAppNotificationSettings: inAppNotificationSettings,
            mediaInputSettings: mediaInputSettings,
            mediaDisplaySettings: mediaDisplaySettings,
            experimentalUISettings: experimentalUISettings,
            contactSynchronizationSettings: contactSynchronizationSettings,
            stickerSettings: stickerSettings,
            chatSettings: chatSettings
        )
    }
    |> deliverOn(Queue(name: "PresentationData-Load", qos: .userInteractive))
    |> map { internalData -> InitialPresentationDataAndSettings in
        let localizationSettings: LocalizationSettings?
        if let current = internalData.localizationSettings?.get(LocalizationSettings.self) {
            localizationSettings = current
        } else {
            localizationSettings = nil
        }
        
        let themeSettings: PresentationThemeSettings
        if let current = internalData.presentationThemeSettings?.get(PresentationThemeSettings.self) {
            themeSettings = current
        } else {
            themeSettings = PresentationThemeSettings.defaultSettings
        }
        
        let automaticMediaDownloadSettings: MediaAutoDownloadSettings
        if let value = internalData.automaticMediaDownloadSettings?.get(MediaAutoDownloadSettings.self) {
            automaticMediaDownloadSettings = value.hardened(by: .current)
        } else {
            automaticMediaDownloadSettings = MediaAutoDownloadSettings.defaultSettings.hardened(by: .current)
        }
        
        let autodownloadSettings: AutodownloadSettings
        if let value = internalData.autodownloadSettings?.get(AutodownloadSettings.self) {
            autodownloadSettings = value
        } else {
            autodownloadSettings = .defaultSettings
        }
        
        let callListSettings: CallListSettings
        if let value = internalData.callListSettings?.get(CallListSettings.self) {
            callListSettings = value
        } else {
            callListSettings = CallListSettings.defaultSettings
        }
        
        let inAppNotificationSettings: InAppNotificationSettings
        if let value = internalData.inAppNotificationSettings?.get(InAppNotificationSettings.self) {
            inAppNotificationSettings = value
        } else {
            inAppNotificationSettings = InAppNotificationSettings.defaultSettings
        }
        
        let mediaInputSettings: MediaInputSettings
        if let value = internalData.mediaInputSettings?.get(MediaInputSettings.self) {
            mediaInputSettings = value
        } else {
            mediaInputSettings = MediaInputSettings.defaultSettings
        }
        
        let mediaDisplaySettings: MediaDisplaySettings
        if let value = internalData.mediaDisplaySettings?.get(MediaDisplaySettings.self) {
            mediaDisplaySettings = value
        } else {
            mediaDisplaySettings = MediaDisplaySettings.defaultSettings
        }
        
        let stickerSettings: StickerSettings
        if let value = internalData.stickerSettings?.get(StickerSettings.self) {
            stickerSettings = value
        } else {
            stickerSettings = StickerSettings.defaultSettings
        }
        
        let chatSettings: ChatSettings
        if let value = internalData.chatSettings?.get(ChatSettings.self) {
            chatSettings = value
        } else {
            chatSettings = ChatSettings.defaultSettings
        }
        
        let experimentalUISettings: ExperimentalUISettings = internalData.experimentalUISettings?.get(ExperimentalUISettings.self) ?? ExperimentalUISettings.defaultSettings
        
        let contactSettings: ContactSynchronizationSettings = internalData.contactSynchronizationSettings?.get(ContactSynchronizationSettings.self) ?? ContactSynchronizationSettings.defaultSettings
        
        if !themeSettings.chatBubbleSettings.bubbleMode {
            let autoNightModeTriggered = automaticThemeShouldSwitchNow(AutomaticThemeSwitchParameters(settings: themeSettings.automaticThemeSwitchSetting), systemUserInterfaceStyle: systemUserInterfaceStyle)
            let presentationData = bubblelessPresentationData(mediaBox: accountManager.mediaBox, themeSettings: themeSettings, autoNightModeTriggered: autoNightModeTriggered, localizationSettings: localizationSettings, nameDisplayOrder: contactSettings.nameDisplayOrder)
            return InitialPresentationDataAndSettings(presentationData: presentationData, automaticMediaDownloadSettings: automaticMediaDownloadSettings, autodownloadSettings: autodownloadSettings, callListSettings: callListSettings, inAppNotificationSettings: inAppNotificationSettings, mediaInputSettings: mediaInputSettings, mediaDisplaySettings: mediaDisplaySettings, stickerSettings: stickerSettings, chatSettings: chatSettings, experimentalUISettings: experimentalUISettings)
        }
        
        let effectiveTheme: PresentationThemeReference
        var preferredBaseTheme: TelegramBaseTheme?
        let parameters = AutomaticThemeSwitchParameters(settings: themeSettings.automaticThemeSwitchSetting)
        let autoNightModeTriggered: Bool
        if automaticThemeShouldSwitchNow(parameters, systemUserInterfaceStyle: systemUserInterfaceStyle) {
            effectiveTheme = themeSettings.automaticThemeSwitchSetting.theme
            autoNightModeTriggered = true
            
            if let baseTheme = themeSettings.themePreferredBaseTheme[effectiveTheme.index], [.night, .tinted].contains(baseTheme) {
                preferredBaseTheme = baseTheme
            } else {
                preferredBaseTheme = .night
            }
        } else {
            effectiveTheme = themeSettings.theme
            autoNightModeTriggered = false
            
            if let baseTheme = themeSettings.themePreferredBaseTheme[effectiveTheme.index], [.classic, .day].contains(baseTheme) {
                preferredBaseTheme = baseTheme
            }
        }
        
        let effectiveColors = themeSettings.themeSpecificAccentColors[effectiveTheme.index]
        let theme = makePresentationTheme(mediaBox: accountManager.mediaBox, themeReference: effectiveTheme, baseTheme: preferredBaseTheme, accentColor: effectiveColors?.colorFor(baseTheme: preferredBaseTheme ?? .day), bubbleColors: effectiveColors?.customBubbleColors ?? [], baseColor: effectiveColors?.baseColor) ?? defaultPresentationTheme
        
        var effectiveChatWallpaper: TelegramWallpaper = (themeSettings.themeSpecificChatWallpapers[coloredThemeIndex(reference: effectiveTheme, accentColor: effectiveColors)] ?? themeSettings.themeSpecificChatWallpapers[effectiveTheme.index]) ?? theme.chat.defaultWallpaper
        if case .builtin = effectiveChatWallpaper {
            effectiveChatWallpaper = defaultBuiltinWallpaper(data: .legacy, colors: legacyBuiltinWallpaperGradientColors.map(\.rgb))
        }
        
        let dateTimeFormat = currentDateTimeFormat()
        let stringsValue: PresentationStrings
        if let localizationSettings = localizationSettings {
            stringsValue = PresentationStrings(primaryComponent: PresentationStrings.Component(languageCode: localizationSettings.primaryComponent.languageCode, localizedName: localizationSettings.primaryComponent.localizedName, pluralizationRulesCode: localizationSettings.primaryComponent.customPluralizationCode, dict: dictFromLocalization(localizationSettings.primaryComponent.localization)), secondaryComponent: localizationSettings.secondaryComponent.flatMap({ PresentationStrings.Component(languageCode: $0.languageCode, localizedName: $0.localizedName, pluralizationRulesCode: $0.customPluralizationCode, dict: dictFromLocalization($0.localization)) }), groupingSeparator: dateTimeFormat.groupingSeparator)
        } else {
            stringsValue = defaultPresentationStrings
        }
        let nameDisplayOrder = contactSettings.nameDisplayOrder
        let nameSortOrder = currentPersonNameSortOrder()
        
        let (chatFontSize, listsFontSize) = resolveFontSize(settings: themeSettings)
        
        let chatBubbleCorners = PresentationChatBubbleCorners(settings: themeSettings.chatBubbleSettings)
        
        return InitialPresentationDataAndSettings(presentationData: PresentationData(strings: stringsValue, theme: theme, autoNightModeTriggered: autoNightModeTriggered, chatWallpaper: effectiveChatWallpaper, chatFontSize: chatFontSize, chatBubbleCorners: chatBubbleCorners, listsFontSize: listsFontSize, dateTimeFormat: dateTimeFormat, nameDisplayOrder: nameDisplayOrder, nameSortOrder: nameSortOrder, reduceMotion: themeSettings.reduceMotion, largeEmoji: themeSettings.largeEmoji), automaticMediaDownloadSettings: automaticMediaDownloadSettings, autodownloadSettings: autodownloadSettings, callListSettings: callListSettings, inAppNotificationSettings: inAppNotificationSettings, mediaInputSettings: mediaInputSettings, mediaDisplaySettings: mediaDisplaySettings, stickerSettings: stickerSettings, chatSettings: chatSettings, experimentalUISettings: experimentalUISettings)
    }
}

private var first = true

private func roundTimeToDay(_ timestamp: Int32) -> Int32 {
    let calendar = Calendar.current
    let offset = 0
    let components = calendar.dateComponents([.hour, .minute, .second], from: Date(timeIntervalSince1970: Double(timestamp + Int32(offset))))
    return Int32(components.hour! * 60 * 60 + components.minute! * 60 + components.second!)
}

private enum PreparedAutomaticThemeSwitchTrigger {
    case explicitNone
    case explicitForce
    case system
    case time(fromSeconds: Int32, toSeconds: Int32)
    case brightness(threshold: Double)
}

private struct AutomaticThemeSwitchParameters {
    let trigger: PreparedAutomaticThemeSwitchTrigger
    let theme: PresentationThemeReference
    
    init(settings: AutomaticThemeSwitchSetting) {
        let trigger: PreparedAutomaticThemeSwitchTrigger
        if settings.force {
            trigger = .explicitForce
        } else {
            switch settings.trigger {
                case .system:
                    trigger = .system
                case .explicitNone:
                    trigger = .explicitNone
                case let .timeBased(setting):
                    let fromValue: Int32
                    let toValue: Int32
                    switch setting {
                        case let .automatic(latitude, longitude, _):
                            let calculator = EDSunriseSet(date: Date(), timezone: TimeZone.current, latitude: latitude, longitude: longitude)!
                            fromValue = roundTimeToDay(Int32(calculator.sunset.timeIntervalSince1970))
                            toValue = roundTimeToDay(Int32(calculator.sunrise.timeIntervalSince1970))
                        case let .manual(fromSeconds, toSeconds):
                            fromValue = fromSeconds
                            toValue = toSeconds
                    }
                    trigger = .time(fromSeconds: fromValue, toSeconds: toValue)
                case let .brightness(threshold):
                    trigger = .brightness(threshold: threshold)
            }
        }
        self.trigger = trigger
        self.theme = settings.theme
    }
}

private func automaticThemeShouldSwitchNow(_ parameters: AutomaticThemeSwitchParameters, systemUserInterfaceStyle: WindowUserInterfaceStyle) -> Bool {
    switch parameters.trigger {
        case .explicitNone:
            return false
        case .explicitForce:
            return true
        case .system:
            return systemUserInterfaceStyle == .dark
        case let .time(fromValue, toValue):
            let roundedTimestamp = roundTimeToDay(Int32(Date().timeIntervalSince1970))
            if roundedTimestamp >= fromValue || roundedTimestamp <= toValue {
                return true
            } else {
                return false
            }
        case let .brightness(threshold):
            guard let brightness = mainWindowScreen?.brightness else {
                return systemUserInterfaceStyle == .dark
            }
            return brightness <= CGFloat(threshold)
    }
}

private func automaticThemeShouldSwitch(_ settings: AutomaticThemeSwitchSetting, systemUserInterfaceStyle: WindowUserInterfaceStyle) -> Signal<Bool, NoError> {
    if settings.force {
        return .single(true)
    } else if case .explicitNone = settings.trigger {
        return .single(false)
    } else {
        // Re-evaluates only when the answer can change, instead of a 1 s timer for every trigger.
        return Signal { subscriber in
            let parameters = AutomaticThemeSwitchParameters(settings: settings)
            let emit = {
                subscriber.putNext(automaticThemeShouldSwitchNow(parameters, systemUserInterfaceStyle: systemUserInterfaceStyle))
            }
            emit()
            
            switch parameters.trigger {
            case .explicitNone, .explicitForce, .system:
                // Fixed for the lifetime of this signal: a system appearance change re-creates it.
                return EmptyDisposable
            case .brightness:
                let observer = NotificationCenter.default.addObserver(forName: UIScreen.brightnessDidChangeNotification, object: nil, queue: OperationQueue.main, using: { _ in
                    emit()
                })
                return ActionDisposable {
                    NotificationCenter.default.removeObserver(observer)
                }
            case let .time(fromSeconds, toSeconds):
                // One timer to the next switch moment, re-armed after it fires or the clock changes.
                var timer: SwiftSignalKit.Timer?
                var schedule: (() -> Void)?
                schedule = {
                    timer?.invalidate()
                    let now = roundTimeToDay(Int32(Date().timeIntervalSince1970))
                    let dayLength: Int32 = 24 * 60 * 60
                    let untilFrom = (fromSeconds - now + dayLength) % dayLength
                    let untilAfterTo = (toSeconds + 1 - now + dayLength) % dayLength
                    let delay = max(1, min(untilFrom == 0 ? dayLength : untilFrom, untilAfterTo == 0 ? dayLength : untilAfterTo))
                    let next = SwiftSignalKit.Timer(timeout: Double(delay), repeat: false, completion: {
                        emit()
                        schedule?()
                    }, queue: Queue.mainQueue())
                    timer = next
                    next.start()
                }
                schedule?()
                let observers = [UIApplication.significantTimeChangeNotification, NSNotification.Name.NSSystemTimeZoneDidChange].map { name in
                    NotificationCenter.default.addObserver(forName: name, object: nil, queue: OperationQueue.main, using: { _ in
                        emit()
                        schedule?()
                    })
                }
                return ActionDisposable {
                    timer?.invalidate()
                    schedule = nil
                    for observer in observers {
                        NotificationCenter.default.removeObserver(observer)
                    }
                }
            }
        }
        |> runOn(Queue.mainQueue())
        |> distinctUntilChanged
    }
}

// The reported UIDevice.batteryLevel (0...1, or -1 when unknown) as a whole percentage: rounded, never truncated,
// which in Float arithmetic would turn 0.53 into 52.
public func batteryPercentage(level: Float) -> Int? {
    if level < 0.0 {
        return nil
    }
    return Int((level * 100.0).rounded())
}

// Automatic power saving turns on once the reported battery percentage is at or below the threshold. iOS reports the
// level in 5% steps (a status bar 43% arrives as 0.45), so the setting picks the threshold in 5% steps too
// (`EnergyUsageBatteryLevelItem`): "When Below 15%", the default, turns on at a reported 15%.
public func automaticEnergyUsageShouldBeOn(activationThreshold: Int32, batteryLevel: Float) -> Bool {
    if activationThreshold <= 4 {
        return false
    } else if activationThreshold >= 96 {
        return true
    } else {
        if let percentage = batteryPercentage(level: batteryLevel) {
            return percentage <= Int(activationThreshold)
        } else {
            return false
        }
    }
}

public func automaticEnergyUsageShouldBeOnNow(settings: MediaAutoDownloadSettings) -> Bool {
    // Also while the system asks to save energy (audit B-3, every device type: thermal state and Low Power Mode;
    // `SystemEnergyConditionsMonitor`; iOS 27's reduced resource usage is logged only, owner decision 2026-12-16). Never when the user chose "Off". The order is
    // `automaticEnergySavingIsOn`'s (Display); the battery half is upstream 13.5's rounded rule above, which reads
    // 0.153 as 15 % where the older `<= threshold / 100` comparison read it as above 15 %.
    let activationThreshold = settings.energyUsageSettings.activationThreshold
    if activationThreshold <= 4 {
        return false
    }
    if SystemEnergyConditionsMonitor.shared.requestsEnergySaving {
        return true
    }
    return automaticEnergyUsageShouldBeOn(activationThreshold: activationThreshold, batteryLevel: UIDevice.current.batteryLevel)
}

/// Upstream's battery rule alone: whether the "Power Saving is on at N% battery" alert describes why it is on.
public func automaticEnergyUsageBatteryConditionNow(settings: MediaAutoDownloadSettings) -> Bool {
    return automaticEnergyUsageShouldBeOn(activationThreshold: settings.energyUsageSettings.activationThreshold, batteryLevel: UIDevice.current.batteryLevel)
}

/// The notifications after which Power Saving's automatic rule is read again although the battery level did not
/// notify: the app was suspended while the battery changed (charging in the background), and the system sends no
/// battery notification for the missed changes. Upstream has the same gap (Power Saving stayed on after charging
/// past the threshold until the next 1 % step).
public let automaticEnergyUsageForegroundNotifications: [Notification.Name] = [UIApplication.didBecomeActiveNotification, UIApplication.willEnterForegroundNotification]

private let loggedSystemEnergyRequest = Atomic<Bool?>(value: nil)
private let loggedAutomaticEnergyUsage = Atomic<Bool?>(value: nil)

private func logSystemEnergyRequestChange(_ requests: Bool) {
    guard let logger = Logger.sharedIfInstalled else {
        return
    }
    let previous = loggedSystemEnergyRequest.swap(requests)
    if previous == requests {
        return
    }
    let conditions = SystemEnergyConditions.current()
    let latch = SystemEnergyConditionsMonitor.shared.thermalLatchState
    logger.log("Energy", "system requests energy saving \(previous.map { "\($0)" } ?? "unset") -> \(requests) thermal=\(conditions.thermalState.rawValue) lowPowerMode=\(conditions.isLowPowerModeEnabled) reducedResourceUsage=\(conditions.prefersReducedResourceUsage) thermalLatchOn=\(latch.isOn) thermalReleaseIn=\(latch.releaseIn.map { "\($0)" } ?? "none")")
}

private func logAutomaticEnergyUsageChange(_ isOn: Bool, settings: MediaAutoDownloadSettings) {
    guard let logger = Logger.sharedIfInstalled else {
        return
    }
    let previous = loggedAutomaticEnergyUsage.swap(isOn)
    if previous == isOn {
        return
    }
    let threshold = settings.energyUsageSettings.activationThreshold
    let batteryLevel = UIDevice.current.batteryLevel
    logger.log("Energy", "automatic power saving \(previous.map { "\($0)" } ?? "unset") -> \(isOn) threshold=\(threshold) battery=\(batteryLevel) batteryRule=\(automaticEnergyUsageShouldBeOn(activationThreshold: threshold, batteryLevel: batteryLevel)) system=\(SystemEnergyConditionsMonitor.shared.requestsEnergySaving) autoplayGif=\(settings.energyUsageSettings.autoplayGif)")
}

public func automaticEnergyUsageShouldBeOn(settings: MediaAutoDownloadSettings, notificationCenter: NotificationCenter = .default, evaluate: @escaping (MediaAutoDownloadSettings) -> Bool = automaticEnergyUsageShouldBeOnNow) -> Signal<Bool, NoError> {
    if settings.energyUsageSettings.activationThreshold <= 4 {
        return .single(false)
    } else if settings.energyUsageSettings.activationThreshold >= 96 {
        return .single(true)
    } else if !SystemEnergyConditionsMonitor.shared.observesSystemConditions {
        // Not observing the system (app extensions, review I5): upstream's battery signal, unchanged, plus a read when
        // the app comes back to the foreground.
        return Signal { subscriber in
            subscriber.putNext(evaluate(settings))
            
            let names = [UIDevice.batteryLevelDidChangeNotification] + automaticEnergyUsageForegroundNotifications
            let observers = names.map { name in
                return notificationCenter.addObserver(forName: name, object: nil, queue: OperationQueue.main, using: { _ in
                    subscriber.putNext(evaluate(settings))
                })
            }
            
            return ActionDisposable {
                for observer in observers {
                    notificationCenter.removeObserver(observer)
                }
            }
        }
        |> runOn(Queue.mainQueue())
        |> distinctUntilChanged
    } else {
        // The battery and the system's signals (audit B-3, every device type). `deliverOnMainQueue` stays: the system's
        // notifications arrive on any thread, and the map reads the battery level and UIApplication on main.
        let battery = Signal<Void, NoError> { subscriber in
            subscriber.putNext(Void())
            
            let names = [UIDevice.batteryLevelDidChangeNotification] + automaticEnergyUsageForegroundNotifications
            let observers = names.map { name in
                return notificationCenter.addObserver(forName: name, object: nil, queue: OperationQueue.main, using: { _ in
                    subscriber.putNext(Void())
                })
            }
            
            return ActionDisposable {
                for observer in observers {
                    notificationCenter.removeObserver(observer)
                }
            }
        }
        let system = SystemEnergyConditionsMonitor.shared.requestsEnergySavingUpdates()
        return combineLatest(battery, system |> deliverOnMainQueue)
        |> map { _, requests -> Bool in
            logSystemEnergyRequestChange(requests)
            let isOn = evaluate(settings)
            logAutomaticEnergyUsageChange(isOn, settings: settings)
            return isOn
        }
        |> runOn(Queue.mainQueue())
        |> distinctUntilChanged
    }
}

private func serviceColor(for data: Signal<MediaResourceData, NoError>) -> Signal<UIColor, NoError> {
    return data
    |> mapToSignal { data -> Signal<UIColor, NoError> in
        if data.complete, let image = UIImage(contentsOfFile: data.path) {
            return serviceColor(from: .single(image))
        }
        return .complete()
    }
}

public func averageColor(from image: UIImage) -> UIColor {
    let context = DrawingContext(size: CGSize(width: 1.0, height: 1.0), scale: 1.0, clear: false)!
    context.withFlippedContext({ context in
        if let cgImage = image.cgImage {
            context.draw(cgImage, in: CGRect(x: 0.0, y: 0.0, width: 1.0, height: 1.0))
        }
    })
    return context.colorAt(CGPoint())
}

public func serviceColor(from image: Signal<UIImage?, NoError>) -> Signal<UIColor, NoError> {
    return image
    |> mapToSignal { image -> Signal<UIColor, NoError> in
        if let image = image {
            return .single(serviceColor(with: averageColor(from: image)))
        }
        return .complete()
    }
}

public func serviceColor(for wallpaper: (TelegramWallpaper, UIImage?)) -> UIColor {
    switch wallpaper.0 {
        case .builtin:
            return UIColor(rgb: 0x748391, alpha: 0.45)
        case let .color(color):
            return serviceColor(with: UIColor(argb: color))
        case let .gradient(gradient):
            if gradient.colors.count == 2 {
                let mixedColor = UIColor(argb: gradient.colors[0]).mixedWith(UIColor(argb: gradient.colors[1]), alpha: 0.5)
                return serviceColor(with: mixedColor)
            } else {
                return UIColor(rgb: 0x000000, alpha: 0.3)
            }
        case .image:
            if let image = wallpaper.1 {
                return serviceColor(with: averageColor(from: image))
            } else {
                return UIColor(rgb: 0x000000, alpha: 0.3)
            }
        case let .file(file):
            if wallpaper.0.isPattern {
                if file.settings.colors.count >= 1 && file.settings.colors.count <= 2 {
                    var mixedColor = UIColor(argb: file.settings.colors[0])
                    if file.settings.colors.count >= 2 {
                        mixedColor = mixedColor.mixedWith(UIColor(argb: file.settings.colors[1]), alpha: 0.5)
                    }
                    return serviceColor(with: mixedColor)
                } else {
                    return UIColor(rgb: 0x000000, alpha: 0.3)
                }
            } else if let image = wallpaper.1 {
                return serviceColor(with: averageColor(from: image))
            } else {
                return UIColor(rgb: 0x000000, alpha: 0.3)
            }
        case .emoticon:
            return UIColor(rgb: 0x000000, alpha: 0.3)
    }
}

public func serviceColor(with color: UIColor) -> UIColor {
    var hue:  CGFloat = 0.0
    var saturation: CGFloat = 0.0
    var brightness: CGFloat = 0.0
    var alpha: CGFloat = 0.0
    if color.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha) {
        if saturation > 0.0 {
            saturation = min(1.0, saturation + 0.05 + 0.1 * (1.0 - saturation))
        }
        brightness = max(0.0, brightness * 0.65)
        alpha = 0.4
        return UIColor(hue: hue, saturation: saturation, brightness: brightness, alpha: alpha)
    }
    return color
}

private var serviceBackgroundColorForWallpaper: (TelegramWallpaper, UIColor)?

public func chatServiceBackgroundColor(wallpaper: TelegramWallpaper, mediaBox: MediaBox) -> Signal<UIColor, NoError> {
    if wallpaper == serviceBackgroundColorForWallpaper?.0, let color = serviceBackgroundColorForWallpaper?.1 {
        return .single(color)
    } else {
        switch wallpaper {
        case .builtin:
            return .single(UIColor(rgb: 0x000000, alpha: 0.2))
        case let .color(color):
            return .single(serviceColor(with: UIColor(argb: color)))
        case let .gradient(gradient):
            if gradient.colors.count == 2 {
                let mixedColor = UIColor(argb: gradient.colors[0]).mixedWith(UIColor(argb: gradient.colors[1]), alpha: 0.5)
                return .single(
                    serviceColor(with: mixedColor))
            } else {
                return .single(UIColor(rgb: 0x000000, alpha: 0.3))
            }
        case let .image(representations, _):
            if let largest = largestImageRepresentation(representations) {
                return Signal<UIColor, NoError> { subscriber in
                    let fetch = mediaBox.fetchedResource(largest.resource, parameters: nil).start()
                    let data = serviceColor(for: mediaBox.resourceData(largest.resource)).start(next: { next in
                        subscriber.putNext(next)
                    }, completed: {
                        subscriber.putCompletion()
                    })
                    return ActionDisposable {
                        fetch.dispose()
                        data.dispose()
                    }
                }
                |> afterNext { color in
                    serviceBackgroundColorForWallpaper = (wallpaper, color)
                }
            } else {
                return .single(UIColor(rgb: 0x000000, alpha: 0.3))
            }
        case let .file(file):
            if wallpaper.isPattern {
                if file.settings.colors.count >= 1 && file.settings.colors.count <= 2 {
                    var mixedColor = UIColor(argb: file.settings.colors[0])
                    if file.settings.colors.count >= 2 {
                        mixedColor = mixedColor.mixedWith(UIColor(argb: file.settings.colors[1]), alpha: 0.5)
                    }
                    return .single(serviceColor(with: mixedColor))
                } else {
                    return .single(UIColor(rgb: 0x000000, alpha: 0.3))
                }
            } else {
                return Signal<UIColor, NoError> { subscriber in
                    let data = serviceColor(for: mediaBox.resourceData(file.file.resource)).start(next: { next in
                        subscriber.putNext(next)
                    }, completed: {
                        subscriber.putCompletion()
                    })
                    return ActionDisposable {
                        data.dispose()
                    }
                }
                |> afterNext { color in
                    serviceBackgroundColorForWallpaper = (wallpaper, color)
                }
            }
        case .emoticon:
            return .single(UIColor(rgb: 0x000000, alpha: 0.3))
        }
    }
}

public func updatedPresentationData(accountManager: AccountManager<TelegramAccountManagerTypes>, applicationInForeground: Signal<Bool, NoError>, systemUserInterfaceStyle: Signal<WindowUserInterfaceStyle, NoError>, deviceType: DeviceType = .phone) -> Signal<PresentationData, NoError> {
    // iPad: a system text size change rebuilds the data, so "Use System Text Size" applies at once
    // (`contentSizeCategoryUpdates`; phones read the size once per update, as upstream).
    return combineLatest(accountManager.sharedData(keys: [SharedDataKeys.localizationSettings, ApplicationSpecificSharedDataKeys.presentationThemeSettings, ApplicationSpecificSharedDataKeys.contactSynchronizationSettings]), systemUserInterfaceStyle, contentSizeCategoryUpdates(deviceType: deviceType))
    |> mapToSignal { sharedData, systemUserInterfaceStyle, _ -> Signal<PresentationData, NoError> in
        let themeSettings: PresentationThemeSettings
        if let current = sharedData.entries[ApplicationSpecificSharedDataKeys.presentationThemeSettings]?.get(PresentationThemeSettings.self) {
            themeSettings = current
        } else {
            themeSettings = PresentationThemeSettings.defaultSettings
        }
        
        let contactSettings: ContactSynchronizationSettings = sharedData.entries[ApplicationSpecificSharedDataKeys.contactSynchronizationSettings]?.get(ContactSynchronizationSettings.self) ?? ContactSynchronizationSettings.defaultSettings
        
        if !themeSettings.chatBubbleSettings.bubbleMode {
            let reuse = PresentationDataReuse<PresentationData>()
            return applicationInForeground
            |> mapToSignal { inForeground -> Signal<PresentationData, NoError> in
                if inForeground {
                    return automaticThemeShouldSwitch(themeSettings.automaticThemeSwitchSetting, systemUserInterfaceStyle: systemUserInterfaceStyle)
                    |> distinctUntilChanged
                    |> map { autoNightModeTriggered in
                        let localizationSettings = sharedData.entries[SharedDataKeys.localizationSettings]?.get(LocalizationSettings.self)
                        let dateTimeFormat = currentDateTimeFormat()
                        let nameSortOrder = currentPersonNameSortOrder()
                        let (chatFontSize, listsFontSize) = resolveFontSize(settings: themeSettings)
                        let inputs = PresentationDataVolatileInputs(autoNightModeTriggered: autoNightModeTriggered, dateTimeFormat: dateTimeFormat, nameSortOrder: nameSortOrder, chatFontSize: chatFontSize, listsFontSize: listsFontSize, localDay: PresentationDataLocalDay.now())
                        return reuse.data(for: inputs, build: {
                            let (data, themeIsFallback) = bubblelessPresentationDataReportingFallback(mediaBox: accountManager.mediaBox, themeSettings: themeSettings, autoNightModeTriggered: autoNightModeTriggered, localizationSettings: localizationSettings, nameDisplayOrder: contactSettings.nameDisplayOrder, dateTimeFormat: dateTimeFormat, nameSortOrder: nameSortOrder, fontSizes: (chatFontSize, listsFontSize))
                            // A theme whose file is not on disk yet falls back to the default one; build it again next
                            // time, as before.
                            return (data, !themeIsFallback)
                        })
                    }
                } else {
                    return .complete()
                }
            }
        }
        
        var currentColors = themeSettings.themeSpecificAccentColors[themeSettings.theme.index]
        if let colors = currentColors, colors.baseColor == .theme {
            currentColors = nil
        }
        let themeSpecificWallpaper = (themeSettings.themeSpecificChatWallpapers[coloredThemeIndex(reference: themeSettings.theme, accentColor: currentColors)] ?? themeSettings.themeSpecificChatWallpapers[themeSettings.theme.index])
        
        let currentWallpaper: TelegramWallpaper
        if let themeSpecificWallpaper = themeSpecificWallpaper {
            currentWallpaper = themeSpecificWallpaper
        } else {
            let theme = makePresentationTheme(mediaBox: accountManager.mediaBox, themeReference: themeSettings.theme, accentColor: currentColors?.color, bubbleColors: currentColors?.customBubbleColors ?? [], wallpaper: currentColors?.wallpaper, baseColor: currentColors?.baseColor) ?? defaultPresentationTheme
            currentWallpaper = theme.chat.defaultWallpaper
        }
        
        return (.single(defaultServiceBackgroundColor)
        |> then(chatServiceBackgroundColor(wallpaper: currentWallpaper, mediaBox: accountManager.mediaBox)))
        |> mapToSignal { serviceBackgroundColor in
            let reuse = PresentationDataReuse<PresentationData>()
            return applicationInForeground
            |> mapToSignal { inForeground -> Signal<PresentationData, NoError> in
                if inForeground {
                    return automaticThemeShouldSwitch(themeSettings.automaticThemeSwitchSetting, systemUserInterfaceStyle: systemUserInterfaceStyle)
                    |> distinctUntilChanged
                    |> map { autoNightModeTriggered in
                        let dateTimeFormat = currentDateTimeFormat()
                        let nameSortOrder = currentPersonNameSortOrder()
                        let (chatFontSize, listsFontSize) = resolveFontSize(settings: themeSettings)
                        let inputs = PresentationDataVolatileInputs(autoNightModeTriggered: autoNightModeTriggered, dateTimeFormat: dateTimeFormat, nameSortOrder: nameSortOrder, chatFontSize: chatFontSize, listsFontSize: listsFontSize, localDay: PresentationDataLocalDay.now())
                        return reuse.data(for: inputs, build: {
                        var effectiveTheme: PresentationThemeReference
                        var effectiveChatWallpaper = currentWallpaper
                        var effectiveColors = currentColors
                        
                        var switchedToNightModeWallpaper = false
                        var preferredBaseTheme: TelegramBaseTheme?
                        if autoNightModeTriggered {
                            let automaticTheme = themeSettings.automaticThemeSwitchSetting.theme
                            effectiveColors = themeSettings.themeSpecificAccentColors[automaticTheme.index]
                            
                            if automaticTheme == .builtin(.night) && effectiveColors == nil {
                                effectiveColors = PresentationThemeAccentColor(baseColor: .blue)
                            }
                            
                            let themeSpecificWallpaper = (themeSettings.themeSpecificChatWallpapers[coloredThemeIndex(reference: automaticTheme, accentColor: effectiveColors)] ?? themeSettings.themeSpecificChatWallpapers[automaticTheme.index])
                            
                            if let themeSpecificWallpaper = themeSpecificWallpaper {
                                effectiveChatWallpaper = themeSpecificWallpaper
                                switchedToNightModeWallpaper = true
                            }
                            effectiveTheme = automaticTheme
                            if let baseTheme = themeSettings.themePreferredBaseTheme[effectiveTheme.index], [.night, .tinted].contains(baseTheme) {
                                preferredBaseTheme = baseTheme
                            } else {
                                preferredBaseTheme = .night
                            }
                        } else {
                            effectiveTheme = themeSettings.theme
                            if let baseTheme = themeSettings.themePreferredBaseTheme[effectiveTheme.index], [.classic, .day].contains(baseTheme) {
                                preferredBaseTheme = baseTheme
                            }
                        }
                        
                        if case .builtin = effectiveChatWallpaper {
                            effectiveChatWallpaper = defaultBuiltinWallpaper(data: .legacy, colors: legacyBuiltinWallpaperGradientColors.map(\.rgb))
                        }
                        
                        if let colors = effectiveColors, colors.baseColor == .theme {
                            effectiveColors = nil
                        }
                        
                        let builtTheme = makePresentationTheme(mediaBox: accountManager.mediaBox, themeReference: effectiveTheme, baseTheme: preferredBaseTheme, accentColor: effectiveColors?.colorFor(baseTheme: preferredBaseTheme ?? .day), bubbleColors: effectiveColors?.customBubbleColors ?? [], wallpaper: effectiveColors?.wallpaper, baseColor: effectiveColors?.baseColor, serviceBackgroundColor: serviceBackgroundColor)
                        let themeValue = builtTheme ?? defaultPresentationTheme
                        
                        if autoNightModeTriggered && !switchedToNightModeWallpaper {
                            switch effectiveChatWallpaper {
                                case .builtin, .color, .gradient:
                                    effectiveChatWallpaper = themeValue.chat.defaultWallpaper
                                case .file:
                                    if effectiveChatWallpaper.isPattern {
                                        effectiveChatWallpaper = themeValue.chat.defaultWallpaper
                                    }
                                default:
                                    break
                            }
                        }
                        
                        let localizationSettings: LocalizationSettings?
                        if let current = sharedData.entries[SharedDataKeys.localizationSettings]?.get(LocalizationSettings.self) {
                            localizationSettings = current
                        } else {
                            localizationSettings = nil
                        }
                        
                        let stringsValue: PresentationStrings
                        if let localizationSettings = localizationSettings {
                            stringsValue = PresentationStrings(primaryComponent: PresentationStrings.Component(languageCode: localizationSettings.primaryComponent.languageCode, localizedName: localizationSettings.primaryComponent.localizedName, pluralizationRulesCode: localizationSettings.primaryComponent.customPluralizationCode, dict: dictFromLocalization(localizationSettings.primaryComponent.localization)), secondaryComponent: localizationSettings.secondaryComponent.flatMap({ PresentationStrings.Component(languageCode: $0.languageCode, localizedName: $0.localizedName, pluralizationRulesCode: $0.customPluralizationCode, dict: dictFromLocalization($0.localization)) }), groupingSeparator: dateTimeFormat.groupingSeparator)
                        } else {
                            stringsValue = defaultPresentationStrings
                        }
                        let nameDisplayOrder = contactSettings.nameDisplayOrder
                        
                        let chatBubbleCorners = PresentationChatBubbleCorners(settings: themeSettings.chatBubbleSettings)
                        
                        let data = PresentationData(strings: stringsValue, theme: themeValue, autoNightModeTriggered: autoNightModeTriggered, chatWallpaper: effectiveChatWallpaper, chatFontSize: chatFontSize, chatBubbleCorners: chatBubbleCorners, listsFontSize: listsFontSize, dateTimeFormat: dateTimeFormat, nameDisplayOrder: nameDisplayOrder, nameSortOrder: nameSortOrder, reduceMotion: themeSettings.reduceMotion, largeEmoji: themeSettings.largeEmoji)
                        // A theme that fell back to the default (a cloud theme whose file is not on disk yet) is built
                        // again next time, as before.
                        return (data, builtTheme != nil)
                        })
                    }
                } else {
                    return .complete()
                }
            }
        }
    }
    // Every return to the foreground re-runs the maps above; one whose inputs did not change hands back the same
    // object, which is not passed on (see `PresentationDataReuse`).
    |> distinctUntilChanged(isEqual: { lhs, rhs in
        return lhs === rhs
    })
}

// The presentation data with bubble mode off: the bubble-free theme on its plain page. Strings, formats, font sizes and
// corners as with bubbles; no wallpaper or service colour is read.
private func bubblelessPresentationData(mediaBox: MediaBox, themeSettings: PresentationThemeSettings, autoNightModeTriggered: Bool, localizationSettings: LocalizationSettings?, nameDisplayOrder: PresentationPersonNameOrder) -> PresentationData {
    return bubblelessPresentationDataReportingFallback(mediaBox: mediaBox, themeSettings: themeSettings, autoNightModeTriggered: autoNightModeTriggered, localizationSettings: localizationSettings, nameDisplayOrder: nameDisplayOrder, dateTimeFormat: currentDateTimeFormat(), nameSortOrder: currentPersonNameSortOrder(), fontSizes: nil).data
}

// The data, and whether its theme fell back to the default one (see `makeBubblelessPresentationThemeReportingFallback`).
private func bubblelessPresentationDataReportingFallback(mediaBox: MediaBox, themeSettings: PresentationThemeSettings, autoNightModeTriggered: Bool, localizationSettings: LocalizationSettings?, nameDisplayOrder: PresentationPersonNameOrder, dateTimeFormat: PresentationDateTimeFormat, nameSortOrder: PresentationPersonNameOrder, fontSizes: (chat: PresentationFontSize, lists: PresentationFontSize)?) -> (data: PresentationData, themeIsFallback: Bool) {
    let (theme, themeIsFallback) = makeBubblelessPresentationThemeReportingFallback(mediaBox: mediaBox, themeSettings: themeSettings, autoNightModeTriggered: autoNightModeTriggered)
    
    let stringsValue: PresentationStrings
    if let localizationSettings = localizationSettings {
        stringsValue = PresentationStrings(primaryComponent: PresentationStrings.Component(languageCode: localizationSettings.primaryComponent.languageCode, localizedName: localizationSettings.primaryComponent.localizedName, pluralizationRulesCode: localizationSettings.primaryComponent.customPluralizationCode, dict: dictFromLocalization(localizationSettings.primaryComponent.localization)), secondaryComponent: localizationSettings.secondaryComponent.flatMap({ PresentationStrings.Component(languageCode: $0.languageCode, localizedName: $0.localizedName, pluralizationRulesCode: $0.customPluralizationCode, dict: dictFromLocalization($0.localization)) }), groupingSeparator: dateTimeFormat.groupingSeparator)
    } else {
        stringsValue = defaultPresentationStrings
    }
    
    let (chatFontSize, listsFontSize) = fontSizes ?? resolveFontSize(settings: themeSettings)
    
    let chatBubbleCorners = PresentationChatBubbleCorners(settings: themeSettings.chatBubbleSettings)
    
    return (PresentationData(strings: stringsValue, theme: theme, autoNightModeTriggered: autoNightModeTriggered, chatWallpaper: bubblelessChatWallpaper(theme: theme), chatFontSize: chatFontSize, chatBubbleCorners: chatBubbleCorners, listsFontSize: listsFontSize, dateTimeFormat: dateTimeFormat, nameDisplayOrder: nameDisplayOrder, nameSortOrder: nameSortOrder, reduceMotion: themeSettings.reduceMotion, largeEmoji: themeSettings.largeEmoji), themeIsFallback)
}

/// What a presentation data reads besides the settings of the scope it is built in (shared data, service colour): the
/// automatic night switch, the system's date format, contact sort order and text size, and the local day and time zone
/// that labels relative to now are laid out against.
struct PresentationDataVolatileInputs: Equatable {
    let autoNightModeTriggered: Bool
    let dateTimeFormat: PresentationDateTimeFormat
    let nameSortOrder: PresentationPersonNameOrder
    let chatFontSize: PresentationFontSize
    let listsFontSize: PresentationFontSize
    let localDay: PresentationDataLocalDay
}

/// The local calendar day and UTC offset at a moment, as `localtime_r` reads them.
///
/// Labels relative to now are made at layout time (a chat-list row's date, `stringForRelativeTimestamp`: a time today,
/// a weekday this week, a date before), and nothing lays an idle row out again except new presentation data: the
/// re-theme of every resume did it upstream. So a resume on another day, or in
/// another time zone (travel), builds again and idle rows show that day's labels in that zone, as upstream; a resume
/// within one local day in one zone hands back the same data.
struct PresentationDataLocalDay: Equatable {
    let year: Int32
    let dayOfYear: Int32
    let secondsFromGMT: Int

    init(year: Int32, dayOfYear: Int32, secondsFromGMT: Int) {
        self.year = year
        self.dayOfYear = dayOfYear
        self.secondsFromGMT = secondsFromGMT
    }

    init(timestamp: time_t) {
        var t = timestamp
        var value = tm()
        localtime_r(&t, &value)
        self.init(year: value.tm_year, dayOfYear: value.tm_yday, secondsFromGMT: value.tm_gmtoff)
    }

    static func now() -> PresentationDataLocalDay {
        return PresentationDataLocalDay(timestamp: time(nil))
    }
}

/// Hands back the presentation data built last in a scope when its volatile inputs are the same.
///
/// Every return to the foreground re-runs `automaticThemeShouldSwitch` and so the build: a new PresentationTheme and,
/// for any language but English, a new PresentationStrings from the whole localization. Identity is what the app
/// compares (`theme !==`, `strings !==`), so each resume re-themed every screen (legacy theme and localization, every
/// chat row with new presentation data, theme resource images made again) with nothing changed. A data whose theme fell
/// back to the default is not kept, so it is built again next time, as before. Generic only so that the tests need no
/// localization resources; the app keeps `PresentationData`.
final class PresentationDataReuse<Value: AnyObject> {
    private let lock = NSLock()
    private var last: (inputs: PresentationDataVolatileInputs, data: Value)?

    func data(for inputs: PresentationDataVolatileInputs, build: () -> (data: Value, isReusable: Bool)) -> Value {
        self.lock.lock()
        let last = self.last
        self.lock.unlock()
        if let last, last.inputs == inputs {
            return last.data
        }
        let (data, isReusable) = build()
        self.lock.lock()
        self.last = isReusable ? (inputs, data) : nil
        self.lock.unlock()
        return data
    }
}

private func resolveFontSize(settings: PresentationThemeSettings) -> (chat: PresentationFontSize, lists: PresentationFontSize) {
    let fontSize: PresentationFontSize
    let listsFontSize: PresentationFontSize
    if settings.useSystemFont {
        let pointSize = UIFont.preferredFont(forTextStyle: .body).pointSize
        fontSize = PresentationFontSize(systemFontSize: pointSize)
        listsFontSize = fontSize
    } else {
        fontSize = settings.fontSize
        listsFontSize = settings.listsFontSize
    }
    return (fontSize, listsFontSize)
}

public func defaultPresentationData() -> PresentationData {
    let dateTimeFormat = currentDateTimeFormat()
    let nameDisplayOrder: PresentationPersonNameOrder = .firstLast
    let nameSortOrder = currentPersonNameSortOrder()
    
    let themeSettings = PresentationThemeSettings.defaultSettings
    
    let (chatFontSize, listsFontSize) = resolveFontSize(settings: themeSettings)
    
    let chatBubbleCorners = PresentationChatBubbleCorners(settings: themeSettings.chatBubbleSettings)
    
    return PresentationData(strings: defaultPresentationStrings, theme: defaultPresentationTheme, autoNightModeTriggered: false, chatWallpaper: defaultPresentationTheme.chat.defaultWallpaper, chatFontSize: chatFontSize, chatBubbleCorners: chatBubbleCorners, listsFontSize: listsFontSize, dateTimeFormat: dateTimeFormat, nameDisplayOrder: nameDisplayOrder, nameSortOrder: nameSortOrder, reduceMotion: themeSettings.reduceMotion, largeEmoji: themeSettings.largeEmoji)
}

public extension PresentationData {
    func withFontSizes(chatFontSize: PresentationFontSize, listsFontSize: PresentationFontSize) -> PresentationData {
        return PresentationData(strings: self.strings, theme: self.theme, autoNightModeTriggered: self.autoNightModeTriggered, chatWallpaper: self.chatWallpaper, chatFontSize: chatFontSize, chatBubbleCorners: self.chatBubbleCorners, listsFontSize: listsFontSize, dateTimeFormat: self.dateTimeFormat, nameDisplayOrder: self.nameDisplayOrder, nameSortOrder: self.nameSortOrder, reduceMotion: self.reduceMotion, largeEmoji: self.largeEmoji)
    }
    
    func withChatBubbleCorners(_ chatBubbleCorners: PresentationChatBubbleCorners) -> PresentationData {
        return PresentationData(strings: self.strings, theme: self.theme, autoNightModeTriggered: self.autoNightModeTriggered, chatWallpaper: self.chatWallpaper, chatFontSize: self.chatFontSize, chatBubbleCorners: chatBubbleCorners, listsFontSize: self.listsFontSize, dateTimeFormat: self.dateTimeFormat, nameDisplayOrder: self.nameDisplayOrder, nameSortOrder: self.nameSortOrder, reduceMotion: self.reduceMotion, largeEmoji: self.largeEmoji)
    }
    
    func withStrings(_ strings: PresentationStrings) -> PresentationData {
        return PresentationData(strings: strings, theme: self.theme, autoNightModeTriggered: self.autoNightModeTriggered, chatWallpaper: self.chatWallpaper, chatFontSize: self.chatFontSize, chatBubbleCorners: chatBubbleCorners, listsFontSize: self.listsFontSize, dateTimeFormat: self.dateTimeFormat, nameDisplayOrder: self.nameDisplayOrder, nameSortOrder: self.nameSortOrder, reduceMotion: self.reduceMotion, largeEmoji: self.largeEmoji)
    }
}

public func themeDisplayName(strings: PresentationStrings, reference: PresentationThemeReference) -> String {
    let name: String
    switch reference {
    case let .builtin(theme):
        switch theme {
        case .dayClassic:
            name = strings.Appearance_ThemeCarouselClassic
        case .day:
            name = strings.Appearance_ThemeCarouselDay
        case .night:
            name = strings.Appearance_ThemeCarouselNewNight
        case .nightAccent:
            name = strings.Appearance_ThemeCarouselTintedNight
        case .neutral:
            name = strings.Appearance_ThemeCarouselNeutral
        case .neutralNight:
            name = strings.Appearance_ThemeCarouselNeutralNight
        }
    case let .local(theme):
        name = theme.title
    case let .cloud(theme):
        if let emoticon = theme.theme.emoticon {
            name = emoticon
        } else {
            name = theme.theme.title
        }
    }
    return name
}
