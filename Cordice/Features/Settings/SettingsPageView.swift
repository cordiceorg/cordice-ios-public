import SwiftUI

/// `settings/{page}` (Android `SettingsPage`): one screen per «Я» page.
struct SettingsPageView: View {
    let page: SettingsPage

    var body: some View {
        switch page {
        case .profile: MeProfilePage()
        case .edit: MeEditProfilePage()
        case .username: MeUsernamePage()
        case .emojiAvatar: MeEmojiAvatarPage()
        case .privacy: MePrivacyPage()
        case .blocked: MeBlockedPage()
        case .devices: MeDevicesPage()
        case .twoFactor: MeTwoFactorPage()
        case .passcode: MePasscodePage()
        case .folders: MeFoldersPage()
        case .language: MeLanguagePage()
        case .energy: MeEnergyPage()
        case .notifications: MeNotificationsPage()
        case .notificationsServers: MeServerNotificationsPage()
        case .quietHours: MeQuietHoursPage()
        case .appearance: MeAppearancePage()
        case .dock: MeDockOrderPage()
        case .data: MeDataPage()
        case .player: MePlayerPage()
        case .stickers: MeStickersPage()
        case .about: MeAboutPage()
        case .legal: MeLegalPage()
        case .licenses: MeLicensesPage()
        case .permissions: MePermissionsPage()
        case .help: MeHelpPage()
        case .delete: MeDeleteAccountPage()
        }
    }
}
