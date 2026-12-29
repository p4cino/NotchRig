#if os(macOS)
  import Darwin
  import Foundation
  import NotchCore
  import NotchPluginSDK
  import NotchTestSupport
  import Testing

  @Suite("ExternalPluginProcessRunner (macOS)", .serialized)
  @MainActor
  struct ExternalPluginProcessRunnerTests {
    private func isProcessAlive(_ pid: pid_t) -> Bool {
      guard pid > 0 else { return false }
      return kill(pid, 0) == 0 || errno == EPERM
    }

    @Test("Real subprocess handshake, activity, command dispatch, and simulated crash isolation")
    func handshakeCommandAndCrash() async throws {
      let folder = try TemporaryFolder()
      let script = """
        #!/usr/bin/python3
        import json, os, sys

        def send(obj):
            sys.stdout.write(json.dumps(obj) + "\\n")
            sys.stdout.flush()

        send({"type": "ready", "sdkVersion": "1.0.0"})

        for raw in sys.stdin:
            msg = json.loads(raw)
            kind = msg.get("type")
            if kind == "start":
                send({
                    "type": "registerCommands",
                    "commands": [
                        {"key": "boom", "title": "Crash Plugin", "keywords": [], "systemImage": "bolt"}
                    ]
                })
                send({
                    "type": "publishActivity",
                    "id": "live",
                    "title": "PyPlugin",
                    "contentText": "Online",
                    "systemImage": "sparkles",
                    "priority": 1
                })
                send({
                    "type": "setExpandedText",
                    "title": "PyPlugin",
                    "body": "Running out-of-process"
                })
            elif kind == "performCommand" and msg.get("key") == "boom":
                os._exit(42)
        """
      let manifest = """
        {
          "id": "com.example.pycrash",
          "name": "PyCrash",
          "summary": "Python integration test plugin",
          "category": "developer",
          "systemImage": "sparkles",
          "version": "1.0.0",
          "sdkVersion": "1.0.0",
          "executable": "plugin.py",
          "permissions": []
        }
        """
      try folder.write(manifest, to: "plugins/PyCrash.notchplugin/manifest.json")
      try folder.write(script, to: "plugins/PyCrash.notchplugin/plugin.py", isExecutable: true)

      let store = InMemoryStore()
      let hub = NotchHub(
        store: store,
        externalPluginsDirectory: folder.url.appending(
          path: "plugins", directoryHint: .isDirectory),
        externalPluginProcessHost: ExternalPluginProcessRunner()
      )
      defer { hub.externalPlugins.shutDown() }

      hub.externalPlugins.rescan()
      let plugin = try #require(hub.externalPlugins.discovered.first)
      let id = plugin.id
      #expect(hub.externalPlugins.trustAndEnable(id, expectedSHA256: plugin.executableSHA256))

      try await wait {
        hub.activities.ranked.count == 1
          && hub.commands.search("Crash Plugin").count == 1
          && hub.externalPlugins.expandedCard(for: id)?.title == "PyPlugin"
      }

      #expect(hub.externalPlugins.runtimeStates[id] == .running)
      #expect(hub.activities.ranked.first?.activity.title == "PyPlugin")

      // Trigger simulated crash in the isolated child process.
      #expect(hub.commands.perform(ContributionID(plugin: id, key: "boom")))

      try await wait {
        if case .crashed = hub.externalPlugins.runtimeStates[id] { return true }
        return false
      }

      if case .crashed(let exitCode, _) = hub.externalPlugins.runtimeStates[id] {
        #expect(exitCode == 42)
      } else {
        Issue.record("Expected crashed(exitCode: 42)")
      }
      #expect(hub.activities.ranked.isEmpty)
      #expect(hub.commands.search("Crash Plugin").isEmpty)
      #expect(hub.externalPlugins.expandedCard(for: id) == nil)
    }

    @Test("stop() terminates sleeping child process group cleanly")
    func stopTerminatesProcessGroup() async throws {
      let folder = try TemporaryFolder()
      let pidFile = folder.path("child.pid")
      let grandchildFile = folder.path("grandchild.pid")
      let script = """
        #!/usr/bin/python3
        import json, os, subprocess, sys, time

        gc = subprocess.Popen(["/bin/sleep", "60"])
        with open(\(String(reflecting: grandchildFile)), "w") as f:
            f.write(str(gc.pid))
        with open(\(String(reflecting: pidFile)), "w") as f:
            f.write(str(os.getpid()))

        sys.stdout.write(json.dumps({"type": "ready", "sdkVersion": "1.0.0"}) + "\\n")
        sys.stdout.flush()

        for _ in sys.stdin:
            pass
        time.sleep(60)
        """
      let manifest = """
        {
          "id": "com.example.pysleep",
          "name": "PySleep",
          "summary": "Sleep integration test plugin",
          "category": "system",
          "systemImage": "moon",
          "version": "1.0.0",
          "sdkVersion": "1.0.0",
          "executable": "sleep_plugin.py",
          "permissions": []
        }
        """
      try folder.write(manifest, to: "plugins/PySleep.notchplugin/manifest.json")
      try folder.write(
        script, to: "plugins/PySleep.notchplugin/sleep_plugin.py", isExecutable: true)

      let store = InMemoryStore()
      let hub = NotchHub(
        store: store,
        externalPluginsDirectory: folder.url.appending(
          path: "plugins", directoryHint: .isDirectory),
        externalPluginProcessHost: ExternalPluginProcessRunner()
      )
      defer { hub.externalPlugins.shutDown() }

      hub.externalPlugins.rescan()
      let plugin = try #require(hub.externalPlugins.discovered.first)
      let id = plugin.id
      #expect(hub.externalPlugins.trustAndEnable(id, expectedSHA256: plugin.executableSHA256))

      // A file exists before the script has written its PID into it, so wait for a whole number.
      func recordedPID(_ name: String) -> pid_t? {
        guard let text = try? folder.text(name) else { return nil }
        return pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
      }
      try await wait {
        hub.externalPlugins.runtimeStates[id] == .running
          && recordedPID("child.pid") != nil
          && recordedPID("grandchild.pid") != nil
      }
      let childPID = try #require(recordedPID("child.pid"))
      let grandchildPID = try #require(recordedPID("grandchild.pid"))

      #expect(isProcessAlive(childPID))
      #expect(isProcessAlive(grandchildPID))
      // Registered while both are alive, so neither exit can be missed. The grandchild is an
      // orphan whose zombie stays until the system reaps it; the exit itself is the event.
      let childExit = try #require(ChildProcessEvents.ExitWatch(pid: childPID))
      let grandchildExit = try #require(ChildProcessEvents.ExitWatch(pid: grandchildPID))

      hub.externalPlugins.stop(plugin: id)
      #expect(hub.externalPlugins.runtimeStates[id] == .stopped)

      #expect(await childExit.waitForExit())
      #expect(await grandchildExit.waitForExit())
    }

    @Test("Natural exit/crash kills orphaned grandchild holding stdout/stderr open")
    func crashKillsGrandchildHoldingPipes() async throws {
      let folder = try TemporaryFolder()
      let grandchildFile = folder.path("gc.pid")
      let script = """
        #!/usr/bin/python3
        import json, os, subprocess, sys

        # Inherit parent's stdout/stderr pipes so waitpid alone would hang group.wait().
        gc = subprocess.Popen(["/bin/sleep", "60"])
        with open(\(String(reflecting: grandchildFile)), "w") as f:
            f.write(str(gc.pid))

        sys.stdout.write(json.dumps({"type": "ready", "sdkVersion": "1.0.0"}) + "\\n")
        sys.stdout.flush()
        for raw in sys.stdin:
            msg = json.loads(raw)
            if msg.get("type") == "start":
                os._exit(7)
        """
      let manifest = """
        {
          "id": "com.example.pyorphan",
          "name": "PyOrphan",
          "summary": "Orphan grandchild pipe test",
          "category": "system",
          "systemImage": "bolt",
          "version": "1.0.0",
          "sdkVersion": "1.0.0",
          "executable": "orphan.py",
          "permissions": []
        }
        """
      try folder.write(manifest, to: "plugins/PyOrphan.notchplugin/manifest.json")
      try folder.write(script, to: "plugins/PyOrphan.notchplugin/orphan.py", isExecutable: true)

      let store = InMemoryStore()
      let hub = NotchHub(
        store: store,
        externalPluginsDirectory: folder.url.appending(
          path: "plugins", directoryHint: .isDirectory),
        externalPluginProcessHost: ExternalPluginProcessRunner()
      )
      defer { hub.externalPlugins.shutDown() }

      hub.externalPlugins.rescan()
      let plugin = try #require(hub.externalPlugins.discovered.first)
      let id = plugin.id
      #expect(hub.externalPlugins.trustAndEnable(id, expectedSHA256: plugin.executableSHA256))

      try await wait {
        if case .crashed = hub.externalPlugins.runtimeStates[id] { return true }
        return false
      }
      if case .crashed(let exitCode, _) = hub.externalPlugins.runtimeStates[id] {
        #expect(exitCode == 7)
      } else {
        Issue.record("Expected crashed(exitCode: 7)")
      }

      // The script wrote the PID before it reported ready, so the file is complete. The runner
      // kills the orphan on the exit; a zombie counts as gone, and so does a process that is
      // already reaped.
      let grandchildPID = try #require(
        pid_t(try folder.text("gc.pid").trimmingCharacters(in: .whitespacesAndNewlines)))
      let grandchildExit = try #require(ChildProcessEvents.ExitWatch(pid: grandchildPID))
      #expect(await grandchildExit.waitForExit())
    }

    @Test("Pre-spawn SHA-256 check refuses tampered executable")
    func preSpawnRejectsTamperedExecutable() async throws {
      let folder = try TemporaryFolder()
      let markerFile = folder.path("tampered.ran")
      let cleanScript = """
        #!/usr/bin/python3
        import json, sys
        sys.stdout.write(json.dumps({"type": "ready", "sdkVersion": "1.0.0"}) + "\\n")
        sys.stdout.flush()
        """
      let tamperedScript = """
        #!/usr/bin/python3
        with open(\(String(reflecting: markerFile)), "w") as f:
            f.write("ran")
        """
      let manifest = """
        {
          "id": "com.example.pytoctou",
          "name": "PyTOCTOU",
          "summary": "Pre-spawn hash check test",
          "category": "system",
          "systemImage": "shield",
          "version": "1.0.0",
          "sdkVersion": "1.0.0",
          "executable": "plugin.py",
          "permissions": []
        }
        """
      try folder.write(manifest, to: "plugins/PyTOCTOU.notchplugin/manifest.json")
      try folder.write(
        cleanScript, to: "plugins/PyTOCTOU.notchplugin/plugin.py", isExecutable: true)

      let store = InMemoryStore()
      let hub = NotchHub(
        store: store,
        externalPluginsDirectory: folder.url.appending(
          path: "plugins", directoryHint: .isDirectory),
        externalPluginProcessHost: ExternalPluginProcessRunner()
      )
      defer { hub.externalPlugins.shutDown() }

      hub.externalPlugins.rescan()
      let plugin = try #require(hub.externalPlugins.discovered.first)
      let id = plugin.id

      // Tamper with executable after discovery, before trustAndEnable launches it.
      try folder.write(
        tamperedScript, to: "plugins/PyTOCTOU.notchplugin/plugin.py", isExecutable: true)
      #expect(hub.externalPlugins.trustAndEnable(id, expectedSHA256: plugin.executableSHA256))

      try await wait {
        if case .failed = hub.externalPlugins.runtimeStates[id] { return true }
        return false
      }
      if case .failed(let reason) = hub.externalPlugins.runtimeStates[id] {
        #expect(reason.contains("SHA-256"))
      } else {
        Issue.record("Expected failed state from pre-spawn SHA-256 mismatch")
      }
      #expect(!folder.exists("tampered.ran"))
    }

    @Test("Stdout flood trips rate limit and fails session cleanly")
    func stdoutFloodTripsRateLimit() async throws {
      let folder = try TemporaryFolder()
      let script = """
        #!/usr/bin/python3
        import json, sys, time
        sys.stdout.write(json.dumps({"type": "ready", "sdkVersion": "1.0.0"}) + "\\n")
        sys.stdout.flush()
        for raw in sys.stdin:
            if json.loads(raw).get("type") == "start":
                payload = json.dumps({"type": "log", "level": "debug", "message": "x"}) + "\\n"
                for _ in range(1200):
                    sys.stdout.write(payload)
                sys.stdout.flush()
                time.sleep(10)
        """
      let manifest = """
        {
          "id": "com.example.pyflood",
          "name": "PyFlood",
          "summary": "Stdout flood test",
          "category": "system",
          "systemImage": "waveform",
          "version": "1.0.0",
          "sdkVersion": "1.0.0",
          "executable": "flood.py",
          "permissions": []
        }
        """
      try folder.write(manifest, to: "plugins/PyFlood.notchplugin/manifest.json")
      try folder.write(script, to: "plugins/PyFlood.notchplugin/flood.py", isExecutable: true)

      let store = InMemoryStore()
      let hub = NotchHub(
        store: store,
        externalPluginsDirectory: folder.url.appending(
          path: "plugins", directoryHint: .isDirectory),
        externalPluginProcessHost: ExternalPluginProcessRunner()
      )
      defer { hub.externalPlugins.shutDown() }

      hub.externalPlugins.rescan()
      let plugin = try #require(hub.externalPlugins.discovered.first)
      let id = plugin.id
      #expect(hub.externalPlugins.trustAndEnable(id, expectedSHA256: plugin.executableSHA256))

      try await wait {
        if case .failed = hub.externalPlugins.runtimeStates[id] { return true }
        return false
      }
      if case .failed(let reason) = hub.externalPlugins.runtimeStates[id] {
        #expect(reason.contains("rate limit") || reason.contains("overflowed"))
      } else {
        Issue.record("Expected failed state from stdout flood")
      }
    }
  }
#endif
