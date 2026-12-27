#if os(macOS)
  import Darwin
  import Foundation
  import NotchCore
  import NotchPluginSDK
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
      let id = PluginID("com.example.pycrash")
      hub.externalPlugins.trustAndEnable(id)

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
      let id = PluginID("com.example.pysleep")
      hub.externalPlugins.trustAndEnable(id)

      try await wait {
        hub.externalPlugins.runtimeStates[id] == .running
          && folder.exists("child.pid")
          && folder.exists("grandchild.pid")
      }

      let childPID = pid_t(
        try folder.text("child.pid").trimmingCharacters(in: .whitespacesAndNewlines))!
      let grandchildPID = pid_t(
        try folder.text("grandchild.pid").trimmingCharacters(in: .whitespacesAndNewlines))!

      #expect(isProcessAlive(childPID))
      #expect(isProcessAlive(grandchildPID))

      hub.externalPlugins.stop(plugin: id)
      #expect(hub.externalPlugins.runtimeStates[id] == .stopped)

      try await wait {
        !isProcessAlive(childPID) && !isProcessAlive(grandchildPID)
      }
      #expect(!isProcessAlive(childPID))
      #expect(!isProcessAlive(grandchildPID))
    }
  }
#endif
