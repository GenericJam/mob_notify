defmodule MobNotify do
  @moduledoc """
  Local and push notifications — the device half, extracted from mob core's
  `Mob.Notify` in Wave 2.

  Requires `:notifications` permission (request via `Mob.Permissions.request/2`).
  No `Info.plist` key needed on iOS for VISIBLE notifications. Silent APNs
  (which powers `mob_wake`) needs additional wiring — see the mob_wake and
  mob_push docs. Android 13+ (API 33) requires `POST_NOTIFICATIONS`,
  declared by this plugin's manifest.

  All notifications arrive via `handle_info` regardless of app state (foreground,
  background, or relaunched after being killed) as `{:notification, notif}`, a
  `Mob.Notification` map (mob > 0.9.7). Its `presentation` is `:foreground`
  when the notification arrived while the app was open (the banner still shows)
  and `:tap` when the user opened it, including the tap that launched the app,
  which arrives once, at the root screen after it mounts. It goes to the process
  that last called `register_push/1` (on iOS, also `schedule/2`) while it is
  alive, otherwise to the screen showing. On Android, `:foreground` arrivals
  of local notifications and taps while nothing is registered need the
  `NotificationReceiver` and `MainActivity` that mob_new 0.6.3 generates.
  Pushes arrive through the plugin's own `MobFirebaseService` and tray-tap
  handling, unless the app declares its own `FirebaseMessagingService`; see
  the README. Local-notification delivery plumbing (the iOS
  notification-center delegate, APNs token forwarding, launch-notification
  handoff) lives in mob CORE and the host templates.

  ## Which plugin do I actually want?

  The notify/push/wake/background quartet gets mixed up regularly.
  Four distinct concerns:

  | I want to…                                             | Plugin                                                            |
  |--------------------------------------------------------|-------------------------------------------------------------------|
  | **Schedule** a local notification / **register** for push (device-side) | **`mob_notify`** (this plugin) |
  | **Send** a push from my server                         | [`mob_push`](https://hexdocs.pm/mob_push) (server-side; no device code) |
  | Run a handler when the OS wakes my app via silent push | [`mob_wake`](https://hexdocs.pm/mob_wake) (device-side)           |
  | Keep my app alive while the user is on another screen  | [`mob_background`](https://hexdocs.pm/mob_background) (device-side) |

  * **`mob_notify` vs `mob_push`:** two ends of the same wire.
    `mob_notify` runs on the phone (notification permission itself is
    requested via core's `Mob.Permissions.request/2`),
    calls `registerForRemoteNotifications` (iOS) / FCM token registration
    (Android), and hands the resulting token to your code as
    `{:push_token, platform, token}` (on Android, a failed registration
    arrives as `{:push_token_error, :android, reason}` instead; see
    `register_push/1`). `mob_push` runs on your server,
    takes that token plus a payload map, and sends it via APNs HTTP/2
    or FCM v1. The wire contract between the two is pinned by shared
    fixtures in `test/fixtures/push_contract.exs`, vendored identically
    in both repos.
  * **`mob_notify` vs `mob_wake`:** `mob_notify` is the *user-visible*
    surface — schedule a banner, receive an ordinary push, register for
    push. `mob_wake` is the *silent* surface — the OS wakes a specific
    on-device handler with no user-facing UI. They pair at the token
    layer: `MobNotify.register_push/1` gets you the device token that
    `mob_push` needs to send a `mob_wake` payload.
  * **`mob_notify` vs `mob_background`:** `mob_background` keeps the
    app alive while the user is on another screen (silent-audio session
    on iOS, foreground service on Android). Different lifecycle,
    different entitlements. If your work only needs to run *when a push
    arrives*, use `mob_wake`; if it needs to run *continuously while
    backgrounded*, use `mob_background`.

  ## Local notifications

      MobNotify.schedule(socket,
        id:    "reminder_1",
        title: "Time to check in",
        body:  "Open the app to see today's updates",
        at:    ~U[2027-04-16 09:00:00Z],   # or delay_seconds: 60
        data:  %{screen: "reminders"}
      )

      MobNotify.cancel(socket, "reminder_1")

      def handle_info({:notification, %{presentation: :tap, id: id, data: data, source: :local}}, socket), do: ...

  ## Push notifications (pairs with the `mob_push` package on your server)

      # Call once after :notifications permission granted
      MobNotify.register_push(socket)

      def handle_info({:push_token, :ios,     token}, socket), do: ...
      def handle_info({:push_token, :android, token}, socket), do: ...
      # Android only: FCM gave no token (reasons: see register_push/1)
      def handle_info({:push_token_error, :android, reason}, socket), do: ...

      def handle_info({:notification, %{presentation: :tap, title: t, body: b, data: d, source: :push}}, socket), do: ...

      # Defining handle_info/2 replaces Mob.Screen's default catch-all, so keep one
      def handle_info(_message, socket), do: {:noreply, socket}

  `{:push_token_error, ...}` stays on the device: `test/fixtures/push_contract.exs`
  pins only the token shapes your server receives.

  `mob_push` is deliberately a SEPARATE package — it runs on your server (APNs
  HTTP/2 + FCM v1) with zero device/NIF code. The wire contract between the two
  is pinned by shared fixtures in `test/fixtures/push_contract.exs`, vendored
  identically in both repos.

  iOS: `UNUserNotificationCenter`. Android: `NotificationManager` + `AlarmManager` + FCM.
  """

  @doc """
  Schedule a local notification.

  Options:
    - `id:` (required) — string identifier, used to cancel the notification
    - `title:` (required) — notification title
    - `body:` (required) — notification body text
    - `at: %DateTime{}` — absolute trigger time (UTC)
    - `delay_seconds: integer` — trigger after N seconds (alternative to `at:`)
    - `data: %{}` — arbitrary map passed back in the `handle_info` payload
  """
  @spec schedule(Mob.Socket.t(), keyword()) :: Mob.Socket.t()
  def schedule(socket, opts) do
    :mob_notify_nif.notify_schedule(:json.encode(schedule_opts(opts)))
    socket
  end

  @doc """
  Build the option map passed to `notify_schedule/1`. Pure function exposed so
  tests can pin defaults + serialisation without going through the NIF.
  """
  @spec schedule_opts(keyword()) :: map()
  def schedule_opts(opts) do
    id = Keyword.fetch!(opts, :id)
    title = Keyword.fetch!(opts, :title)
    body = Keyword.fetch!(opts, :body)
    data = Keyword.get(opts, :data, %{})

    trigger_at =
      case opts[:at] do
        %DateTime{} = dt -> DateTime.to_unix(dt)
        nil -> DateTime.to_unix(DateTime.utc_now()) + (opts[:delay_seconds] || 0)
      end

    %{
      "id" => id,
      "title" => title,
      "body" => body,
      "trigger_at" => trigger_at,
      "data" => Map.new(data, fn {k, v} -> {to_string(k), v} end)
    }
  end

  @doc """
  Cancel a pending local notification by its id.
  Has no effect if the notification has already been delivered.
  """
  @spec cancel(Mob.Socket.t(), String.t()) :: Mob.Socket.t()
  def cancel(socket, id) do
    :mob_notify_nif.notify_cancel(id)
    socket
  end

  @doc """
  Register this device for push notifications.

  The device token arrives as `{:push_token, platform, token_string}` where
  `platform` is `:ios` or `:android`.

  Send this token to your server and use the `mob_push` library to send
  notifications to it.

  On Android, when FCM can't provide a token, the calling process gets
  `{:push_token_error, :android, reason}` instead, `reason` a binary:

    - an FCM error code, when the failure carries one: `"SERVICE_NOT_AVAILABLE"`
      (no network, or Google Play services unreachable; retry later),
      `"AUTHENTICATION_FAILED"`, `"MISSING_INSTANCEID_SERVICE"` (no Google Play
      services on the device), `"TOO_MANY_REGISTRATIONS"`, ...
    - otherwise the failure's exception class name, e.g. `"IOException"`, or
      `"firebase_token_fetch_failed"` when there is none
    - `"firebase_token_blank"` — FCM succeeded but returned no token
    - `"firebase_unavailable"` — Firebase isn't configured in the app (no
      `google-services` Gradle plugin / `google-services.json`; see the
      README's host requirements)

  On Android each `register_push/1` call delivers one token or one error,
  and the reason is also logged (tag `MobNotify`) with the exception. A fetch
  that mints a new token also counts as a token refresh, which can deliver
  `{:push_token, :android, token}` as well, even after an error. iOS sends no
  error message: a failed APNs registration is only logged by the host
  AppDelegate's `didFailToRegisterForRemoteNotificationsWithError:`.

  A screen that defines `handle_info/2` loses `Mob.Screen`'s default
  catch-all, so it must match `{:push_token_error, _, _}` (or keep a
  catch-all clause) or it crashes when registration fails on Android.
  """
  @spec register_push(Mob.Socket.t()) :: Mob.Socket.t()
  def register_push(socket) do
    :mob_notify_nif.notify_register_push()
    socket
  end
end
