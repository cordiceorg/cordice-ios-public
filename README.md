The iOS app for Cordice: SwiftUI (iOS 26+), with the CordiceKit protocol and data layer.

Part of [Cordice](https://github.com/cordiceorg), an open-source end-to-end encrypted messenger.

## Layout

- `Cordice/` — the app (SwiftUI): features, stores, calls (LiveKit + CallKit/PushKit).
- `CordiceKit/` — the protocol and data layer as a framework: RPC client, models, call encryption.
- `CordiceKitTests/` — unit tests of CordiceKit.
- `NotificationService/` — the notification service extension.
- `proto/` — the RPC schema (`cordice/v1/*.proto`), a copy of `cordice-protocol` at the version the app speaks.
- `project.yml` — the [XcodeGen](https://github.com/yonaskolb/XcodeGen) spec; `Cordice.xcodeproj` is generated
  from it and not kept in git.

## Build

You need a Mac with macOS 26 and Xcode 26 (the app uses the iOS 26 SDK), plus `brew install protobuf xcodegen`.

```bash
git clone https://github.com/cordiceorg/cordice-ios-public.git
cd cordice-ios-public
./scripts/gen-proto.sh       # Swift sources of the RPC schema → Cordice/Generated (again after .proto changes)
cp Config/Local.xcconfig.example Config/Local.xcconfig   # set your DEVELOPMENT_TEAM
xcodegen generate            # Cordice.xcodeproj from project.yml
open Cordice.xcodeproj       # scheme «Cordice» → your device or a simulator → Run
```

Swift Package Manager fetches the dependencies (SwiftProtobuf, LiveKit Swift SDK). `gen-proto.sh` builds
`protoc-gen-swift` of the pinned version if the one on `PATH` differs. After schema changes also run
`python3 scripts/gen-methods.py` (rewrites `RpcMethod.swift`). Running on a device and push notifications need a
paid Apple Developer account; see the Russian section below for signing and capabilities.

## Tests

```bash
xcodebuild test -project Cordice.xcodeproj -scheme Cordice \
  -destination 'platform=iOS Simulator,name=<an installed iPhone simulator>' CODE_SIGNING_ALLOWED=NO
```

CI (`.github/workflows/ios.yml`) runs the same tests and an unsigned simulator build, by hand or on a release tag.

## Screenshots

A Debug build has a sample account inside the app: launched with `-cordiceDemo YES` it answers its own RPC calls
(`Cordice/Demo/`), so any screen opens without a server. Launch arguments pick the tab, the pushed screens, an
overlay or a sign-in step (see `Cordice/Demo/DemoMode.swift`). `scripts/screenshots.sh` takes every screen of
`scripts/screens.txt` in light and dark; the `Screenshots` workflow does it on each push to `main` and uploads
them as the `screens` artifact.

## Your own server

The app connects to `AppSettings.defaultServerURL` (`wss://gw.cordice.org/rpc`, with `fallbackServerURLs` as a
second route) in `Cordice/Core/AppSettings.swift`. To use another server:

- in a Debug build: on the sign-in screen, long-press the heading («Ваша почта») and enter the server's RPC URL,
  for example `ws://<your computer's IP>:8080/rpc`;
- in any build: change `defaultServerURL` and `fallbackServerURLs` in `AppSettings.swift`.

The server is [cordice-server](https://github.com/cordiceorg/cordice-server).

---

# Cordice для iOS — как собрать

SwiftUI, iOS 26+ (Liquid Glass), функциональный паритет с Android-приложением (`cordice-android`):
что совпадает и что ещё нет — в [PARITY.md](PARITY.md).

## Что нужно

- Mac на macOS 26 и **Xcode 26** (нужен SDK iOS 26: `glassEffect`, `GlassEffectContainer`,
  `.buttonStyle(.glass)`, `Tab(role: .search)`, `tabViewBottomAccessory`).
- Homebrew: `brew install protobuf xcodegen`
- Аккаунт Apple Developer (платный — для пушей и установки на устройство).
- iPhone с iOS 26 (на симуляторе нет пушей и камеры; звонки — частично).

## Сборка

```bash
cd cordice-ios
./scripts/gen-proto.sh          # Swift-код протокола из proto/cordice/v1 → Cordice/Generated (один раз и после смены .proto)
cp Config/Local.xcconfig.example Config/Local.xcconfig   # и вписать свой DEVELOPMENT_TEAM
xcodegen generate               # Cordice.xcodeproj из project.yml (проект не хранится в git)
open Cordice.xcodeproj
```

В Xcode: схема **Cordice** → своё устройство → Run. Зависимости (SwiftProtobuf 1.32.0,
LiveKit Swift SDK 2.x) Xcode скачает сам (Swift Package Manager).

`gen-proto.sh` при необходимости соберёт `protoc-gen-swift` ровно версии 1.32.0 (версии
генератора и библиотеки должны совпадать). После изменений схемы ещё:
`python3 scripts/gen-methods.py` (перегенерирует `RpcMethod.swift`).

## Подпись и идентификаторы

- Команда: `Config/Local.xcconfig` → `DEVELOPMENT_TEAM = ABCDE12345` (файл в .gitignore).
- Bundle ID: `org.cordice.app` (приложение), `org.cordice.app.kit` (фреймворк),
  `org.cordice.app.notifications` (расширение уведомлений). Если ID занят, поменяйте
  `bundleIdPrefix` и три `PRODUCT_BUNDLE_IDENTIFIER` в `project.yml`, затем `xcodegen generate`.
- Capabilities (прописаны в `project.yml` → entitlements/Info.plist, Xcode включит их для App ID
  при автоматической подписи):
  - **Push Notifications** (`aps-environment`: Debug — `development`, Release — `production`, само).
  - **Background Modes**: Remote notifications, Audio (звонок продолжается в фоне), Voice over IP
    (PushKit будит приложение для входящего звонка).
  - **PushKit / CallKit** — отдельной capability нет: VoIP-пуши идут с тем же `aps-environment`.
  - **Communication Notifications** (`com.apple.developer.usernotifications.communication`):
    фото и имя отправителя в пуше, как в Telegram (расширение донатит `INSendMessageIntent`).
    Без неё в provisioning profile подпись не пройдёт — либо включите её для App ID, либо уберите
    строку из `project.yml`: тогда уведомления показываются обычными «группа / автор / текст».
  - **Associated Domains**: `applinks:cordice.org` (ссылки cordice.org/@ник, /+код-приглашения).
    Если домен не настроен (файл apple-app-site-association на сервере, см. TestFlight и сервер ниже) —
    capability можно убрать, остальное работает.
- Разрешения (тексты на русском в `project.yml`): микрофон, камера (видеозвонки и видеосообщения),
  фото, контакты, локальная сеть. Манифест приватности —
  `Cordice/PrivacyInfo.xcprivacy`.

## TestFlight и сервер

Для своей сборки на устройство или в TestFlight нужен свой аккаунт Apple Developer: впишите команду в
`Config/Local.xcconfig` (пример — `Config/Local.xcconfig.example`) и смените Bundle ID в `project.yml`.
Для ссылок cordice.org (Associated Domains) сервер отдаёт `/.well-known/apple-app-site-association` с
вашим Team ID и Bundle ID.

## Рабочая папка

Репозитории Cordice кладутся рядом в одну папку (`cordice-protocol`, `cordice-server`, `cordice-web`,
`cordice-desktop`, `cordice-android`, `cordice-ios`, `cordice-crypto`, `cordice-developers`, `cordice-docs`).
Схема RPC лежит копией в `proto/` (из `cordice-protocol`, в той версии, на которой говорит приложение).

## License, contributing, security

- License: [AGPL-3.0-only](LICENSE). Third-party assets are listed in [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md).
- Contributions are welcome under the Developer Certificate of Origin (sign off your commits with `git commit -s`): see [CONTRIBUTING.md](https://github.com/cordiceorg/.github/blob/main/CONTRIBUTING.md).
- Report security problems privately, not in public issues: see [SECURITY.md](https://github.com/cordiceorg/.github/blob/main/SECURITY.md).
- The Cordice name and logo are not covered by the license; forks need a different name.
