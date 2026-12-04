# Changelog

All notable changes to **mob_notify** are documented here.

Format: [Keep a Changelog](https://keepachangelog.com/en/1.1.0/). Versioning: [SemVer](https://semver.org/spec/v2.0.0.html).

---

## [Unreleased]

## [0.3.1] - 2026-12-04

### Fixed

- **Android: the banner for a push that arrives while the app is in the
  foreground uses the app's notification icon and colour.** It reads the
  `com.google.firebase.messaging.default_notification_icon` and
  `default_notification_color` meta-data the app declares for FCM's own tray
  notifications, so it matches the app's default FCM icon and colour. Without
  that meta-data it keeps the system info icon, as before; a colour declared
  as a literal instead of a resource is left off.

## [0.3.0] - 2026-12-03

### Changed

- **Android: a failed push registration now sends
  `{:push_token_error, :android, reason}`** to the process that called
  `MobNotify.register_push/1`; before, it sent nothing. **Behaviour change:**
  a screen whose own `handle_info/2` matches only `{:push_token, ...}` (as the
  earlier examples did) has no clause for it and crashes with a
  `FunctionClauseError` when FCM fails, because defining `handle_info/2`
  replaces `Mob.Screen`'s catch-all. Match the new message or keep a
  catch-all clause. `reason` is FCM's error code when the failure carries one
  (`"SERVICE_NOT_AVAILABLE"`, `"AUTHENTICATION_FAILED"`, ...), else the
  exception's class name or `"firebase_token_fetch_failed"`;
  `"firebase_token_blank"` when FCM returns no token, and
  `"firebase_unavailable"` when the app has no Firebase configuration (this
  used to fail silently). The reason is also logged with the exception, tag
  `MobNotify`. iOS is unchanged: it sends no error message.
- **Android: a blank cached token is skipped.** `register_push/1` fetches a
  fresh token instead of delivering an empty one.

## [0.2.1] - 2026-10-09

### Added

- **On-device self-test** (MOB-418). `MobNotify.SelfTest` implements
  `Mob.Plugin.SelfTest` and is declared in the manifest as `selftest:`. It
  calls a new internal NIF, `:mob_notify_nif.notify_permission_status/0` (iOS:
  `UNUserNotificationCenter getNotificationSettings`; Android:
  `MobNotifyBridge.notify_permission_status()` →
  `NotificationManager.areNotificationsEnabled()`), which never prompts and
  posts nothing. A known authorization status passes (any of them: the answer
  is the proof); an unregistered bridge, a bridge with no Activity, a Kotlin
  query that threw, an iOS timeout, an unknown status or an unlinked NIF fail.
  The NIF is used only by the self-test; `MobNotify`'s public API is
  unchanged. Run it with `mix mob.selftest` from a host app (mob_dev 0.7.17).

### Changed

- **mob requirement is now `~> 0.9 and >= 0.9.15`** (was `~> 0.9.8`), for
  `Mob.Plugin.SelfTest`. This raises the floor and also allows mob 0.10+
  minors. `mob_version` in the manifest is now `~> 0.9` (was `~> 0.9.8`).

### Fixed

- **Android: an unregistered bridge no longer aborts the VM.**
  `notify_schedule/1`, `notify_cancel/1` and `notify_register_push/0`
  called into JNI with a null class / method id when
  `MobNotifyBridge.register()` never ran or a method-ID lookup failed; they
  now answer `{:error, :bridge_not_registered}`. `MobNotify.schedule/2`,
  `cancel/2` and `register_push/1` are unchanged (they ignore the return
  value). A failed method-ID lookup in `nativeRegister` now clears the
  pending `NoSuchMethodError` instead of letting it throw out of
  `register()` at bootstrap.
- **Android: a throwable from the Kotlin bridge no longer stays pending.**
  `notify_schedule/1`, `notify_cancel/1` and `notify_register_push/0` clear
  any exception thrown by `MobNotifyBridge` after the call. Before, it stayed
  pending on the scheduler thread and the next JNI call there was illegal.

## [0.2.0] - 2026-10-02

### Added

- **Android FCM receipt ships in the plugin** (MOB-327). The docs said the
  app's `MobFirebaseService` came from the mob_new template, which stopped
  generating it after 0.4.10, so a newer app received no foreground pushes
  and no token refreshes, and a tap on a push the system tray showed reached
  mob only when mob_push had added `mob_notification_json`. Now:
  - `io.mob.notify.MobFirebaseService` hands a push arriving in the
    foreground to mob as `{:notification, %{presentation: :foreground}}`
    (plus the banner Android doesn't show for a foreground app), a refreshed
    token as `{:push_token, :android, token}`, and `mob_wake_id` messages and
    tokens to mob_wake.
  - A tap on a push the system tray showed arrives as one
    `{:notification, %{presentation: :tap}}` on cold and warm launch, and
    when the app is already open and the user taps it in the shade, with the
    FCM message id and the message's data keys, from any sender.
  - The plugin manifest declares the service and the boot re-arm receiver
    through `android.manifest_application_snippets` (mob_dev >= 0.6.19), so
    they leave `host_requirements`. The service's intent filter has priority
    -1: an app that declares its own `FirebaseMessagingService` keeps it.
    Delete it to switch.
- Host tests compile `MobNotifyBridge.kt` with `kotlinc` against
  `android.jar` and decode its envelopes with `Mob.Notification.decode/1`
  (tag `:kotlin_host`). Locally they are excluded when the toolchain is
  missing; CI fetches org.json and requires them.

### Changed

Behaviour an existing Android app sees after upgrading (hence 0.2.0):

- **The host manifest gains two components** at every native build: the
  `io.mob.notify.MobFirebaseService` `<service>` and the
  `io.mob.notify.MobNotifyBootReceiver` `<receiver>`. Splicing them needs the
  host's mob_dev >= 0.6.19; an older mob_dev ignores
  `manifest_application_snippets`, and the app then receives no FCM through
  mob_notify and loses scheduled notifications on reboot unless it declares
  both itself.
- **mob_notify posts its own banners**: a push with a `notification` block
  that arrives while the app is open is shown through mob_notify's channel
  (or the sender's `channel_id` when the app created it).
- **`:foreground` and `:tap` arrive for messages from any FCM sender**, not
  only mob_push: the Firebase console, another backend, or a library that
  shares the app's Firebase project. Screens that match only on
  `{:notification, _}` now see those too.

## [0.1.4] - 2026-10-01

### Changed

- **Docs: the delivered `{:notification, notif}` shape** (MOB-315, MOB-316,
  MOB-178). The moduledoc, README and AGENTS.md describe mob's
  `Mob.Notification` map: `presentation: :foreground | :tap`, `action`, `source`,
  `id`, `title`, `body`, `data`; which process receives it; and that the tap
  that cold-launches the app arrives once. AGENTS.md no longer says Android
  delivery runs through `MobFirebaseService`, which mob_new no longer
  generates.
- **Upgrade step for apps with their own `MobFirebaseService`** (generated by
  mob_new 0.1.45–0.4.10): on mob 0.9.8 a foreground push it hands to
  `MobBridge.nativeDeliverNotification` without `presentation` arrives as
  `:tap`. Add `"presentation": "foreground"` to that JSON (both the
  `mob_notification_json` string and the object it builds). Android
  `:foreground` arrivals of local notifications need mob_new 0.6.3's
  templates.
- **Requires mob `~> 0.9.8`**, the release that delivers that shape on both
  platforms. On older mob, iOS sends the same unlabelled map for an arrival
  and a tap, and Android drops taps for a registered screen.

## [0.1.3] - 2026-09-30

### Added

- **iOS silent-APNs host requirements** (MOB-271). The manifest now declares
  two more host_requirements, printed on every native deploy: the host
  Info.plist needs `UIBackgroundModes` `"remote-notification"` (generated by
  mob_new ≥ 0.6.1), and the App ID needs the Push Notifications capability in
  the Apple Developer Portal with a regenerated provisioning profile. Without
  these, `MobNotify.register_push/1` never gets a device token.

### Changed

- **Re-signed with plugin envelope v2** (MOB-287). mob_dev 0.7.2+ verifies
  this signature before evaluating the manifest. mob_dev 0.7.0 / 0.7.1 can't
  read v2 signatures and report this release as `invalid signature` —
  upgrade the host app to `{:mob_dev, "~> 0.7.2", only: :dev, runtime: false}`.
- **Docs: "Which plugin do I actually want?"** A new moduledoc section
  compares mob_notify with mob_push, mob_wake and mob_background. It also
  clarifies that "no Info.plist key needed" applies only to visible
  notifications, because silent APNs needs extra wiring (MOB-271).

### Fixed

- **Manifest `mob_version` matches the actual mob dep** (MOB-81). The
  plugin's `priv/mob_plugin.exs` pinned `mob_version: "~> 0.6"` while
  `mix.exs` pulled `{:mob, "~> 0.7"}`. Once a consumer ran
  `Manifest.validate/1`, the version-gate check would refuse the plugin
  outright — the plugin as shipped worked in host builds because that
  gate isn't invoked on every load. Bumped to `"~> 0.7"` to match the
  runtime dep.

## [0.1.2] - 2026-06-25

### Added

- Android boot re-arm: persisted schedules are re-armed by
  `MobNotifyBootReceiver` on `BOOT_COMPLETED`. Declares
  `SCHEDULE_EXACT_ALARM` + `RECEIVE_BOOT_COMPLETED` and a new host
  `<receiver>` requirement.

### Fixed

- Android: `notify_schedule` falls back to an inexact alarm when
  `SCHEDULE_EXACT_ALARM` isn't granted (previously threw, so the schedule
  silently failed).

## [0.1.1] - 2026-06-16

### Changed
- Signed release: the published package now carries a verified Ed25519
  signature (shared mob first-party key, regenerated in CI on every
  release). Generated apps trust it via `config :mob, :trusted_plugins`,
  so it clears the plugin signature gate without `acknowledge_unsafe_plugins`.

## [0.1.0] - 2026-06-12

Initial release. Local and push notifications for Mob apps — the device half, pairs with the server-side `mob_push` package.

- `MobNotify.schedule/2`, `cancel/2`, and `register_push/1`; delivery rides mob core.
- Extracted from mob core in the 0.7.0 plugin-extraction wave.
- Requires `mob ~> 0.7`.
