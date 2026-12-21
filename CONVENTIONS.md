# Cordice iOS — code conventions

The iOS app reaches feature parity with the Android app (`cordice-android`, the reference
implementation) and follows Apple's Human Interface Guidelines for iOS 26 (Liquid Glass).

## Stack

- SwiftUI, iOS 26.0+, Swift 5 language mode (`SWIFT_STRICT_CONCURRENCY: minimal`), Observation (`@Observable`).
- `CordiceKit` (framework): generated protobuf (`Cordice_V1_*`), `RpcClient` actor, typed API
  (`Api/RpcClient+Api.swift`), `Uploader`, `RestClient`, models (`Model/Models.swift`), `RuFormat`.
- App (`Cordice/`): `App/` (AppModel, delegate, push), `Stores/` (observable state per area),
  `Features/<Area>/` (screens), `Components/` and `Design/` (shared UI), `Core/` (theme, settings, cache).
- LiveKit Swift SDK for calls and voice rooms; CallKit + PushKit for incoming calls.

## Protobuf names in Swift

SwiftProtobuf turns `snake_case` into `lowerCamelCase` and upper-cases `id` / `url` segments:
`user_id` → `userID`, `user_ids` → `userIds`, `avatar_url` → `avatarURL`, `e2ee` → `e2Ee`,
`content_json` → `contentJson`, `description` → `description_p`, `private` → `` `private` ``.
Enums drop their prefix: `NOTIFY_LEVEL_ALL` → `.all`, `SEARCH_MEDIA_KIND_PHOTO_VIDEO` → `.photoVideo`.
Optional fields have `hasX` / `clearX()`. Oneofs: `message.kind` is `OneOf_Kind?`
(`case .regular(let m)?`), and each case is also a property (`update.newMessage`).

Run `python3 scripts/gen-methods.py` after the schema changes (it regenerates `RpcMethod`).

## Design (Liquid Glass + Cordice tokens)

- Colours: `Cd.*` only (`Core/Theme.swift`) — n0…n6, ink, inkMuted, inkFaint, ink4, accent,
  accentInk, accentSoft, pulse, success, warn, danger, people colours via `Cd.color(tone)`.
  Same names and values as Android `Cd.colors`.
- Type: `Font.onest(size, weight, relativeTo:)` and the presets `.cdTitle`, `.cdHeadline`,
  `.cdBody`, `.cdSubhead`, `.cdFootnote`, `.cdCaption`… (Dynamic Type aware).
- Glass is for the **navigation/control layer** only: tab bar, toolbars, the composer, floating
  buttons, call controls, toasts, sheets. **Never** on content (bubbles, rows, cards).
  Prefer system components that are glass already: `TabView`, `NavigationStack` toolbars,
  `.sheet` with `presentationDetents`, `Menu`, `.contextMenu`, `.confirmationDialog`, `.alert`,
  `.searchable`, `.swipeActions`, `PhotosPicker`, `ShareLink`.
  Custom glass: `.cdGlass(shape, tint:, interactive:)`, `.cdGlassCapsule()`, `.cdGlassPanel()`,
  `GlassIconButton`, `PrimaryButton` (`.glassProminent`), `SecondaryButton` (`.glass`),
  `GlassEffectContainer { }` + `.glassEffectID(_:in:)` for shapes that blend and morph.
- iPhone idioms over Android ones: large titles, swipe actions instead of long-press menus in
  lists, `.contextMenu` with a preview for messages, `.confirmationDialog` instead of bottom
  action sheets, native `Form`/`List(.insetGrouped)` for settings, haptics via
  `.sensoryFeedback`, `ContentUnavailableView`-style empty states with the mascot
  (`EmptyStateView(mascot:)`), SF Symbols for icons.
- Components: `Avatar` (initials/photo/presence/saved), `UnreadBadge`, `Mascot`, `EmptyStateView`,
  `SectionLabel`, `MediaImage` (loads a `MediaRef`), `ConnectionStatusText`.
- Texts: Russian, the same words as on the Android screens. Informal «ты».

## State and navigation

- `AppModel` (environment): `connection`, `users`, `chats`, `servers`, `activity`, `calls`,
  `stories`, `contacts`; `me`/`meUser`; `showToast(_:error:)`.
- Navigation: `app.push(.route)`, `app.open(ChatRoute)`, `app.openChat(id)`, `app.openDM(with:)`,
  `app.openSaved()`, `app.openServer(id)`, `app.tab = .calls`. Routes: `AppRoute` in `AppModel.swift`;
  the screen for each route is chosen in `AppRouteView` (`Features/Main/MainView.swift`).
- Stores are `@MainActor @Observable final class`, created by `AppModel` with
  `init(connection: Connection, users: UserDirectory)`; they talk to `connection.client`
  (an actor: `try await client.method(...)`), apply live updates in `apply(_:)`, clear in `reset()`.
- Errors shown to people: `userMessage(for: error)` (CordiceKit).
