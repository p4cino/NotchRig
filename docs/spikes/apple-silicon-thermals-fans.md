# Technical Spike: Apple Silicon Temperatures & Fan RPM (`PLG-SYS-02`)

- **Backlog ID:** `PLG-SYS-02` (`BACKLOG.md` E7: *"Spike: temperatury i wentylatory. Czujniki Apple Silicon są nieudokumentowane"*)
- **Date:** `2026-12-29` (`2026-12-29T08:13:55Z`)
- **Status:** Complete — **Verdict: NO-GO** for built-in die temperatures & fan RPM; **Scoped GO** for event-driven `ProcessInfo.processInfo.thermalState`; external `.notchplugin` escape hatch documented
- **Production Code Changes:** None (pure Markdown RFC)
- **Measured Environment:**
  - Hardware: `Mac17,8` — MacBook Pro, `Apple M5 Pro`, 18 cores (6 Super and 12 Performance), 48 GB RAM (`Z1MZ001JZZE/A`)
  - OS: `macOS 27.3.1` (`BuildVersion 26C91`), `arm64`
  - Toolchain: `Xcode 27.3` (`Build version 27C47`), `Apple Swift 6.4.4` (`swiftlang-6.4.4.3.6 clang-2100.5.3.3`), target `arm64-apple-macosx27.3.0`
  - SDK: `MacOSX.sdk` (`CanonicalName: macosx27.3`, `Version: 27.3`, `DefaultDeploymentTarget: 27.3`)
  - Baseline commit: `origin/main` (`933bf91`)

---

## 1. Executive Summary & Decision

### Verdict Summary

| Capability | Verdict | Rationale |
| --- | --- | --- |
| CPU/GPU die temperatures & fan RPM via `AppleSMC` / undocumented `IOHIDEventSystemClient` event APIs / `sudo powermetrics` in the default built-in plugin set | **NO-GO** | Zero public Swift/C APIs exist for die temperatures or fan RPM. Every working path relies on undocumented kernel user clients, private symbols omitted from public headers, or root privileges (`powermetrics` exits `1` without superuser rights). Breaks Notch Hub's zero-privilege, public-API, low-maintenance built-in plugin posture. |
| Event-driven thermal state via `ProcessInfo.processInfo.thermalState` + `ProcessInfo.thermalStateDidChangeNotification` | **Scoped GO** | Public Foundation API (`macOS 10.10.3+`), zero permissions, zero entitlements, zero polling (`0.0%` idle CPU), works uniformly across fanless MacBook Air, active-cooled MacBook Pro, and battery-less desktop Macs. Coarse qualitative state (`nominal` / `fair` / `serious` / `critical`) rather than `°C` or RPM — UI must label it honestly. |
| Optional `AppleSmartBattery` battery temperature (`Temperature` / `VirtualTemperature`) | **Deferred (not recommended for v1)** | Battery pack temperature is **not** CPU/GPU die temperature, `ioreg` key schema is not a formal Swift API contract, battery-less Macs (Mac mini/Studio/Pro) lack it entirely, and **on this `Mac17,8` / `macOS 27.3.1` host both `Temperature` and `VirtualTemperature` (and `kIOPSTemperatureKey`) are absent at runtime**. Only consider later as an optional, strictly defensive, honestly labeled `"Battery temperature"` fallback if observed and verified on target hardware. |
| Power-user privileged or undocumented sensor monitoring via external `.notchplugin` | **Escape hatch (out of scope for core)** | Community or personal tools can ship as user-installed, out-of-process `.notchplugin` bundles approved explicitly via SHA-256 trust pinning (`docs/EXTERNAL_PLUGINS.md`). This isolates crash risk and keeps undocumented/privileged code completely out of Notch Hub's default binary, entitlements, and sandbox story. |

> **Core design principle (consistent with `PLG-COMM-02` / `docs/spikes/notifications-inline-reply.md` and `PluginSystemMonitor`):** Built-in plugins ship only public, documented, unprivileged APIs with honest UX disclosures. Neither `AppleSMC` probing nor `sudo powermetrics` belongs in the default Notch Hub binary.

---

## 2. Live Read-Only Probes & Reproducible Evidence

All probes ran unprivileged on `2026-12-29T08:13:55Z` with **no `sudo`**, **no SIP changes**, **no private-API calls or binary probing**, **no TCC prompts**, **no persistent installs**, and **no temporary files created inside the repository**.

### 2.1 Reproducible Command Table

| # | Area | Command | Purpose |
| --- | --- | --- | --- |
| P1 | Host & OS | `date -u "+%Y-%m-%dT%H:%M:%SZ" && sw_vers && sysctl -n hw.model && sysctl -n machdep.cpu.brand_string && system_profiler SPHardwareDataType \| grep -E "Model Name\|Model Identifier\|Model Number\|Chip\|Total Number of Cores\|Memory"` | Capture exact timestamp, hardware identifier, chip, and OS build. |
| P2 | Toolchain & SDK | `xcodebuild -version && swift --version && xcrun --show-sdk-path && plutil -p "$(xcrun --show-sdk-path)/SDKSettings.plist" \| grep -E '"(CanonicalName\|DisplayName\|Version\|DefaultDeploymentTarget)"'` | Confirm Xcode, Swift, and `MacOSX.sdk` versions. |
| P3 | SDK header audit | `ls "$SDK/System/Library/Frameworks/IOKit.framework/Headers"` (+ `/hid`, `/hidsystem`), `find "$SDK/System/Library/Frameworks" -maxdepth 4 \( -iname "*AppleSMC*" -o -iname "*IOHIDEventSystem*" -o -iname "*SMCLib*" -o -iname "*thermal*" \)`, and `grep -rnE "IOHIDEventType\|kIOHIDEventTypeTemperature\|IOHIDEventSystemClientCreate\|IOHIDServiceClientCopyEvent\|AppleSMC" "$SDK/System/Library/Frameworks/IOKit.framework/Versions/A/Headers"` | Verify which headers and declarations are actually public vs absent (using `Versions/A/Headers` so symlinked `Headers` is traversed). |
| P4 | Public thermal APIs (headers + live) | Read `NSProcessInfo.h`, `Foundation.apinotes`, `IOPMLib.h`, `IOPM.h`, `IOReturn.h`, `IOPSKeys.h`, `libkern/OSThermalNotification.h`; run read-only `swift -e` calling `ProcessInfo.processInfo.thermalState`, `IOPMCopyCPUPowerStatus`, `IOPMGetThermalWarningLevel`, `IOPSCopyPowerSourcesInfo`, and `notify_register_check` / `notify_get_state`; run `pmset -g therm` and `pmset -g batt`. | Confirm live return values and public API contracts on `Mac17,8`. |
| P5 | `AppleSmartBattery` | `ioreg -r -a -c AppleSmartBattery` parsed via Python `plistlib.loads` (top-level keys, `BatteryData`, recursive `temp\|therm\|heat\|deg` search, `AppleSmartBatteryPack`/`Bank`/`Cell`/`AppleChargerData` keys, `IOReportLegend`). | Verify exact temperature-related keys and avoid guessing units. |
| P6 | `AppleSMCKeysEndpoint` & HID metadata | `ioreg -r -d 1 -c AppleSMCKeysEndpoint`, child class count via `ioreg -r -c AppleSMCKeysEndpoint`, union of keys across `AppleARMPMUTempSensor`, and public-header-only `IOHIDEventSystemClientCreateSimpleClient` + `IOHIDServiceClientConformsTo(svc, 0xFF00, 0x0005)` + `IOHIDServiceClientCopyProperty("Product")`. | Verify `IOUserClientClass`, sensor class presence, and public HID metadata boundary (without calling any private event-reading symbol). |
| P7 | Fan RPM visibility | `sysctl -a \| grep -iE "(temp\|therm\|fan)"`, `ioreg -l -w 0 \| grep -iE "fan\|tachometer"`, `system_profiler SPHardwareDataType \| grep -iE "fan\|thermal\|cool"`, and `IOKitDiagnostics` class filter for `Fan\|Therm\|Temp\|SMC`. | Confirm whether fan/tachometer classes or RPM properties exist publicly. |
| P8 | `powermetrics` | `col -b < <(man powermetrics)` (excerpts), `powermetrics --help`, and unprivileged `powermetrics -n 1 -i 100`. | Document root privilege requirement and sampler behavior without invoking `sudo`. |

### 2.2 Verbatim Output — Host, OS, Toolchain & SDK (`P1`, `P2`)

```text
2026-12-29T08:13:55Z
ProductName:		macOS
ProductVersion:		27.3.1
BuildVersion:		26C91
Mac17,8
Apple M5 Pro
      Model Name: MacBook Pro
      Model Identifier: Mac17,8
      Model Number: Z1MZ001JZZE/A
      Chip: Apple M5 Pro
      Total Number of Cores: 18 (6 Super and 12 Performance)
      Memory: 48 GB
Xcode 27.3
Build version 27C47
swift-driver version: 1.168.6 Apple Swift version 6.4.4 (swiftlang-6.4.4.3.6 clang-2100.5.3.3)
Target: arm64-apple-macosx27.3.0
/Applications/Xcode.app/Contents/Developer/Platforms/MacOSX.platform/Developer/SDKs/MacOSX.sdk
  "CanonicalName" => "macosx27.3"
  "DefaultDeploymentTarget" => "27.3"
  "DisplayName" => "macOS 27.3"
  "Version" => "27.3"
```

### 2.3 Verbatim Output — Public SDK Header Audit (`P3`)

```text
=== IOKit Headers ===
AppleConvergedIPCKeys.h	IORPC.h			kext
IOBSD.h			IOReturn.h		ndrvsupport
IOCFBundle.h		IOSharedLock.h		network
IOCFPlugIn.h		IOTypes.h		ps
IOCFSerialize.h		IOUserServer.h		pwr_mgt
IOCFURLAccess.h		OSMessageNotification.h	sbp2
IOCFUnserialize.h	audio			scsi
IODataQueueClient.h	avc			serial
IODataQueueShared.h	firewire		storage
IOKitKeys.h		graphics		stream
IOKitLib.h		hid			usb
IOKitServer.h		hidsystem		video
IOMapTypes.h		i2c
IOMessage.h		iokitmig.h

=== IOKit/hid headers ===
IOHIDBase.h			IOHIDLib.h
IOHIDDevice.h			IOHIDLibObsolete.h
IOHIDDeviceKeys.h		IOHIDManager.h
IOHIDDevicePlugIn.h		IOHIDProperties.h
IOHIDDeviceTypes.h		IOHIDQueue.h
IOHIDElement.h			IOHIDTransaction.h
IOHIDEventServiceKeys.h		IOHIDUsageTables.h
IOHIDEventServiceTypes.h	IOHIDValue.h
IOHIDKeys.h

=== IOKit/hidsystem headers ===
IOHIDEventSystemClient.h	IOHIDTypes.h
IOHIDLib.h			IOHIDUserDevice.h
IOHIDParameter.h		IOLLEvent.h
IOHIDServiceClient.h		ev_keymap.h
IOHIDShared.h			event_status_driver.h
```

**Important nuance discovered in `MacOSX.sdk` (`27.3`):**

- **`AppleSMC` has zero public headers and zero `.tbd` exports.**
  - `find "$SDK/System/Library/Frameworks" -maxdepth 4 \( -iname "*AppleSMC*" -o -iname "*IOHIDEventSystem*" -o -iname "*SMCLib*" -o -iname "*thermal*" \)` returned empty output.
  - `grep -c "AppleSMC" "$SDK/System/Library/Frameworks/IOKit.framework/IOKit.tbd"` returned `0`.
- **`IOKit/hidsystem/IOHIDEventSystemClient.h` and `IOHIDServiceClient.h` _do_ exist as public headers, but only for property and service inspection:**
  - `IOHIDEventSystemClient.h` (lines 1–118) declares only `IOHIDEventSystemClientCreateSimpleClient`, `IOHIDEventSystemClientSetProperty`, `IOHIDEventSystemClientCopyProperty`, `IOHIDEventSystemClientGetTypeID`, and `IOHIDEventSystemClientCopyServices`.
  - `IOHIDServiceClient.h` (lines 1–106) declares only `IOHIDServiceClientSetProperty`, `IOHIDServiceClientCopyProperty`, `IOHIDServiceClientGetTypeID`, `IOHIDServiceClientGetRegistryID`, and `IOHIDServiceClientConformsTo`.
  - `grep -rnE "IOHIDEventType|kIOHIDEventTypeTemperature|IOHIDEventSystemClientCreate|IOHIDServiceClientCopyEvent|AppleSMC" "$SDK/System/Library/Frameworks/IOKit.framework/Versions/A/Headers"` returned **only**:
    - `hid/IOHIDEventServiceKeys.h:205-206` (doc comment referencing `IOHIDEventTypeMask(kIOHIDEventTypeKeyboard) | IOHIDEventTypeMask(kIOHIDEventTypePointer)` — **no** `IOHIDEventType` enum declaration and **zero** `kIOHIDEventTypeTemperature`).
    - `hidsystem/IOHIDEventSystemClient.h:47,61,68,83,107` (`IOHIDEventSystemClientCreateSimpleClient` only — **no** `IOHIDEventSystemClientCreate`).
    - **Zero** matches for `IOHIDServiceClientCopyEvent`, `kIOHIDEventTypeTemperature`, or `AppleSMC`.
  - By contrast, `IOKit.framework/Versions/A/IOKit.tbd` still lists unexported-in-headers stub symbols (`_IOHIDEventSystemClientCreate`, `_IOHIDEventSystemClientCreateWithType`, `_IOHIDServiceClientCopyEvent`, `_IOHIDServiceClientCopyMatchingEvent`, `_IOHIDEventGetFloatValue`, `_IOHIDEventGetFloatValueWithOptions`, `_IOHIDEventGetType`, `_IOHIDEventGetTypeID`, `_IOHIDEventGetTypeString`, `_IOHIDEventTypeGetName`). Calling them requires hand-declaring private C prototypes and undocumented numeric constants (`kIOHIDEventTypeTemperature = 15`), which is unsupported private-API usage.

### 2.4 Public Thermal APIs — SDK Contracts & Live Values (`P4`)

Header contracts verified in `MacOSX.sdk` (`27.3`):

- **`Foundation/NSProcessInfo.h`** (lines 455–508; bridged in `Foundation.apinotes:1469` as `ProcessInfo.thermalStateDidChangeNotification`):
  - `NSProcessInfoThermalState`: `nominal` (`0`), `fair` (`1`), `serious` (`2`), `critical` (`3`), `API_AVAILABLE(macosx(10.10.3), ios(11.0), watchos(4.0), tvos(11.0))`.
  - `NSProcessInfoThermalStateDidChangeNotification` posted on the global dispatch queue when thermal state changes.
  - **Contract gotcha (`NSProcessInfo.h:503`):** *"To receive this notification, you must access the `thermalState` property prior to registering for the notification."*
- **`IOKit/pwr_mgt/IOPMLib.h`** (lines 1137–1185) & **`IOPM.h`** (lines 736–784):
  - `IOPMCopyCPUPowerStatus(CFDictionaryRef *)` — optional keys `CPU_Power_Limits` / `CPU_Speed_Limit` (0–100%), `CPU_Available_CPUs`, `CPU_Scheduler_Limit` (0–100%).
  - `IOPMGetThermalWarningLevel(uint32_t *)` — `kIOPMThermalLevelNormal` (`0`), `Danger` (`5`), `Critical` (`10`), `Warning` (`100`), `Trap` (`110`), `Unknown` (`255`).
  - Both document: *"Returns `kIOReturnNotFound` if ... has not been published."* (`IOReturn.h:152`: `#define kIOReturnNotFound iokit_common_err(0x2f0)`.)
  - BSD notification keys: `kIOPMCPUPowerNotificationKey` (`"com.apple.system.power.CPU"`), `kIOPMThermalWarningNotificationKey` (`"com.apple.system.power.thermal_warning"`).
- **`usr/include/libkern/OSThermalNotification.h`** (lines 46–67):
  - Declares `OSThermalPressureLevel` (`kOSThermalPressureLevelNominal = 0`, `Moderate`, `Heavy`, `Trapping`, `Sleeping` on macOS) and `kOSThermalNotificationPressureLevelName` (`"com.apple.system.thermalpressurelevel"`, available since macOS 10.10).
  - Note: `OSThermalNotificationCurrentLevel()` and the other string constants are guarded by `__IPHONE_OS_VERSION_MIN_REQUIRED` (`__MAC_NA`); on macOS only `notify(3)` with `kOSThermalNotificationPressureLevelName` is declared.

Verbatim live outputs:

```text
=== swift -e (ProcessInfo + IOPMLib) ===
ProcessInfo.processInfo.thermalState = .nominal (rawValue: 0)
IOPMCopyCPUPowerStatus kr = -536870160 (0xe00002f0)
IOPMGetThermalWarningLevel kr = -536870160 (0xe00002f0), level = 0

=== swift -e (ProcessInfo details) ===
initial thermalState: NSProcessInfoThermalState raw: 0
lowPowerModeEnabled: false
notification name: NSProcessInfoThermalStateDidChangeNotification

=== swift -e (notify_get_state on kOSThermalNotificationPressureLevelName) ===
notify_register_check(kOSThermalNotificationPressureLevelName): status=0, get_state=0, level=0

=== pmset -g therm ===
Note: No thermal warning level has been recorded
Note: No performance warning level has been recorded
Note: No CPU power status has been recorded

=== pmset -g batt ===
Now drawing from 'AC Power'
 -InternalBattery-0 (id=24248419)	100%; charged; 0:00 remaining present: true
```

`0xe00002f0` matches `kIOReturnNotFound`, directly matching `pmset -g therm` reporting that no thermal warning level, performance warning level, or CPU power status has been published on this idle Mac.

### 2.5 `AppleSmartBattery` Temperature Keys & Unit Cross-Check (`P5`)

Serial numbers and adapter serial strings are intentionally omitted from this document; all structural findings and counts are verbatim from `ioreg -r -a -c AppleSmartBattery` and `IOPSCopyPowerSourcesInfo`.

```text
=== AppleSmartBattery (plistlib.loads) ===
root objects: 1
--- root[0] class=AppleSmartBattery top-level keys (59) ---
  AdapterDetails, AdapterInfo, Amperage, AppleRawAdapterDetails,
  AppleRawBatteryVoltage, AppleRawExternalConnected, AtCriticalLevel,
  AvgTimeToEmpty, AvgTimeToFull, BatteryData, BatteryInstalled,
  BatteryInvalidWakeSeconds, BatteryPackCount, BatteryShutdownReason,
  BestAdapterIndex, BootPathUpdated, BootVoltage, ChargerConfiguration,
  ChargerCount, ChargerData, CurrentCapacity, CycleCount, DeadBatteryBootData,
  DesignCycleCount9C, DeviceName, ExternalChargeCapable, ExternalConnected,
  FedDetails, FullPathUpdated, FullyCharged, IOGeneralInterest, IOObjectClass,
  IOObjectRetainCount, IORegistryEntryChildren, IORegistryEntryID,
  IORegistryEntryName, IOReportLegend, IOReportLegendPublic, IOServiceBusyState,
  IOServiceBusyTime, IOServiceState, InstantAmperage, IsCharging, Location,
  ManufacturerData, MaxCapacity, PortControllerInfo, PostChargeWaitSeconds,
  PostDischargeWaitSeconds, PowerDistribution, PowerOutDetails,
  PowerTelemetryData, Serial, SkipperNEIgnoreAtCritical, TimeRemaining,
  UpdateTime, UserVisiblePathUpdated, Voltage, built-in

--- BatteryData keys (13) ---
  ['AbsoluteCapacity', 'AppleRawCurrentCapacity', 'AppleRawMaxCapacity',
   'AvgTimeToEmpty', 'BatteryPower', 'CurrentCapacity', 'DesignCapacity',
   'FullChargeCapacity', 'FullyCharged', 'MaxCapacity',
   'NominalChargeCapacity', 'RemainingCapacity', 'TrueRemainingCapacity']

--- recursive match (temp|therm|heat|deg) ---
  MATCH ChargerData.TimeChargingThermallyLimited = 0 (int)
  (PowerTelemetryData.*SystemPowerIn* false positives on "in"/"power" excluded — substring "therm" matched only TimeChargingThermallyLimited)

--- AppleSmartBattery subtree classes ---
  AppleSmartBatteryPack: keys=['IOObjectClass', 'IOObjectRetainCount', 'IORegistryEntryChildren', 'IORegistryEntryID', 'IORegistryEntryName', 'IOServiceBusyState', 'IOServiceBusyTime', 'IOServiceState']
  AppleSmartBatteryBank (x3): same metadata keys + IORegistryEntryChildren
  AppleSmartBatteryCell (x6): keys=['BankID', 'CellData', 'CellID', 'IOObjectClass', 'IOObjectRetainCount', 'IORegistryEntryID', 'IORegistryEntryName', 'IOServiceBusyState', 'IOServiceBusyTime', 'IOServiceState', 'PackID']
  AppleChargerData: metadata keys only

--- IOReportLegend channels matching temp|therm|fan ---
  group: Battery subgroup: None (zero matching channels)

=== IOPSCopyPowerSourcesInfo live probe ===
power source keys (17): ["Battery Provides Time Remaining", "Current", "Current Capacity", "DesignCycleCount", "Hardware Serial Number", "Is Charged", "Is Charging", "Is Present", "LPM Active", "Max Capacity", "Name", "Power Source ID", "Power Source State", "Time to Empty", "Time to Full Charge", "Transport Type", "Type"]
kIOPSTemperatureKey (Temperature) = <absent>
```

**Note on `AppleSmartBattery` `Temperature` / `VirtualTemperature` absence and unit conversions:**

1. **Absent on this machine:** On `Mac17,8` (`macOS 27.3.1`), neither `"Temperature"` nor `"VirtualTemperature"` is published at the top level of `AppleSmartBattery`, inside `BatteryData`, inside `ChargerData`, inside `PowerDistribution` / `PowerTelemetryData`, inside `AppleSmartBatteryCell`, in `IOReportLegend`, or in `IOPSGetPowerSourceDescription`.
2. **Only thermal-adjacent key present:** `ChargerData.TimeChargingThermallyLimited = 0` (`int`), a charging-throttle counter rather than a temperature reading.
3. **Unit-conversion ambiguity (explicitly unverified on this host):**
   - `IOKit/ps/IOPSKeys.h:475-484` defines `#define kIOPSTemperatureKey "Temperature"` with the comment: `Type CFNumber kCFNumberIntType (signed integer) - units are C`.
   - In the same header, `kIOPSCommandSendCurrentTemperature` (`IOPSKeys.h:254-256`, for UPS commands) specifies `degrees deciKelvin`.
   - Historically, on Intel and earlier Apple Silicon Macs where `ioreg`'s undocumented `AppleSmartBattery` `"Temperature"` / `"VirtualTemperature"` keys *were* populated, third-party tools used heuristic conversions (such as centidegrees Celsius `raw / 100.0` or deciKelvin `raw / 10.0 - 273.15` depending on key/generation). Because neither key exists on this `Mac17,8` host, **no raw integer value could be captured and no `ioreg` conversion formula can be verified here**. Treating an undocumented `ioreg` key as a universal Celsius contract risks silent unit bugs across Mac generations.
4. **Physical meaning caveat:** Even on hardware where `AppleSmartBattery` *does* emit a temperature key, it measures **battery pack / gas-gauge temperature**, not CPU or GPU die temperature.

### 2.6 `AppleSMCKeysEndpoint` & Public HID Metadata Boundary (`P6`)

Verbatim `ioreg -r -d 1 -c AppleSMCKeysEndpoint`:

```text
+-o AppleSMCKeysEndpoint  <class AppleSMCKeysEndpoint, id 0x100000705, registered, matched, active, busy 0 (192 ms), retain 471>
    {
      "IOClass" = "AppleSMCKeysEndpoint"
      "IOPlatformSleepAction" = 800
      "IOPlatformPanicAction" = 89000
      "IOPersonalityPublisher" = "com.apple.driver.AppleSMC"
      "IOMatchedAtBoot" = Yes
      "socd-data-in-progress" = No
      "IOPowerManagement" = {"ChildrenPowerState"=2,"CurrentPowerState"=2,"Capa$
      "IOProviderClass" = "RTBuddyEndpointService"
      "IOProbeScore" = 0
      "IOUserClientClass" = "AppleSMCClient"
      "remove-socd-data" = 0
      "IONameMatch" = "SMCEndpoint1"
      "CFBundleIdentifierKernel" = "com.apple.driver.AppleSMC"
      "Generation" = 4
      "IOMatchCategory" = "AppleSMCKeysEndpoint"
      "CFBundleIdentifier" = "com.apple.driver.AppleSMC"
      "IONameMatched" = "SMCEndpoint1"
      "role" = "SMC"
      "DeviceOpenedByEventSystem" = Yes
      "IOPlatformWakeAction" = 800
    }
```

Child class counts under `AppleSMCKeysEndpoint`:

```text
  IOHIDEventServiceUserClient: 225
  AppleARMPMUPowerSensor: 150
  AppleARMPMUTempSensor: 75
  AppleSmartBatteryCell: 6
  AppleSMCInterface: 5
  AppleSMCClient: 5
  AppleSMCChargerUtil: 4
  AppleSmartBatteryBank: 3
  AppleSMCKeysEndpoint: 1
  AppleSMCPMU: 1
  AppleSmartBatteryManager: 1
  AppleSmartBattery: 1
  AppleSmartBatteryPack: 1
  AppleChargerData: 1
```

Public-API-only `AppleARMPMUTempSensor` & `IOHIDEventSystemClientCreateSimpleClient` inspection:

```text
=== union of top-level keys across all 75 AppleARMPMUTempSensor entries ===
['Built-In', 'CountryCode', 'DeviceUsagePairs', 'HIDEventServiceProperties',
 'HIDRMDeviceState', 'HIDServiceSupport', 'IOCFPlugInTypes', 'IOGeneralInterest',
 'IOObjectClass', 'IOObjectRetainCount', 'IORegistryEntryChildren',
 'IORegistryEntryID', 'IORegistryEntryName', 'IOServiceBusyState',
 'IOServiceBusyTime', 'IOServiceState', 'IOUserClientClass', 'LocationID',
 'PrimaryUsage', 'PrimaryUsagePage', 'Product', 'ProductID', 'QueueSize',
 'ReportInterval', 'VendorID', 'VendorIDSource', 'VersionNumber']

=== swift -e (public IOHIDEventSystemClientCreateSimpleClient metadata only) ===
total HID services: 243, conforming to (0xFF00, 0x0005): 77, unique Product strings: 26
  NAND CH0 temp
  PMU tcal
  PMU tdev1
  PMU tdev2
  PMU tdev3
  PMU tdev4
  PMU tdev5
  PMU tdev6
  PMU tdev7
  PMU tdev8
  PMU tdie1
  PMU tdie10
  PMU tdie11
  PMU tdie12
  PMU tdie13
  PMU tdie14
  PMU tdie2
  PMU tdie3
  PMU tdie4
  PMU tdie5
  PMU tdie6
  PMU tdie7
  PMU tdie8
  PMU tdie9
  als-temp
  gas gauge battery
```

Notice the exact architectural wall:
- The 77 temperature sensor services (75 `AppleARMPMUTempSensor` under `AppleSMCKeysEndpoint`, plus `AppleEmbeddedNVMeTemperatureSensor` `"NAND CH0 temp"` and `AppleSPUHIDDevice` `"als-temp"`) are visible as **metadata stubs** via `IOHIDEventSystemClientCreateSimpleClient` + `IOHIDServiceClientCopyProperty`.
- Their `ioreg` dictionaries expose **zero live temperature readings** — only HID descriptors (`PrimaryUsagePage = 65280` / `0xFF00` vendor-defined, `PrimaryUsage = 5`, `Product`, `LocationID`).
- Reading actual `°C` values requires either opening `AppleSMCClient` directly via undocumented `IOConnectCallStructMethod` selector numbers and 4-char SMC key codes (zero public headers) or calling private HID event-reading APIs omitted from `IOKit/hidsystem/*.h`.

### 2.7 Fan RPM Availability on `Mac17,8` (`P7`)

- `sysctl -a | grep -iE "(temp|therm|fan)"` returned only `net.inet6.ip6.*temp*` privacy-address keys and an unrelated `rdma.version` string containing `TemporaryDirectory` — **zero thermal or fan sysctls**.
- `ioreg -l -w 0 | grep -iE "fan|tachometer"` (filtering unrelated words like `safari`/`default`) returned **zero matches**.
- `system_profiler SPHardwareDataType | grep -iE "fan|thermal|cool"` returned **zero matches**.
- `IOKitDiagnostics` class inventory contained **zero fan or tachometer classes** (only `AppleSMC*`, `AppleARMPMUTempSensor: 75`, `AppleEmbeddedNVMeTemperatureSensor: 1`, `AppleSMCSensorDispatcher: 1`, `ApplePMPThermal: 0`, etc.).
- **Hardware note:** Although `Mac17,8` is a MacBook Pro (active-cooling chassis, unlike fanless MacBook Air models), **no fan speed or tachometer value is exposed through any public `ioreg`, `sysctl`, `IOKit`, or `system_profiler` interface on this machine**. Fan speed on Apple Silicon Macs is read by third-party utilities only via undocumented `AppleSMC` keys (e.g. `FNum`, `F0Ac`, `F1Ac` — not probed here to avoid undocumented SMC user-client calls).

### 2.8 `powermetrics` Privilege Requirement (`P8`)

Verbatim unprivileged invocation:

```text
$ powermetrics -n 1 -i 100
powermetrics must be invoked as the superuser
exit_code=1
```

Verbatim `man powermetrics` sampler excerpts (lines 320–333):

```text
     SMC

     The smc sampler displays information supplied by the System Management
     Controller. On supported platforms, this includes fan speed and
     information from various temperature sensors. These are instantaneous
     values taken at the end of the sample window, and do not necessarily
     reflect the values at other times in the window.

     Thermal

     The thermal sampler displays the current thermal pressure the system is
     under. This is an instantaneous value taken at the end of the sample
     window, and do not necessarily reflect the value at other times in the
     window.
```

Why `powermetrics` is unsuitable for an unprivileged menu-bar/notch app:
1. **Requires `root` (`sudo`)** — spawning it requires either storing/prompting admin credentials via a privileged helper (`SMAppService` / `launchd` daemon + XPC privilege boundary) or asking users to edit `sudoers`, wildly expanding the attack surface of a lightweight utility.
2. **Spawns a heavy periodic subprocess** — designed for profiling sessions (`-i` default `5000 ms`), not zero-idle-CPU background UI.
3. **Unstable output contract** — `--show-extra-power-info` explicitly warns *"unsupported power info (may change between releases)"*; SMC sampler availability and text/plist fields vary across macOS releases and Apple Silicon generations (for instance, Apple Silicon `powermetrics` historically omits die-temp SMC values that Intel exposed).
4. **Redundant for thermal pressure** — the `thermal` sampler reports the same OS thermal pressure already available unprivileged via `ProcessInfo.processInfo.thermalState` / `OSThermalNotification`.

---

## 3. API, Entitlement, Maintenance & Portability Matrix

| Mechanism | Data Exposed | Public Header / Contract? | Privileges / TCC / Entitlements | App Store & Notarization Risk | macOS / Chip Churn | Idle CPU Impact | Hardware Portability (Air / Pro / Desktop) | Verdict |
| --- | --- | --- | --- | --- | --- | --- | --- | --- |
| **`ProcessInfo.processInfo.thermalState`** + `thermalStateDidChangeNotification` | Qualitative pressure: `nominal`, `fair`, `serious`, `critical` | **Yes** (`NSProcessInfo.h`, macOS 10.10.3+) | **None** | **Clean** (sandbox-safe, hardened-runtime-safe) | **Very low** | **`0.0%`** (pure event-driven, zero polling) | **Universal** (fanless Air, fanned Pro, Mac mini/Studio/Pro) | **Scoped GO** |
| `OSThermalNotification.h` (`kOSThermalNotificationPressureLevelName` via `notify(3)`) | 5 pressure levels (`Nominal`, `Moderate`, `Heavy`, `Trapping`, `Sleeping`) | **Yes** (`libkern/OSThermalNotification.h`, macOS 10.10+) | **None** | **Clean** | Low | **`0.0%`** (event-driven `notify_register_dispatch`) | **Universal** | Optional companion (adds `trapping`/`sleeping` vs Foundation's 4 levels) |
| `IOPMCopyCPUPowerStatus` / `IOPMGetThermalWarningLevel` | Throttle % / legacy warning enum | **Yes** (`IOPMLib.h`) | **None** | **Clean** | Medium (often unpublished on Apple Silicon) | **`0.0%`** (BSD `notify` keys) | Poor signal on `Mac17,8` (returned `kIOReturnNotFound` / `0xe00002f0`) | Not primary; could supplement only if non-`kIOReturnNotFound` |
| `IOPSCopyPowerSourcesInfo` (`kIOPSTemperatureKey`) | Battery pack temp (`°C` per `IOPSKeys.h`) | **Yes** (`IOPSKeys.h`) | **None** | **Clean** | Medium | Low if event-driven (`IOPSNotificationCreateRunLoopSource`) | **Absent** on `Mac17,8` (`macOS 27.3.1`) and on battery-less desktop Macs | Deferred / unusable as die-temp substitute |
| `AppleSmartBattery` `ioreg` (`Temperature`, `VirtualTemperature`) | Battery pack temp (NOT die temp) | **No** formal Swift/SDK schema for `ioreg` keys | **None** | Notarization OK; brittle schema | **High** (absent on `Mac17,8` / `macOS 27.3.1`; historical unit ambiguity) | Requires polling or `IOServiceAddInterestNotification` | Battery-equipped Macs only (and absent even on this `Mac17,8`) | **Deferred / Not in v1** |
| `IOHIDEventSystemClient` private event APIs (`IOHIDEventSystemClientCreate`, `IOHIDServiceClientCopyEvent`, `IOHIDEventGetFloatValue`) | PMU/die/NAND/ambient temp (`°C`) | **No** (omitted from `IOKit/hidsystem/*.h`; symbols only in `.tbd`) | None in current un-sandboxed builds; **incompatible with App Sandbox** | **App Store rejection**; private-API risk across notarization & macOS updates | **Very high** (sensor names `PMU tdie1..14` vary per SoC; undocumented numeric event types) | Polling required (CPU/wake cost) | Die sensor names differ across M1–M5 families; **zero fan RPM** | **NO-GO (built-in)** |
| `AppleSMC` user client (`AppleSMCClient`) | SoC temps, fan count & RPM | **No** (zero headers, zero `.tbd` exports) | None for read-only on some macOS builds today; writes need root; **incompatible with App Sandbox** | **App Store rejection**; undocumented kernel ABI | **Very high** (4-char key names vary per Mac model; kernel ABI can break anytime) | Polling required | Fans exist only on active-cooled Macs (zero fans on MacBook Air) | **NO-GO (built-in)** |
| `sudo powermetrics` | SoC power, thermal pressure, SMC (where supported) | **CLI only** (some flags marked unsupported) | **Root (`sudo`)** / privileged daemon | **Incompatible with App Sandbox**; huge privilege-escalation surface | **High** (output/sampler changes per release & chip) | High (continuous subprocess + sample timer) | Varies wildly across Intel vs Apple Silicon generations | **NO-GO (built-in)** |
| External `.notchplugin` (user-installed, out-of-process) | Anything the user explicitly builds/installs | Host IPC is public (`NotchPluginSDK` NDJSON) | Runs as current user (SHA-256 trust-pinned, disabled by default) | Keeps Notch Hub core binary clean | Isolated to third-party plugin author | Controlled by plugin (host caps stdout at 500 lines/s) | User chooses plugin matching their hardware | **Escape hatch** |

---

## 4. Alignment with Existing Repository Patterns

1. **Zero-privilege `PluginSystemMonitor` contract (`Sources/PluginSystemMonitor/macOS/MachSystemMetricsProvider.swift:6-8`):**
   > *"Reads the system with public APIs only: Mach host statistics, `getifaddrs`, `statfs` and the `IOAccelerator` performance statistics in the IORegistry. None of them needs a privacy permission, a helper or elevated rights, and each read costs a few microseconds."*
   Adding `AppleSMC`, private `IOHIDEventSystemClient` calls, or `sudo powermetrics` directly contradicts that guarantee.
2. **Defensive `AppleSmartBattery` precedent (`PluginBattery`, `PluginHardwareAlerts`):**
   Both modules already read `AppleSmartBattery` strictly for charging/power telemetry (`IOKitBatteryProvider.swift`, `IOKitHardwareEventSource.swift`) and explicitly handle `nil` when `AppleSmartBattery` is absent (e.g., desktop Macs) — neither expects temperature keys.
3. **Policy consistency with `PLG-COMM-02` (`docs/spikes/notifications-inline-reply.md`):**
   Features requiring private APIs or high-privilege/fragile access do not enter the default built-in plugin set.
4. **Out-of-process `.notchplugin` escape hatch (`docs/EXTERNAL_PLUGINS.md`):**
   Users who explicitly want custom undocumented or helper-backed sensor telemetry can package an external `.notchplugin` bundle in `~/Library/Application Support/NotchHub/ExternalPlugins/`. External plugins are disabled and untrusted by default, pinned by SHA-256 in *Settings › Plugins › External Plugins*, run in their own process group via NDJSON (zero shell, minimal environment, capped at 500 lines/s), respect Focus filters, and cannot crash or taint Notch Hub's core binary.
   - **Honest limitation:** Because external plugins run as the current user (not `root`), a plugin wrapping `powermetrics` would still need external user-managed privilege configuration outside Notch Hub.

---

## 5. Proposed Minimal Follow-Up Scope (If Scoped GO Is Prioritized)

If `PLG-SYS-02` later moves from spike to implementation, keep the change strictly minimal and public-API-only:

1. **Small protocol seam (Linux-safe pure Swift):**
   - Define `enum ThermalState: String, Comparable, Sendable` (`nominal`, `fair`, `serious`, `critical`) and a `ThermalStateMonitoring` protocol (initial state + `AsyncStream<ThermalState>` or callback with explicit cancel/stop cleanup).
   - Keep `PluginSystemMonitor`'s `SamplingPolicy` (`Sources/PluginSystemMonitor/SamplingPolicy.swift`) unchanged — thermal state must **not** trigger the 1 s / 5 s background polling loop.
2. **macOS implementation (`0.0%` idle CPU):**
   - Wrap `ProcessInfo.processInfo.thermalState` and `NotificationCenter.default.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, ...)`.
   - **Mandatory ordering (`NSProcessInfo.h:503`):** read `ProcessInfo.processInfo.thermalState` **before** registering the observer, otherwise macOS never delivers change notifications.
   - Remove the observer token synchronously in `stop()`.
3. **Minimal UI & optional alert:**
   - Display a compact thermal-state indicator inside `SystemMonitorView` (`Nominal` / `Fair` / `Serious` / `Critical`) with clear copy noting it reflects **system thermal pressure (not °C or fan RPM)**.
   - Optionally expose a toggle (default **off**) to publish a `LiveActivity` only when thermal state reaches `.serious` or `.critical`, clearing automatically when returning below threshold (reusing the same dismiss/command pattern as `SystemMonitorModel`).
   - Do **not** include `AppleSmartBattery` temperature or `IOPMLib` throttle readouts in v1; if revisited later, gate strictly on runtime presence and label battery pack temperature distinctly from CPU/GPU die temperature.
4. **Tests & verification:**
   - Pure Swift unit tests covering state mapping, alert raise/clear/dismiss hysteresis, and zero background timer arming when only thermal state monitoring is active (Linux-compatible).
   - **Spike verification caveat:** No synthetic CPU/GPU stress workload was run during this spike, so live transitions above `.nominal` (`fair` / `serious` / `critical`) were not observed on `Mac17,8`. Verify UI/alert transitions with a fake `ThermalStateMonitoring` stream (and optionally manual load testing during implementation review).
