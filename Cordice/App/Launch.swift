import Foundation

/// Launch mode, the same as Android's `Launch.MVP`. The launch build is personal chats with
/// one-to-one calls, private groups and channels. Stories, group calls and the Calls tab (a call in
/// a group or a channel doesn't ring), servers and voice channels, bots and mini apps, stickers, GIF
/// and custom emoji, threads, channel comments, polls, scheduled messages and reminders stay hidden;
/// links to servers, sticker sets and GIF packs say they open later. The chat list's own filters are
/// Все · Личные · Группы · Каналы, and Appearance offers three themes (system, the default, light,
/// dark) with the default accent, bubble radius and icons.
/// Set from the `CORDICE_LAUNCH` build setting (project.yml → Info.plist `CordiceLaunch`):
/// anything but `full` is the launch build.
enum Launch {
    static let mvp: Bool = (Bundle.main.object(forInfoDictionaryKey: "CordiceLaunch") as? String) != "full"
}
