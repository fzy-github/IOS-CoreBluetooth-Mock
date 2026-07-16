# ``CoreBluetoothMock/CBMPeripheral``

## Topics

### Identifying a Peripheral

- ``identifier``
- ``name``
- ``delegate``

### Discovering Services

- ``discoverServices(_:)``
- ``discoverIncludedServices(_:for:)``
- ``services``

### Discovering Characteristics and Descriptors

- ``discoverCharacteristics(_:for:)``
- ``discoverDescriptors(for:)``

### Reading Characteristic and Descriptor Values

- ``readValue(for:)-1hqxp``
- ``readValue(for:)-3xyb1``

### Writing Characteristic and Descriptor Values

- ``writeValue(_:for:type:)``
- ``writeValue(_:for:)``
- ``maximumWriteValueLength(for:)``
- ``CBMCharacteristicWriteType``

### Setting Notifications for a Characteristic’s Value

- ``setNotifyValue(_:for:)``

### Monitoring a Peripheral’s Connection State

- ``state``
- ``CBMPeripheralState``
- ``canSendWriteWithoutResponse``

### Accessing a Peripheral’s Signal Strength

- ``readRSSI()``

### Working with L2CAP Channels

An L2CAP channel can be opened to a mock peripheral that published one using
``CBMPeripheralSpec/Builder/publishL2CAPChannel(withPSM:)``. The channel is
returned as a ``CBML2CAPChannelMock``, with the streams connected to the
peripheral-side endpoint delivered to `peripheral(_:didOpenL2CAPChannel:)`
of ``CBMPeripheralSpecDelegate``.
On physical devices the native `CBL2CAPChannel` is returned.

- ``openL2CAPChannel(_:)``
- ``CBML2CAPPSM``
- ``CBML2CAPChannel``
- ``CBML2CAPChannelMock``

### Working with Apple Notification Center Service (ANCS)

- ``ancsAuthorized``
