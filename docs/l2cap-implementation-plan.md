# Plan: Add L2CAP Channel Mock Support

> **Status: implemented and verified on the iOS simulator.** The final
> implementation follows this plan, with the following deliberate deviations:
>
> | Plan | Implementation | Why |
> |---|---|---|
> | `CBML2CAPChannelNative` wrapper class for native channels | Retroactive conformance: `extension CBL2CAPChannel: CBML2CAPChannel {}` | No wrapping overhead; native channels pass through unchanged, preserving object identity. Made possible by dropping `peer` from the protocol (see below). |
> | Protocol includes `peer: CBMPeer` | Protocol exposes only `psm`, `inputStream`, `outputStream` | `CBL2CAPChannel.peer` is a `CBPeer`, which cannot be bridged to `CBMPeer` without the wrapper class. The peer is already known at the `didOpen` call site (its first parameter), so the property carried no information. |
> | `CBML2CAPChannelMock` holds 4 streams (`inputStream`/`outputStream` + `remoteInputStream`/`remoteOutputStream`) with `open()`/`close()` | `CBML2CAPChannelMock.channelPair(psm:)` creates two connected endpoints, one per side | Mirrors reality: each side of a real L2CAP connection holds its own channel object with its own stream pair. The peripheral-side endpoint is delivered to the spec delegate. |
> | Builder: `.supportingL2CAPChannels(psms:)`, spec property `supportedL2CAPPSMs: Set<UInt16>?` | Builder: `.publishL2CAPChannel(withPSM:)`, spec property `l2capPSMs: [CBML2CAPPSM]` | Matches the `CBPeripheralManager.publishL2CAPChannel(withEncryption:)` naming from CoreBluetooth. |
> | Spec delegate hook `didReceiveOpenL2CAPChannelRequest`, default: always reject | `didReceiveL2CAPChannelOpenRequest`, default: accept published PSMs, reject others with `CBMError(.unknown)` | Publishing a PSM is an explicit opt-in already; requiring a delegate override on top of it duplicated the intent. Devices can still override the hook to reject (see `L2CAPBlinkyCBMPeripheralSpecDelegate.channelOpenError`). |
> | `simulateL2CAPChannelClose(for:)` | `simulateL2CAPDisconnection(psm:)` — closes only the peripheral-side endpoint | Delivers `.endEncountered` to the central's input stream exactly like a real peer-initiated closure; the app closes its own streams in response. |
> | Preview: deliver `nil` channel + error | Preview delivers a working channel pair | Strictly more useful in SwiftUI previews and no less realistic. |
>
> The test matrix below is implemented in `Example/Tests/L2CAPChannelTest.swift`
> (11 tests) against the `l2capBlinky` mock device, which mirrors nRF Blinky's
> LED/Button functionality over L2CAP. See also `docs/l2cap-support-analysis.md`.

## Context

The CoreBluetoothMock library enables testing BLE apps on iOS simulators by providing mock implementations of CoreBluetooth. Currently, `openL2CAPChannel` on `CBMPeripheralMock` calls `fatalError("L2CAP mock is not implemented")`, and `CBML2CAPChannel` is a typealias to Apple's `CBL2CAPChannel` (which cannot be instantiated by third-party code). This means any app code that uses L2CAP channels cannot be tested with this library.

The goal is to add full L2CAP channel mock support following the library's existing patterns for GATT operations.

## Approach: Protocol-Based Abstraction

Replace the `CBML2CAPChannel` typealias with a **protocol** (matching the existing `CBMPeripheral` protocol pattern). Create a native wrapper and a mock implementation with paired streams.

This is a **minor breaking change**: `CBML2CAPChannel` changes from a concrete type to a protocol. Existing delegate signatures remain valid since protocols work as existential types. The only breakage is code that downcasts to `CBL2CAPChannel` directly (rare, since the typealias made them identical).

## Files to Modify

### 1. NEW: `CoreBluetoothMock/CBML2CAPChannel.swift`

Define the L2CAP channel abstraction and both implementations:

- **`CBML2CAPChannel` protocol** — properties: `peer: CBMPeer`, `inputStream: InputStream`, `outputStream: OutputStream`, `psm: CBML2CAPPSM`
- **`CBML2CAPChannelNative`** (internal) — wraps a real `CBL2CAPChannel`, conforms to protocol. Used by `CBMCentralManagerNative` to bridge native channels
- **`CBML2CAPChannelMock`** (public) — creates two bound stream pairs via `Stream.getBoundStreams`:
  - App-facing: `inputStream` (reads data from mock peripheral) and `outputStream` (sends data to mock peripheral)
  - Test-facing: `remoteInputStream` (reads data app wrote) and `remoteOutputStream` (writes data for app to read)
  - Has `open()` and `close()` methods to manage all four streams

### 2. `CoreBluetoothMock/CBMManagerTypes.swift` (line 105-107)

Remove the `CBML2CAPChannel` typealias (it's now a protocol in the new file). Keep `CBML2CAPPSM` typealias unchanged.

### 3. `CoreBluetoothMock/CBMPeripheralSpecDelegate.swift`

Add to protocol:
```swift
func peripheral(_ peripheral: CBMPeripheralSpec,
                didReceiveOpenL2CAPChannelRequest PSM: CBML2CAPPSM)
    -> Result<Void, Error>
```

Default implementation returns `.failure(CBMError(.connectionFailed))` — L2CAP denied unless explicitly implemented.

### 4. `CoreBluetoothMock/CBMPeripheralSpec.swift`

- Add `supportedL2CAPPSMs: Set<UInt16>?` property to `CBMPeripheralSpec`
- Add Builder method: `.supportingL2CAPChannels(psms:)`
- Thread the new property through `Builder.build()` and `CBMPeripheralSpec.init()`
- Add simulation helpers dispatched through `CBMCentralManagerMock` (following `simulateValueUpdate` pattern):
  - `simulateL2CAPData(_:for psm:)` — pushes data into channel's remote output stream
  - `simulateL2CAPChannelClose(for psm:)` — closes all streams and removes channel

### 5. `CoreBluetoothMock/CBMCentralManagerMock.swift`

**`CBMPeripheralMock` changes:**
- Add `openChannels: [UInt16: CBML2CAPChannelMock]` instance property to track active channels per-connection
- Replace `fatalError` in `openL2CAPChannel(_:)` (line 1638) with real implementation:
  1. Validate powered-on state and connected state
  2. Check PSM is in `supportedL2CAPPSMs` (if configured)
  3. Call `connectionDelegate.peripheral(_:didReceiveOpenL2CAPChannelRequest:)`
  4. On success: create `CBML2CAPChannelMock`, open streams, store in `openChannels`, deliver `didOpen` callback after `connectionInterval` delay
  5. On failure: deliver `didOpen` with nil channel and error after delay
- Update `disconnect()` (line 1039), `disconnected(withError:)` (line 1078), and `closeManager()` (line 1169) to close all open L2CAP channels
- Add `fileprivate func notifyL2CAPData(...)` and `fileprivate func closeL2CAPChannel(...)` methods for simulation helper dispatch (following `notifyValueChanged` pattern)

**Static dispatch methods on `CBMCentralManagerMock`:**
- `peripheral(_:didSendL2CAPData:for:)` — dispatches `simulateL2CAPData` to connected `CBMPeripheralMock` instances
- `peripheral(_:didCloseL2CAPChannel:)` — dispatches `simulateL2CAPChannelClose` to connected instances

### 6. `CoreBluetoothMock/CBMCentralManagerNative.swift` (line 495-500)

Wrap the native `CBL2CAPChannel` in `CBML2CAPChannelNative` before passing to delegate:
```swift
func peripheral(_ peripheral: CBPeripheral, didOpen channel: CBL2CAPChannel?, error: Error?) {
    let wrapped = channel.map { CBML2CAPChannelNative($0, peer: impl) }
    impl.delegate?.peripheral(impl, didOpen: wrapped, error: error)
}
```

### 7. `CoreBluetoothMock/CBMPeripheralPreview.swift` (line 118-120)

Replace `fatalError` with a delegate callback delivering `nil` channel and error.

### 8. No changes needed
- `CBMPeripheralDelegate.swift` — signature `peripheral(_:didOpen channel: CBML2CAPChannel?, error:)` works with protocol type
- `CBMPeripheralDelegateProxy.swift` — closure type `(CBMPeripheral, CBML2CAPChannel?, Error?)` works with protocol type
- `CBMPeripheral.swift` — `openL2CAPChannel(_:)` protocol requirement is unchanged
- `Example/nRFBlinky/CoreBluetoothTypeAliases.swift` — `typealias CBL2CAPChannel = CBML2CAPChannel` works since `CBML2CAPChannel` is now a protocol name

### 9. Documentation updates

Update `CoreBluetoothMock/Documentation.docc/CBMPeripheral.md` to remove the "L2CAP features are not supported" notice and document the new API.

## Platform Guards

- `CBML2CAPChannel` protocol and implementations: `@available(iOS 11.0, tvOS 11.0, watchOS 4.0, *)` (no `#if !os(macOS)` — types can exist on all platforms)
- `openL2CAPChannel` call sites: keep existing `#if !os(macOS)` guards
- Stored properties (`supportedL2CAPPSMs`, `openChannels`): no `@available` annotation (Swift doesn't allow it on stored properties); use `UInt16` as the underlying type since `CBL2CAPPSM` is just `UInt16`

## Implementation Order

1. Create `CBML2CAPChannel.swift` (protocol + both implementations)
2. Remove typealias from `CBMManagerTypes.swift`
3. Add delegate hook to `CBMPeripheralSpecDelegate.swift`
4. Add PSM config + simulation helpers to `CBMPeripheralSpec.swift`
5. Update `CBMCentralManagerNative.swift` (wrap native channels)
6. Implement `openL2CAPChannel` in `CBMCentralManagerMock.swift` + cleanup on disconnect
7. Fix `CBMPeripheralPreview.swift`
8. Update documentation
9. Add tests

## Testing Strategy

Add `Example/Tests/L2CAPChannelTest.swift` following existing patterns in `NormalBehaviorTest.swift`:

| Test Case | What it verifies |
|---|---|
| `testOpenL2CAPChannelSuccess` | Spec delegate returns `.success`, delegate receives non-nil channel with correct PSM |
| `testOpenL2CAPChannelRejected` | Spec delegate returns `.failure`, delegate receives nil channel + error |
| `testOpenL2CAPChannelUnsupportedPSM` | PSM not in `supportedL2CAPPSMs`, delegate receives error |
| `testOpenL2CAPChannelWhenDisconnected` | No callback when peripheral not connected |
| `testSimulateL2CAPData` | Use `simulateL2CAPData`, verify app reads from `inputStream` |
| `testAppWritesToL2CAPChannel` | App writes to `outputStream`, verify readable from `remoteInputStream` |
| `testSimulateL2CAPChannelClose` | Streams are closed after `simulateL2CAPChannelClose` |
| `testL2CAPChannelClosedOnDisconnect` | Channels cleaned up when peripheral disconnects |
| `testL2CAPChannelClosedOnPowerOff` | Channels cleaned up on `simulatePowerOff` |

## Verification

1. Build the library: `xcodebuild build -scheme CoreBluetoothMock -destination 'platform=iOS Simulator,name=iPhone 15'`
2. Run existing tests to confirm no regressions
3. Run new L2CAP tests
4. Verify the Example app compiles (it uses `CoreBluetoothTypeAliases.swift` which re-aliases `CBML2CAPChannel`)
