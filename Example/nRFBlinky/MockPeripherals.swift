/*
* Copyright (c) 2020, Nordic Semiconductor
* All rights reserved.
*
* Redistribution and use in source and binary forms, with or without modification,
* are permitted provided that the following conditions are met:
*
* 1. Redistributions of source code must retain the above copyright notice, this
*    list of conditions and the following disclaimer.
*
* 2. Redistributions in binary form must reproduce the above copyright notice, this
*    list of conditions and the following disclaimer in the documentation and/or
*    other materials provided with the distribution.
*
* 3. Neither the name of the copyright holder nor the names of its contributors may
*    be used to endorse or promote products derived from this software without
*    specific prior written permission.
*
* THIS SOFTWARE IS PROVIDED BY THE COPYRIGHT HOLDERS AND CONTRIBUTORS "AS IS" AND
* ANY EXPRESS OR IMPLIED WARRANTIES, INCLUDING, BUT NOT LIMITED TO, THE IMPLIED
* WARRANTIES OF MERCHANTABILITY AND FITNESS FOR A PARTICULAR PURPOSE ARE DISCLAIMED.
* IN NO EVENT SHALL THE COPYRIGHT HOLDER OR CONTRIBUTORS BE LIABLE FOR ANY DIRECT,
* INDIRECT, INCIDENTAL, SPECIAL, EXEMPLARY, OR CONSEQUENTIAL DAMAGES (INCLUDING, BUT
* NOT LIMITED TO, PROCUREMENT OF SUBSTITUTE GOODS OR SERVICES; LOSS OF USE, DATA, OR
* PROFITS; OR BUSINESS INTERRUPTION) HOWEVER CAUSED AND ON ANY THEORY OF LIABILITY,
* WHETHER IN CONTRACT, STRICT LIABILITY, OR TORT (INCLUDING NEGLIGENCE OR OTHERWISE)
* ARISING IN ANY WAY OUT OF THE USE OF THIS SOFTWARE, EVEN IF ADVISED OF THE
* POSSIBILITY OF SUCH DAMAGE.
*/

import Foundation
import CoreBluetoothMock

// MARK: - Mock nRF Blinky

extension CBMUUID {
    static let nordicBlinkyService  = CBMUUID(string: "00001523-1212-EFDE-1523-785FEABCD123")
    static let buttonCharacteristic = CBMUUID(string: "00001524-1212-EFDE-1523-785FEABCD123")
    static let ledCharacteristic    = CBMUUID(string: "00001525-1212-EFDE-1523-785FEABCD123")
}

extension CBMCharacteristicMock {
    
    static let buttonCharacteristic = CBMCharacteristicMock(
        type: .buttonCharacteristic,
        properties: [.notify, .read],
        descriptors: CBMClientCharacteristicConfigurationDescriptorMock()
    )

    static let ledCharacteristic = CBMCharacteristicMock(
        type: .ledCharacteristic,
        properties: [.write, .read]
    )
    
}

extension CBMServiceMock {

    static let blinkyService = CBMServiceMock(
        type: .nordicBlinkyService, primary: true,
        characteristics:
            .buttonCharacteristic,
            .ledCharacteristic
    )
    
}

private class BlinkyCBMPeripheralSpecDelegate: CBMPeripheralSpecDelegate {
    private var ledEnabled: Bool = false
    private var buttonPressed: Bool = false

    private var ledData: Data {
        return ledEnabled ? Data([0x01]) : Data([0x00])
    }
    
    private var buttonData: Data {
        return buttonPressed ? Data([0x01]) : Data([0x00])
    }

    func reset() {
        ledEnabled = false
        buttonPressed = false
        print("""
        ----------------------------------------
        *** Booting Mock LBS sample v1.0 ***
        Starting Bluetooth Peripheral LBS sample
        Bluetooth initialized
        Advertising successfully started
        ----------------------------------------
        """)
    }

    func peripheral(_ peripheral: CBMPeripheralSpec,
                    didReceiveReadRequestFor characteristic: CBMCharacteristicMock)
            -> Result<Data, Error> {
        if characteristic.uuid == .ledCharacteristic {
            return .success(ledData)
        } else {
            return .success(buttonData)
        }
    }
    
    func peripheral(_ peripheral: CBMPeripheralSpec,
                    didReceiveWriteRequestFor characteristic: CBMCharacteristicMock,
                    data: Data) -> Result<Void, Error> {
        if data.count > 0 {
            ledEnabled = data[0] != 0x00
        }
        return .success(())
    }
    
    func peripheral(_ peripheral: CBMPeripheralSpec, didDisconnect error: (any Error)?) {
        print("Central disconnected with error: \(error?.localizedDescription ?? "none")")
    }
}

let blinky = CBMPeripheralSpec
    .simulatePeripheral(proximity: .outOfRange)
    .advertising(
        advertisementData: [
            CBMAdvertisementDataLocalNameKey    : "nRF Blinky",
            CBMAdvertisementDataServiceUUIDsKey : [CBMUUID.nordicBlinkyService],
            CBMAdvertisementDataIsConnectable   : true as NSNumber
        ],
        withInterval: 0.250,
        alsoWhenConnected: false)
    .connectable(
        name: "nRF Blinky",
        services: [.blinkyService],
        delegate: BlinkyCBMPeripheralSpecDelegate(),
        connectionInterval: 0.150,
        supervisionTimeout: 0,
        mtu: 23)
    .build()

// This is how you may simulate Button click using a mock Blinky:
//
// blinky.simulateValueUpdate(Data([0x01]), for: .buttonCharacteristic)

// MARK: - Mock nRF Blinky over L2CAP

// The `blinky` device above emulates the real Nordic LED Button Service (LBS)
// firmware, which communicates over GATT. `l2capBlinky` below is a fictional
// variant that exposes the *same* functionality — controlling an LED and
// receiving button notifications — but over an L2CAP Connection Oriented
// Channel (CoC) instead of GATT characteristics. It demonstrates how to mock
// L2CAP communication.
//
// Protocol over the L2CAP stream (each message is a single byte):
//  * central → peripheral: 0x01 turns the LED on, 0x00 turns it off
//    (mirroring a GATT write of Data([0x01]) / Data([0x00]) to the LED
//    characteristic),
//  * peripheral → central: 0x01 means the button was pressed, 0x00 released.
//    On channel open the device sends the current button state.
//
// The device advertises with a proprietary L2CAP Blinky Service. The service
// contains a single read-only characteristic returning the PSM of the L2CAP
// channel (UInt16, little endian) — the common real-world pattern for PSM
// discovery, as dynamic PSMs are assigned at runtime on real devices.

/// The PSM (Protocol/Service Multiplexer) of the L2CAP channel published by
/// the mock nRF Blinky over L2CAP. Dynamic PSMs are in range 0x0080–0x00FF.
let l2capBlinkyPSM: CBML2CAPPSM = 0x0080

extension CBMUUID {
    /// A proprietary service marking devices supporting the Blinky protocol
    /// over an L2CAP channel.
    static let l2capBlinkyService = CBMUUID(string: "00002523-1212-EFDE-1523-785FEABCD123")
    /// A characteristic returning the PSM of the L2CAP channel (UInt16, LE).
    static let l2capPSMCharacteristic = CBMUUID(string: "00002524-1212-EFDE-1523-785FEABCD123")
}

extension CBMCharacteristicMock {

    static let l2capPSMCharacteristic = CBMCharacteristicMock(
        type: .l2capPSMCharacteristic,
        properties: [.read]
    )
}

extension CBMServiceMock {

    // A dedicated service instance for the L2CAP Blinky. A separate instance
    // (not a shared one) is required, as the library identifies services by
    // instance. All Blinky communication happens over L2CAP; GATT only
    // exposes the PSM of the channel.
    static let l2capBlinkyService = CBMServiceMock(
        type: .l2capBlinkyService, primary: true,
        characteristics: .l2capPSMCharacteristic
    )
}

/// Reads LED commands sent by the central over the peripheral-side endpoint of
/// an L2CAP channel.
///
/// The reader schedules the endpoint's `inputStream` on the main `RunLoop` and
/// reports every received byte. It only reads; button notifications are pushed
/// back to the central using ``CBMPeripheralSpec/simulateL2CAPData(_:onPSM:)``,
/// so the two directions never write to the same stream.
private class L2CAPBlinkyReader: NSObject, StreamDelegate {
    let channel: CBML2CAPChannelMock
    private let onCommand: (UInt8) -> Void

    init(channel: CBML2CAPChannelMock, onCommand: @escaping (UInt8) -> Void) {
        self.channel = channel
        self.onCommand = onCommand
        super.init()
        channel.inputStream.delegate = self
        channel.inputStream.schedule(in: .main, forMode: .default)
        channel.inputStream.open()
    }

    func close() {
        channel.inputStream.remove(from: .main, forMode: .default)
        channel.inputStream.close()
    }

    func stream(_ aStream: Stream, handle eventCode: Stream.Event) {
        guard eventCode.contains(.hasBytesAvailable),
              let inputStream = aStream as? InputStream else {
            return
        }
        var buffer = [UInt8](repeating: 0, count: 64)
        while inputStream.hasBytesAvailable {
            let bytesRead = inputStream.read(&buffer, maxLength: buffer.count)
            guard bytesRead > 0 else { break }
            for i in 0..<bytesRead {
                onCommand(buffer[i])
            }
        }
    }
}

// Not `private`, so unit tests can observe the LED state via `@testable import`.
class L2CAPBlinkyCBMPeripheralSpecDelegate: CBMPeripheralSpecDelegate {
    /// The current LED state, updated from commands received over L2CAP.
    private(set) var ledEnabled: Bool = false
    /// Called whenever the LED state changes, for observation in tests.
    var onLEDChange: ((Bool) -> Void)?
    /// When set, L2CAP channel open requests are rejected with this error,
    /// simulating a device refusing the channel (e.g. insufficient encryption).
    var channelOpenError: Error?
    private var buttonPressed: Bool = false
    /// Active readers, keyed by the peripheral-side channel endpoint.
    private var readers: [ObjectIdentifier: L2CAPBlinkyReader] = [:]

    func reset() {
        ledEnabled = false
        buttonPressed = false
        channelOpenError = nil
    }

    func peripheral(_ peripheral: CBMPeripheralSpec,
                    didReceiveReadRequestFor characteristic: CBMCharacteristicMock)
            -> Result<Data, Error> {
        if characteristic.uuid == .l2capPSMCharacteristic {
            // The PSM of the L2CAP channel, as UInt16, little endian.
            return .success(withUnsafeBytes(of: l2capBlinkyPSM.littleEndian) { Data($0) })
        }
        return .failure(CBMATTError(.readNotPermitted))
    }

    func peripheral(_ peripheral: CBMPeripheralSpec,
                    didReceiveL2CAPChannelOpenRequest psm: CBML2CAPPSM)
            -> Result<Void, Error> {
        if let error = channelOpenError {
            return .failure(error)
        }
        // Same as the default implementation: accept published PSMs.
        guard peripheral.l2capPSMs.contains(psm) else {
            return .failure(CBMError(.unknown))
        }
        return .success(())
    }

    func peripheral(_ peripheral: CBMPeripheralSpec,
                    didOpenL2CAPChannel channel: CBML2CAPChannelMock) {
        // Start reading LED commands from the central.
        readers[ObjectIdentifier(channel)] = L2CAPBlinkyReader(channel: channel) { [weak self] byte in
            self?.ledEnabled = byte != 0x00
            self?.onLEDChange?(byte != 0x00)
        }
        // Send the current button state as the initial snapshot.
        peripheral.simulateL2CAPData(Data([buttonPressed ? 0x01 : 0x00]),
                                     onPSM: channel.psm)
    }

    func peripheral(_ peripheral: CBMPeripheralSpec,
                    didCloseL2CAPChannel channel: CBML2CAPChannelMock) {
        readers.removeValue(forKey: ObjectIdentifier(channel))?.close()
    }
}

let l2capBlinkyDelegate = L2CAPBlinkyCBMPeripheralSpecDelegate()

let l2capBlinky = CBMPeripheralSpec
    .simulatePeripheral(proximity: .outOfRange)
    .advertising(
        advertisementData: [
            CBMAdvertisementDataLocalNameKey    : "nRF Blinky L2CAP",
            CBMAdvertisementDataServiceUUIDsKey : [CBMUUID.l2capBlinkyService],
            CBMAdvertisementDataIsConnectable   : true as NSNumber
        ],
        withInterval: 0.250,
        alsoWhenConnected: false)
    .connectable(
        name: "nRF Blinky L2CAP",
        services: [.l2capBlinkyService],
        delegate: l2capBlinkyDelegate,
        connectionInterval: 0.150,
        supervisionTimeout: 0,
        mtu: 23)
    .publishL2CAPChannel(withPSM: l2capBlinkyPSM)
    .build()

extension CBMPeripheralSpec {

    /// Simulates a button state change on the mock nRF Blinky over L2CAP.
    ///
    /// The new state is sent to all centrals with an open L2CAP channel as a
    /// single byte (0x01 pressed, 0x00 released).
    /// - Parameter pressed: Whether the button is pressed.
    func simulateL2CAPBlinkyButton(pressed: Bool) {
        simulateL2CAPData(Data([pressed ? 0x01 : 0x00]), onPSM: l2capBlinkyPSM)
    }
}

// This is how you may open the L2CAP channel and control the LED from an app:
//
// peripheral.openL2CAPChannel(l2capBlinkyPSM)
// // in peripheral(_:didOpen:error:), after opening channel.outputStream:
// channel.outputStream.write([0x01], maxLength: 1) // turn the LED on
//
// And how to simulate a button press from the peripheral side:
//
// l2capBlinky.simulateL2CAPBlinkyButton(pressed: true)

// MARK: - Mock Nordic HRM

extension CBMServiceMock {
    
    static let hrmService = CBMServiceMock(
        type: CBMUUID(string: "180D"), primary: true,
        characteristics:
            CBMCharacteristicMock(
                type: CBMUUID(string: "2A37"), // Heart Rate Measurement
                properties: [.notify],
                descriptors: CBMClientCharacteristicConfigurationDescriptorMock()
            ),
            CBMCharacteristicMock(
                type: CBMUUID(string: "2A38"), // Body Sensor Location
                properties: [.read]
            )
    )
    
}

private struct DummyCBMPeripheralSpecDelegate: CBMPeripheralSpecDelegate {
    // Let's use default implementation.
    // The HRM will not show up in the scan result, as it
    // doesn't advertise with Nordic LED Button service.
    // If you uncomment the line below, and try to connect,
    // connection will fail on "Device not supported" error.
}

let hrm = CBMPeripheralSpec
    .simulatePeripheral(proximity: .outOfRange)
    .advertising(
        advertisementData: [
            CBMAdvertisementDataLocalNameKey : "NordicHRM",
            CBMAdvertisementDataServiceUUIDsKey : [
                CBMUUID(string: "180D"), // Heart Rate
                CBMUUID(string: "180A"), // Device Information
                // BlinkyPeripheral.nordicBlinkyServiceUUID // <- this line
            ],
            CBMAdvertisementDataIsConnectable : true as NSNumber
        ],
        withInterval: 0.100)
    .connectable(
        name: "NordicHRM",
        services: [.hrmService],
        delegate: DummyCBMPeripheralSpecDelegate(),
        connectionInterval: 0.250,
        mtu: 251)
    .build()

// MARK: - Physical Web Beacon

let thingy = CBMPeripheralSpec
    .simulatePeripheral(proximity: .outOfRange)
    .advertising(
        advertisementData: [
            CBMAdvertisementDataServiceUUIDsKey : [
                CBMUUID(string: "FEAA")  // Eddystone
            ],
            CBMAdvertisementDataServiceDataKey : [
                // Physical Web beacon: 10ee03676f2e676c2f7049576466972
                // type: URL
                // TX Power: -18 dBm
                // URL: https://goo.gl/pIWdir -> Thingy:52
                CBMUUID(string: "FEAA") : Data(base64Encoded: "EO4DZ28uZ2wvcElXZGaXIA==")
            ]
        ],
        withInterval: 0.250,
        alsoWhenConnected: true)
    .advertising(
        advertisementData: [
            CBMAdvertisementDataServiceUUIDsKey : [
                CBMUUID(string: "EF680100-9B35-4933-9B10-52FFA9740042")],
            CBMAdvertisementDataIsConnectable : true as NSNumber,
            CBMAdvertisementDataManufacturerDataKey : Data([0x59, 0x00, 0x5E, 0x91, 0xD9, 0xC3]),
            CBMAdvertisementDataLocalNameKey : "Thingy:52",
        ],
        withInterval: 0.100,
        delay: 2.0)
    .build()

// MARK: - A device with 2 batteries

extension CBMUUID {
    static let batteryService             = CBMUUID(string: "180F")
    static let batteryLevelCharacteristic = CBMUUID(string: "2A19")
    static let characteristicUserDesr     = CBMUUID(string: "2901")
}

// The mocked Power Pack device has 2 batteries: primary and secondary.
// Battery Service specification allows only one Battery Level
// characteristic in each service, therefore below we define
// two Battery Services, one for each battery.
//
// The service instance cannot be reused, as each has its own unique
// identifier, that is used to distinguish them.

extension CBMCharacteristicMock {
    
    static let primaryBatteryLevelCharacteristic = CBMCharacteristicMock(
        type: .batteryLevelCharacteristic,
        properties: [.notify, .read],
        descriptors: CBMDescriptorMock(type: .characteristicUserDesr)
    )
    
    static let secondaryBatteryLevelCharacteristic = CBMCharacteristicMock(
        type: .batteryLevelCharacteristic,
        properties: [.notify, .read],
        descriptors: CBMDescriptorMock(type: .characteristicUserDesr)
    )
    
}

extension CBMServiceMock {

    static let primaryBatteryService = CBMServiceMock(
        type: .batteryService, primary: true,
        characteristics: .primaryBatteryLevelCharacteristic
    )
    
    static let secondaryBatteryService = CBMServiceMock(
        type: .batteryService, primary: true,
        characteristics: .secondaryBatteryLevelCharacteristic
    )
    
}

private class PowerPackCBMPeripheralSpecDelegate: CBMPeripheralSpecDelegate {
    private var primaryBatteryLevel: UInt8 = 75
    private var secondaryBatteryLevel: UInt8 = 100
    
    private var primaryBatteryLevelData: Data {
        return Data([primaryBatteryLevel])
    }
    
    private var secondaryBatteryLevelData: Data {
        return Data([secondaryBatteryLevel])
    }
    
    func peripheral(_ peripheral: CBMPeripheralSpec,
                    didReceiveReadRequestFor characteristic: CBMCharacteristicMock)
            -> Result<Data, Error> {
        if characteristic == CBMCharacteristicMock.primaryBatteryLevelCharacteristic {
            return .success(primaryBatteryLevelData)
        }
        if characteristic == CBMCharacteristicMock.secondaryBatteryLevelCharacteristic {
            return .success(secondaryBatteryLevelData)
        }
        return .failure(CBMATTError(.invalidHandle))
    }
    
    func peripheral(_ peripheral: CBMPeripheralSpec,
                    didReceiveReadRequestFor descriptor: CBMDescriptorMock)
            -> Result<Data, Error> {
        if descriptor.characteristic == CBMCharacteristicMock.primaryBatteryLevelCharacteristic {
            return .success("Primary".data(using: .utf8)!)
        }
        if descriptor.characteristic == CBMCharacteristicMock.secondaryBatteryLevelCharacteristic {
            return .success("Secondary".data(using: .utf8)!)
        }
        return .failure(CBMATTError(.invalidHandle))
    }
}

let powerPack = CBMPeripheralSpec
    .simulatePeripheral(proximity: .outOfRange)
    .advertising(
        advertisementData: [
            CBMAdvertisementDataLocalNameKey    : "Power Pack",
            CBMAdvertisementDataServiceUUIDsKey : [CBMUUID.batteryService],
            CBMAdvertisementDataIsConnectable   : true as NSNumber
        ],
        withInterval: 0.250)
    .connectable(
        name: "Power Pack",
        services: [
            .primaryBatteryService,
            .secondaryBatteryService,
        ],
        delegate: PowerPackCBMPeripheralSpecDelegate(),
        connectionInterval: 0.045,
        mtu: 186)
    .build()
