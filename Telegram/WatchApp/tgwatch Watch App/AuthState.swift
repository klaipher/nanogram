import Foundation

/// UI-facing authorization state. Decoupled from TDLibKit types so views never import TDLibKit.
enum AuthState: Equatable {
    case starting
    case waitTdlibParameters
    case waitPhoneNumber
    case waitCode(info: CodeInfo)
    case waitOtherDeviceConfirmation(link: String)
    case waitPassword(info: PasswordInfo)
    case ready
    case loggingOut
    /// TDLib is shutting the client down (we asked, or it decided to). Not a logout: the session survives.
    case closing
    case closed
    case failed(String)
}

struct PasswordInfo: Equatable {
    /// Hint set when the password was created. Empty string means no hint.
    let hint: String
    let hasRecoveryEmail: Bool
}

struct CodeInfo: Equatable {
    let phoneNumber: String
    let codeLength: Int?
    let typeDescription: String
}
