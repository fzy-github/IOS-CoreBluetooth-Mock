# Mocking Bluetooth LE Devices

How to create mock peripherals to be used in tests.

## Overview

The ``CBMCentralManagerFactory`` provides two implementations of ``CBMCentralManager``:
* ``CBMCentralManagerNative``
* ``CBMCentralManagerMock``

The native implementation proxies all requests to the **CoreBluetooth** framework.

When the code runs on a simulator (or the `forceMock` parameter was set) a mock manager 
is created. Instead of physical devices, this manager interacts with mock implementations, 
defined as ``CBMPeripheralSpec``. Such peripheral specification should emulate the actual 
behavior of a real device as close as possible. 

### Defining a Mock Peripheral

To create a mock peripheral use
``CBMPeripheralSpec/simulatePeripheral(identifier:proximity:)``. This method returns a
``CBMPeripheralSpec/Builder`` instance which can set up advertisements and connection behavior.
Any number of such specifications can be defined.

Sample code:
```swift
let blinky = CBMPeripheralSpec
    .simulatePeripheral(proximity: .near)
    .advertising(
        advertisementData: [
            CBMAdvertisementDataLocalNameKey    : "nRF Blinky",
            CBMAdvertisementDataServiceUUIDsKey : [CBMUUID.nordicBlinkyService],
            CBMAdvertisementDataIsConnectable   : true as NSNumber
        ],
        withInterval: 0.250)
    .connectable(
        name: "nRF Blinky",
        services: [.blinkyService],
        delegate: BlinkyCBMPeripheralSpecDelegate(),
        connectionInterval: 0.045,
        mtu: 23)
    .build()
```

Such mock peripherals must be added to the simulation using
``CBMCentralManagerMock/simulatePeripherals(_:)``. 

```swift
CBMCentralManagerMock.simulatePeripherals([blinky])
```

From that moment simulated advertising starts and the device can be scanned or retrieved 
just like physical devices.

### Advertising

A mock peripheral may advertise with:
* static data with a fixed advertising interval, 
* *one-time* advertisements (`interval` set to 0),

Both types of advertisements can be delayed using the `delay` parameter.

The initial advertising configuration is set up using
``CBMPeripheralSpec/Builder/advertising(advertisementData:withInterval:delay:alsoWhenConnected:)``, 
which can be called multiple times, if required.

The advertisement data can be changed during the simulation using
``CBMPeripheralSpec/simulateAdvertisementChange(_:)``.

### Connection

The
``CBMPeripheralSpec/Builder/connectable(name:services:delegate:connectionInterval:supervisionTimeout:mtu:)`` or 
``CBMPeripheralSpec/Builder/connected(name:services:delegate:connectionInterval:supervisionTimeout:mtu:)``
methods allows to specify a ``CBMPeripheralSpecDelegate``. This object defines the behavior of the
mock peripheral, how will it respond to Bluetooth LE requests, a hard reset, etc. The implementation
should mimic the behavior of the real device as much as possible to make the tests reliable.

To test how the app handles connection interruptions, the mock connection can be terminated using
``CBMPeripheralSpec/simulateReset()``, ``CBMPeripheralSpec/simulateDisconnection(withError:)`` or
``CBMPeripheralSpec/simulateProximityChange(_:)`` with parameter ``CBMProximity/outOfRange``.

### L2CAP Channels

A mock peripheral may publish L2CAP channels using
``CBMPeripheralSpec/Builder/publishL2CAPChannel(withPSM:)``:

```swift
let device = CBMPeripheralSpec
    .simulatePeripheral(proximity: .near)
    // ... advertising and connectable configuration ...
    .publishL2CAPChannel(withPSM: 0x00C3)
    .build()
```

When the application opens a channel using ``CBMPeripheral/openL2CAPChannel(_:)``,
the ``CBMPeripheralSpecDelegate`` receives `peripheral(_:didReceiveL2CAPChannelOpenRequest:)`,
which may accept or reject the request. The default implementation accepts all
published PSMs. When accepted, a pair of connected ``CBML2CAPChannelMock`` endpoints
is created: the central-side endpoint is returned to the application's
``CBMPeripheralDelegate``, and the peripheral-side endpoint is delivered to
`peripheral(_:didOpenL2CAPChannel:)` of the spec delegate, where the mock
implementation can read and write data using the streams, emulating the real device:

```swift
func peripheral(_ peripheral: CBMPeripheralSpec,
                didOpenL2CAPChannel channel: CBML2CAPChannelMock) {
    channel.inputStream.open()
    channel.outputStream.open()
    // Read data written by the application from channel.inputStream and
    // write responses to channel.outputStream, e.g. using a StreamDelegate.
}
```

Data written to the ``CBML2CAPChannel/outputStream`` of one endpoint can be read
from the ``CBML2CAPChannel/inputStream`` of the other one, exactly as with a
physical connection. Open channels are closed automatically when the device
disconnects, notifying the spec delegate with `peripheral(_:didCloseL2CAPChannel:)`.

For simple cases you don't need to hold the endpoint at all. Just as
``CBMPeripheralSpec/simulateValueUpdate(_:for:)`` pushes a GATT notification,
``CBMPeripheralSpec/simulateL2CAPData(_:onPSM:)`` pushes data to every central
with an open channel on the given PSM, and
``CBMPeripheralSpec/simulateL2CAPDisconnection(psm:)`` closes the channel from
the peripheral side:

```swift
// Push data to the central; readable from the central's inputStream.
device.simulateL2CAPData(Data([0x01]), onPSM: 0x00C3)
// Close the channel from the peripheral side.
device.simulateL2CAPDisconnection(psm: 0x00C3)
```

A complete, runnable example is the `l2capBlinky` mock device in the nRF Blinky
sample (`Example/nRFBlinky/MockPeripherals.swift`). It mirrors the nRF Blinky's
LED-control and button-notification functionality, but over an L2CAP channel
instead of GATT characteristics, and is exercised by `L2CAPChannelTest`.
