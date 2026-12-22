import Foundation

/// Launch mode, the same as Android's `Launch.MVP`. The launch build is personal chats with
/// one-to-one calls, private groups and channels. Stories, group calls and the Calls tab, servers
/// and voice channels, bots, stickers and GIF, threads, channel comments, polls and scheduled
/// messages stay hidden, and Appearance offers three themes (system, the default, light, dark).
/// Set from the `CORDICE_LAUNCH` build setting (project.yml → Info.plist `CordiceLaunch`):
/// anything but `full` is the launch build.
enum Launch {
    static let mvp: Bool = (Bundle.main.object(forInfoDictionaryKey: "CordiceLaunch") as? String) != "full"
}
