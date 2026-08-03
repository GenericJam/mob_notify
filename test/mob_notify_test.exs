defmodule MobNotifyTest do
  use ExUnit.Case, async: true

  alias MobDev.Plugin.{Manifest, Validator}
  alias MobNotify.SelfTest

  @plugin_dir Path.expand("..", __DIR__)
  @contract Code.eval_file(Path.join(__DIR__, "fixtures/push_contract.exs")) |> elem(0)

  describe "plugin manifest" do
    setup do
      {:ok, manifest} = Manifest.load(@plugin_dir)
      %{manifest: manifest}
    end

    test "loads and validates clean (round-trips)", %{manifest: m} do
      assert {:ok, ^m} = Manifest.validate(m)
    end

    test "classifies as tier 1 (NIF plugin)", %{manifest: m} do
      assert Manifest.tier(m) == 1
    end

    test "passes the full pre-publish validator", %{manifest: m} do
      assert %{errors: []} = Validator.validate_plugin(m, @plugin_dir)
    end

    test "declares the cross-platform NIF pattern: one module, both platforms",
         %{manifest: m} do
      assert [ios, android] = m.nifs
      assert ios.module == :mob_notify_nif and ios.platform == :ios and ios.lang == :objc
      assert android.module == :mob_notify_nif and android.platform == :android
      assert android.lang == :zig
    end

    test "declares POST_NOTIFICATIONS + SCHEDULE_EXACT_ALARM + RECEIVE_BOOT_COMPLETED + the FCM client dep",
         %{manifest: m} do
      assert "android.permission.POST_NOTIFICATIONS" in m.android.permissions
      assert "android.permission.SCHEDULE_EXACT_ALARM" in m.android.permissions
      assert "android.permission.RECEIVE_BOOT_COMPLETED" in m.android.permissions
      assert Enum.any?(m.android.gradle_deps, &(&1 =~ "firebase-messaging"))
    end

    test "ships the Kotlin bridge the manifest references", %{manifest: m} do
      assert m.android.bridge_class == "io.mob.notify.MobNotifyBridge"
      assert File.exists?(Path.join(@plugin_dir, m.android.bridge_kt))
    end

    test "declares the self-test, which passes the validator without a warning", %{manifest: m} do
      assert m.selftest == MobNotify.SelfTest
      assert %{errors: [], warnings: warnings} = Validator.validate_plugin(m, @plugin_dir)
      refute Enum.any?(warnings, &(&1 =~ "selftest"))
    end
  end

  describe "MobNotify.SelfTest" do
    test "on a host with no native library linked it fails, naming the NIF, instead of raising" do
      assert {:fail, reason} = result = SelfTest.run(%{platform: :android, device: :emulator})
      assert reason =~ "mob_notify_nif is not linked"
      assert reason =~ "nif_not_loaded"
      assert Mob.Plugin.SelfTest.result?(result)
    end

    test "any authorization status the platform reports is a pass" do
      for status <- [:authorized, :denied, :not_determined, :provisional, :ephemeral] do
        assert :pass = result = SelfTest.classify({:ok, status})
        assert Mob.Plugin.SelfTest.result?(result)
      end
    end

    test "a bridge the bootstrap never registered, or never gave an Activity, fails" do
      assert {:fail, "Kotlin MobNotifyBridge not registered" <> _} =
               result = SelfTest.classify({:error, :bridge_not_registered})

      assert Mob.Plugin.SelfTest.result?(result)

      assert {:fail, "MobNotifyBridge has no Activity" <> _} =
               result = SelfTest.classify({:error, :no_activity})

      assert Mob.Plugin.SelfTest.result?(result)
    end

    test "a notification center that never answers fails" do
      assert {:fail, "UNUserNotificationCenter did not answer" <> _} =
               result = SelfTest.classify({:error, :timeout})

      assert Mob.Plugin.SelfTest.result?(result)
    end

    test "an unexpected answer fails, quoting it" do
      for answer <- [:ok, {:ok, :unknown}, {:error, :query_failed}, :error] do
        assert {:fail, reason} = result = SelfTest.classify(answer)
        assert reason =~ "notify_permission_status/0 returned #{inspect(answer)}"
        assert Mob.Plugin.SelfTest.result?(result)
      end
    end
  end

  describe "android exact-alarm guard (regression)" do
    # Android 12+ gates exact alarms behind SCHEDULE_EXACT_ALARM special access;
    # calling setExact* without it throws and the whole schedule silently failed.
    # The arm path must guard on canScheduleExactAlarms() and fall back to an
    # inexact alarm. The guard lives in the shared MobNotifySchedules object
    # (used by both the bridge and the boot receiver), declared in the same
    # bridge_kt file. Source-level because JNI/AlarmManager isn't exercisable
    # from mix test (see AGENTS.md).
    setup do
      {:ok, m} = Manifest.load(@plugin_dir)
      %{src: File.read!(Path.join(@plugin_dir, m.android.bridge_kt))}
    end

    test "guards setExact with canScheduleExactAlarms", %{src: src} do
      assert src =~ "canScheduleExactAlarms"
    end

    test "has an inexact fallback so a notification still fires without the grant", %{src: src} do
      assert src =~ "setAndAllowWhileIdle"
    end
  end

  describe "android boot re-arm (RECEIVE_BOOT_COMPLETED)" do
    # AlarmManager alarms are wiped on reboot, so scheduled notifications vanish.
    # notify_schedule persists the schedule and MobNotifyBootReceiver re-arms
    # still-future entries on ACTION_BOOT_COMPLETED. The shared logic lives in the
    # MobNotifySchedules object so the bridge and the receiver arm identically.
    # Everything is declared in the one bridge_kt file (mob_dev copies + signs
    # exactly that path — sibling .kt files wouldn't be compiled/signed). Source-
    # level because JNI/AlarmManager isn't exercisable from mix test.
    setup do
      {:ok, m} = Manifest.load(@plugin_dir)
      %{src: File.read!(Path.join(@plugin_dir, m.android.bridge_kt))}
    end

    test "ships the boot receiver as a BroadcastReceiver in io.mob.notify", %{src: src} do
      assert src =~ "package io.mob.notify"
      assert src =~ "class MobNotifyBootReceiver"
      assert src =~ "BroadcastReceiver"
    end

    test "the boot receiver re-arms on BOOT_COMPLETED", %{src: src} do
      assert src =~ "ACTION_BOOT_COMPLETED"
      assert src =~ "rearmAll"
    end

    test "notify_schedule persists the schedule (so a reboot can re-arm)", %{src: src} do
      # The bridge delegates persistence to the shared object, which writes the
      # schedule (keyed by id) to SharedPreferences.
      assert src =~ "MobNotifySchedules.schedule"
      assert src =~ "getSharedPreferences"
      assert src =~ "trigger_at_ms"
    end

    test "the shared object is used by both the bridge and the boot path", %{src: src} do
      assert src =~ "object MobNotifySchedules"
      # The re-arm reuses the same exact-alarm guard + inexact fallback.
      assert src =~ "canScheduleExactAlarms"
      assert src =~ "setAndAllowWhileIdle"
      # Past-due entries are skipped on re-arm.
      assert src =~ "System.currentTimeMillis"
      # The boot receiver calls into the shared object.
      assert src =~ "MobNotifySchedules.rearmAll"
    end
  end

  describe "android push-token registration delivery" do
    # Firebase APIs and JNI are unavailable to host-side ExUnit, so pin the
    # plugin-owned Kotlin/Zig contract that the native host build compiles.
    setup do
      {:ok, manifest} = Manifest.load(@plugin_dir)

      %{
        kotlin: File.read!(Path.join(@plugin_dir, manifest.android.bridge_kt)),
        zig: File.read!(Path.join(@plugin_dir, "priv/native/jni/mob_notify_nif.zig"))
      }
    end

    test "uses a plugin-owned error thunk with no host-package reference", %{kotlin: kotlin} do
      assert kotlin =~
               "external fun nativeDeliverNotifyPushTokenError(pid: Long, reason: String)"

      assert kotlin =~ "nativeDeliverNotifyPushTokenError(pid, reason)"
      refute kotlin =~ "com.example."
      refute kotlin =~ "MobBridge.nativeDeliverAtom3"
    end

    test "delivers valid cached tokens and reports blank cached tokens", %{kotlin: kotlin} do
      assert kotlin =~ "if (cached.isNotBlank())"
      assert kotlin =~ "nativeDeliverNotifyPushToken(pid, cached)"
      assert kotlin =~ ~s|deliverPushTokenError(pid, "cached_token_blank")|
    end

    test "delivers valid Firebase tokens and reports blank or failed fetches", %{kotlin: kotlin} do
      assert kotlin =~ "if (!token.isNullOrBlank())"
      assert kotlin =~ "nativeDeliverNotifyPushToken(pid, token)"
      assert kotlin =~ ~s|deliverPushTokenError(pid, "firebase_token_blank")|
      assert kotlin =~ "task.exception?.javaClass?.simpleName"
      assert kotlin =~ ~s("firebase_token_fetch_failed")
      assert kotlin =~ "deliverPushTokenError(pid, reason)"
    end

    test "the JNI error thunk sends the exact three-element BEAM message", %{zig: zig} do
      assert [thunk] =
               Regex.run(
                 ~r/export fn Java_io_mob_notify_MobNotifyBridge_nativeDeliverNotifyPushTokenError\([\s\S]*?\n\}/,
                 zig
               )

      assert thunk =~ ~s|erts.atom(env, "push_token_error")|
      assert thunk =~ ~s|erts.atom(env, "android")|
      assert thunk =~ "erts.enif_make_binary(env, &reason_bin)"
      assert thunk =~ "erts.enif_send(null, &pid, env, msg)"

      assert Regex.match?(
               ~r/push_token_error[\s\S]*android[\s\S]*enif_make_binary/,
               thunk
             )
    end
  end

  describe "NIF stub agreement" do
    # Guards the .erl stub / manifest, not app code — VacuousTest can't see that.
    # credo:disable-for-next-line Jump.CredoChecks.VacuousTest
    test "the manifest NIF module is the shipped .erl stub and loads on the host" do
      assert Code.ensure_loaded?(:mob_notify_nif)
    end

    # Guards the .erl stub / manifest, not app code — VacuousTest can't see that.
    # credo:disable-for-next-line Jump.CredoChecks.VacuousTest
    test "every NIF the public API calls is exported by the stub at the right arity" do
      exports = :mob_notify_nif.module_info(:exports)

      for fa <- [
            notify_schedule: 1,
            notify_cancel: 1,
            notify_register_push: 0,
            notify_permission_status: 0
          ] do
        assert fa in exports, "#{inspect(fa)} missing from mob_notify_nif exports"
      end
    end

    # A stub export that a platform's NIF table lacks is nif_not_loaded on that
    # platform's device: both native tables must register exactly the stub's NIFs.
    # Guards the native sources, not app code — VacuousTest can't see that.
    # credo:disable-for-next-line Jump.CredoChecks.VacuousTest
    test "the iOS and Android NIF tables register exactly the stub's NIFs" do
      stub =
        (:mob_notify_nif.module_info(:exports) -- [init: 0, module_info: 0, module_info: 1])
        |> Enum.sort()

      ios = File.read!(Path.join(@plugin_dir, "priv/native/ios/mob_notify_nif.m"))
      zig = File.read!(Path.join(@plugin_dir, "priv/native/jni/mob_notify_nif.zig"))

      ios_table =
        for [_, name, arity] <- Regex.scan(~r/\{"(\w+)",\s*(\d+),\s*nif_\w+,/, ios),
            do: {String.to_atom(name), String.to_integer(arity)}

      zig_table =
        for [_, name, arity] <- Regex.scan(~r/\.name = "(\w+)", \.arity = (\d+)/, zig),
            do: {String.to_atom(name), String.to_integer(arity)}

      assert Enum.sort(ios_table) == stub
      assert Enum.sort(zig_table) == stub
    end

    # nativeRegister looks each bridge method up by name + JNI signature; a
    # mismatch leaves the id null and the NIF answers bridge_not_registered on
    # device. Every lookup must match a @JvmStatic Kotlin method's types.
    # Guards the native sources, not app code — VacuousTest can't see that.
    # credo:disable-for-next-line Jump.CredoChecks.VacuousTest
    test "every zig method-ID lookup matches a @JvmStatic Kotlin bridge method" do
      zig = File.read!(Path.join(@plugin_dir, "priv/native/jni/mob_notify_nif.zig"))
      kt = File.read!(Path.join(@plugin_dir, "priv/native/android/MobNotifyBridge.kt"))

      lookups = Regex.scan(~r/lookupStatic\(jenv, cls, "(\w+)", "\(([^)]*)\)(\w)"\)/, zig)
      assert [_, _, _, _] = lookups

      jni_type = fn
        "J" -> "Long"
        "I" -> "Int"
        "Ljava/lang/String;" -> "String"
      end

      for [_, name, args, ret] <- lookups do
        arg_types = for [t] <- Regex.scan(~r/J|I|L[^;]+;/, args), do: jni_type.(t)

        assert [_, params, kt_ret] =
                 Regex.run(~r/@JvmStatic\s+fun #{name}\(([^)]*)\)(: \w+|)/, kt),
               "no @JvmStatic fun #{name} in MobNotifyBridge.kt"

        kt_types = for [_, t] <- Regex.scan(~r/\w+: (\w+)/, params), do: t
        assert kt_types == arg_types, "#{name}: Kotlin params #{inspect(kt_types)}"
        assert kt_ret == if(ret == "V", do: "", else: ": " <> jni_type.(ret))
      end
    end

    # Guards the .erl stub / manifest, not app code — VacuousTest can't see that.
    # credo:disable-for-next-line Jump.CredoChecks.VacuousTest
    test "host (no native linked) falls back to nif_not_loaded, not a load crash" do
      assert_raise ErlangError, ~r/nif_not_loaded/, fn ->
        :mob_notify_nif.notify_register_push()
      end
    end
  end

  describe "schedule_opts/1 (parity with old Mob.Notify)" do
    test "builds the exact JSON shape core's nif_notify_schedule consumes" do
      opts = MobNotify.schedule_opts(id: "r1", title: "T", body: "B", delay_seconds: 60)

      assert %{"id" => "r1", "title" => "T", "body" => "B", "data" => %{}} = opts
      assert is_integer(opts["trigger_at"])
      assert opts["trigger_at"] > DateTime.to_unix(DateTime.utc_now())
    end

    test "at: takes precedence and data keys are stringified" do
      at = ~U[2030-01-01 00:00:00Z]
      opts = MobNotify.schedule_opts(id: "r", title: "t", body: "b", at: at, data: %{screen: "x"})

      assert opts["trigger_at"] == DateTime.to_unix(at)
      assert opts["data"] == %{"screen" => "x"}
    end

    test "missing required keys raise" do
      assert_raise KeyError, fn -> MobNotify.schedule_opts(title: "t", body: "b") end
    end
  end

  describe "push contract (vendored fixture, shared with mob_push)" do
    test "registration message shapes are what core's native side delivers" do
      assert [{:push_token, :ios, ios_tok}, {:push_token, :android, android_tok}] =
               @contract.push_token_messages

      assert is_binary(ios_tok) and is_binary(android_tok)
    end

    test "the Android push envelope decodes to the documented handle_info shape" do
      decoded = @contract.mob_notification_decoded

      assert {:notification, promised} = @contract.device_push_notification
      assert decoded["title"] == promised.title
      assert decoded["body"] == promised.body
      assert decoded["source"] == "push" and promised.source == :push
      assert decoded["data"] == promised.data
    end

    test "the known iOS source-drift is still open (delete this when Stage 1b/2 fixes it)" do
      # ios/mob_nif.m's delegate hardcodes source "local" + omits title/body;
      # the contract documents the Android envelope as the promise. When the
      # native pass aligns iOS, flip the fixture's :known_drift to :resolved
      # in BOTH repos and update device_local/push shapes accordingly.
      assert @contract.known_drift == :ios_delegate_hardcodes_local_source
    end
  end

  describe "public API surface (extraction parity with old Mob.Notify)" do
    test "exports the full extracted surface" do
      exports = MobNotify.__info__(:functions)

      for fa <- [schedule: 2, cancel: 2, register_push: 1, schedule_opts: 1] do
        assert fa in exports, "#{inspect(fa)} missing from MobNotify"
      end
    end
  end
end
