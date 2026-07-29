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

import UIKit

class BlinkyPeripheral: NSObject, CBPeripheralDelegate {
    
    // MARK: - Blinky services and characteristics Identifiers

    public static let nordicBlinkyServiceUUID  = CBUUID(string: "00001523-1212-EFDE-1523-785FEABCD123")
    public static let buttonCharacteristicUUID = CBUUID(string: "00001524-1212-EFDE-1523-785FEABCD123")
    public static let ledCharacteristicUUID    = CBUUID(string: "00001525-1212-EFDE-1523-785FEABCD123")

    // A proprietary variant of the Blinky protocol running over an L2CAP
    // Connection Oriented Channel. The service contains a single read-only
    // characteristic returning the PSM of the channel (UInt16, little endian).
    // LED commands and button notifications are single bytes sent over the
    // channel streams: 0x01 = LED on / button pressed, 0x00 = off / released.
    public static let l2capBlinkyServiceUUID   = CBUUID(string: "00002523-1212-EFDE-1523-785FEABCD123")
    public static let l2capPSMCharacteristicUUID = CBUUID(string: "00002524-1212-EFDE-1523-785FEABCD123")
    
    // MARK: - Properties

    private let blinkyManager                 : BlinkyManager
    let basePeripheral                        : CBPeripheral
    public private(set) var advertisedName    : String
    public private(set) var isConnectable     : Bool
    public private(set) var RSSI              : NSNumber
    /// Whether the device implements the Blinky protocol over an L2CAP
    /// channel, based on the advertised services.
    public private(set) var supportsL2CAP     : Bool
    
    // MARK: - Computed variables
    
    /// Whether the device is in connected state, or not.
    public var isConnected: Bool {
        return basePeripheral.state == .connected
    }

    // MARK: - Characteristic properties

    private var buttonCharacteristic: CBCharacteristic?
    private var ledCharacteristic   : CBCharacteristic?

    // MARK: - L2CAP properties

    private var psmCharacteristic   : CBCharacteristic?
    /// The open L2CAP channel, when the device communicates over L2CAP.
    public private(set) var l2capChannel: CBL2CAPChannel?
    /// The PSM of the L2CAP channel, read from the PSM characteristic.
    public private(set) var l2capPSM: CBL2CAPPSM?
    
    // MARK: - Public API

    var state: CBPeripheralState {
        return basePeripheral.state
    }
    
    /// Creates the BlinkyPeripheral based on the received peripheral and advertising data.
    /// The device name is obtained from the advertising data, instead of CBPeripheral's name
    /// property to avoid caching problems.
    /// - Parameters:
    ///   - peripheral: The underlying peripheral.
    ///   - data: The latest advertisement data of the device.
    ///   - currentRSSI: The most recent RSSI value.
    ///   - manager: The ``BlinkyManager`` instance.
    init(withPeripheral peripheral: CBPeripheral,
         advertisementData data: [String : Any],
         andRSSI currentRSSI: NSNumber,
         using manager: BlinkyManager) {
        self.blinkyManager = manager
        self.basePeripheral = peripheral
        self.RSSI = currentRSSI
        self.advertisedName = data[CBAdvertisementDataLocalNameKey] as? String ?? "Unknown Device".localized
        self.isConnectable  = data[CBAdvertisementDataIsConnectable] as? Bool ?? false
        let advertisedServices = data[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID]
        self.supportsL2CAP = advertisedServices?.contains(BlinkyPeripheral.l2capBlinkyServiceUUID) ?? false
        super.init()
        peripheral.delegate = self

        _ = manager.onStateChange { [weak self] state in
            if let self = self, state != .poweredOn {
                self.post(.blinkyDidDisconnect(self, error: nil))
            }
        }
        _ = onDisconnected { [weak self] _ in
            self?.closeL2CAPChannel()
        }
        _ = onConnected { [weak self] in
            // The peripheral has connected for the first time,
            // or it has been reconnected automatically using
            // Auto Connect feature.
            //
            // NOTE
            // In any way we have to discover services and characteristics,
            // despite the fact that the basePeripheral.services may not be nil
            // if the device got reconnected.
            // For non-bonded devices the previous state of isNotifying state
            // is cached and is no longer valid.
            // Even though some attributes would work, it's better to discover
            // them again.
            //
            // Tested on iOS 18.3.2.
            if let self = self {
                if self.supportsL2CAP {
                    self.discoverL2CAPBlinkyService()
                } else {
                    self.discoverBlinkyServices()
                }
            }
        }
    }
    
    convenience init(withConnectedPeripheral peripheral: CBPeripheral,
         using manager: BlinkyManager) {
        self.init(withPeripheral: peripheral,
                  advertisementData: [
                    CBAdvertisementDataLocalNameKey : peripheral.name ?? "Unknown Device".localized,
                    CBAdvertisementDataIsConnectable : true
                  ],
                  andRSSI: -128,
                  using: manager)
    }

    /// Connects to the Blinky device.
    func connect() {
        blinkyManager.connect(self)
    }

    /// Cancels existing or pending connection.
    func disconnect() {
        blinkyManager.disconnect(self)
    }
    
    override var description: String {
        return "\(advertisedName) (\(basePeripheral.state)"
    }
    
    // MARK: - Blinky API
    
    /// Reads value of LED Characteristic. If such characteristic was not
    /// found, this method does nothing. If it was found, but does not have
    /// read property, the delegate will be notified with isOn = false.
    public func readLEDValue() {
        if let ledCharacteristic = ledCharacteristic {
            if ledCharacteristic.properties.contains(.read) {
                print("Reading LED characteristic...")
                basePeripheral.readValue(for: ledCharacteristic)
            } else {
                print("Can't read LED state")
                post(.ledState(of: self, didChangeTo: nil))
            }
        }
    }
    
    /// Reads value of Button Characteristic. If such characteristic was not
    /// found, this method does nothing. If it was found, but does not have
    /// read property, the delegate will be notified with isPressed = false.
    public func readButtonValue() {
        if let buttonCharacteristic = buttonCharacteristic {
            if buttonCharacteristic.properties.contains(.read) {
                print("Reading Button characteristic...")
                basePeripheral.readValue(for: buttonCharacteristic)
            } else {
                print("Can't read Button state")
                post(.buttonState(of: self, didChangeTo: false))
            }
        }
    }
    
    /// Sends a request to turn the LED on.
    public func turnOnLED() {
        writeLEDCharacteristic(withValue: Data([0x1]))
    }
    
    /// Sends a request to turn the LED off.
    public func turnOffLED() {
        writeLEDCharacteristic(withValue: Data([0x0]))
    }
    
    // MARK: - Implementation
    
    /// Starts service discovery, only for LED Button Service.
    private func discoverBlinkyServices() {
        print("Discovering LED Button service...")
        basePeripheral.delegate = self
        basePeripheral.discoverServices([BlinkyPeripheral.nordicBlinkyServiceUUID])
    }

    /// Starts service discovery for the L2CAP Blinky Service, which contains
    /// the PSM of the L2CAP channel used for Blinky communication.
    private func discoverL2CAPBlinkyService() {
        print("Discovering L2CAP Blinky service...")
        basePeripheral.delegate = self
        basePeripheral.discoverServices([BlinkyPeripheral.l2capBlinkyServiceUUID])
    }
    
    /// Starts characteristic discovery for LED and Button Characteristics.
    /// - Parameter service: The instance of a service in which characteristics will
    ///                      be discovered.
    private func discoverCharacteristicsForBlinkyService(_ service: CBService) {
        print("Discovering LED and Button characteristics...")
        basePeripheral.discoverCharacteristics(
            [BlinkyPeripheral.buttonCharacteristicUUID, BlinkyPeripheral.ledCharacteristicUUID],
            for: service)
    }
    
    /// Enables notification for given characteristic.
    /// If the characteristic does not have notify property, this method will
    /// post blinkyDidConnect event and try to read values
    /// of LED and Button.
    /// - Parameter characteristic: Characteristic to be enabled.
    private func enableButtonNotifications() {
        if let buttonCharacteristic = buttonCharacteristic,
           buttonCharacteristic.properties.contains(.notify) {
            print("Enabling notifications for characteristic...")
            basePeripheral.setNotifyValue(true, for: buttonCharacteristic)
        } else {
            post(.blinky(self,
                    didBecameReadyWithLedSupported: ledCharacteristic != nil,
                    buttonSupported: buttonCharacteristic != nil)
            )
            readButtonValue()
            readLEDValue()
        }
    }
    
    /// Writes the value to the LED characteristic. Acceptable value
    /// is 1-byte long, with 0x00 to disable and 0x01 to enable the LED.
    /// If there is no LED characteristic, this method does nothing.
    /// If the characteristic does not have any of write properties
    /// this method also does nothing.
    ///
    /// If the device communicates over L2CAP, the value is written to the
    /// channel's output stream instead.
    /// - Parameter value: Data to be written to the LED characteristic.
    private func writeLEDCharacteristic(withValue value: Data) {
        if supportsL2CAP {
            writeLEDValueOverL2CAP(value)
            return
        }
        if let ledCharacteristic = ledCharacteristic {
            if ledCharacteristic.properties.contains(.write) {
                print("Writing LED value (with response)...")
                basePeripheral.writeValue(value, for: ledCharacteristic, type: .withResponse)
            } else if ledCharacteristic.properties.contains(.writeWithoutResponse) {
                print("Writing LED value... (without response)")
                basePeripheral.writeValue(value, for: ledCharacteristic, type: .withoutResponse)
                // peripheral(_:didWriteValueFor:error) will not be called after write without response
                // we are calling the delegate here
                didWriteValueToLED(value)
            } else {
                print("LED Characteristic is not writable")
            }
        }
    }
    
    /// Writes the LED value to the output stream of the L2CAP channel.
    /// - Parameter value: Data to be sent over the channel.
    private func writeLEDValueOverL2CAP(_ value: Data) {
        guard let channel = l2capChannel, !value.isEmpty else {
            return
        }
        print("Writing LED value over L2CAP...")
        let bytesWritten = value.withUnsafeBytes { (pointer: UnsafeRawBufferPointer) -> Int in
            guard let bytes = pointer.bindMemory(to: UInt8.self).baseAddress else {
                return 0
            }
            return channel.outputStream.write(bytes, maxLength: value.count)
        }
        if bytesWritten == value.count {
            // Streams provide no write acknowledgement; report the new state
            // just like a write without response does.
            didWriteValueToLED(value)
        }
    }

    /// Closes the streams of the open L2CAP channel, if any.
    private func closeL2CAPChannel() {
        guard let channel = l2capChannel else {
            return
        }
        print("Closing L2CAP channel...")
        channel.inputStream.close()
        channel.inputStream.remove(from: .main, forMode: .default)
        channel.outputStream.close()
        channel.outputStream.remove(from: .main, forMode: .default)
        l2capChannel = nil
        l2capPSM = nil
        psmCharacteristic = nil
    }

    /// A callback called when the LED value has been written.
    /// - Parameter value: The data written.
    private func didWriteValueToLED(_ value: Data) {
        guard value.count == 1 else {
            return
        }
        print("LED value written \(value[0])")
        post(.ledState(of: self, didChangeTo: value[0] == 0x01))
    }
    
    /// A callback called when the Button characteristic value has changed.
    /// - Parameter value: The data received.
    private func didReceiveButtonNotification(withValue value: Data) {
        guard value.count == 1 else {
            return
        }
        print("Button value changed to: \(value[0])")
        post(.buttonState(of: self, didChangeTo: value[0] == 0x01))
    }
    
    // MARK: - NSObject protocols
    
    override func isEqual(_ object: Any?) -> Bool {
        if let peripheralObject = object as? BlinkyPeripheral {
            return peripheralObject.basePeripheral.identifier == basePeripheral.identifier
        }
        if let peripheralObject = object as? CBPeripheral {
            return peripheralObject.identifier == basePeripheral.identifier
        }
        return false
    }
    
    // MARK: - CBCentralManagerDelegate
    
    func centralManager(_ central: CBCentralManager,
                        didFailToConnect peripheral: CBPeripheral,
                        error: Error?) {
        if peripheral.identifier == basePeripheral.identifier {
            if let error = error {
                print("Connection failed: \(error.localizedDescription)")
            } else {
                print("Connection failed: No error")
            }
        }
    }
    
    // MARK: - CBPeripheralDelegate
    
    func peripheral(_ peripheral: CBPeripheral,
                    didUpdateValueFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard error == nil else {
            print("Reading value failed: \(error!.localizedDescription)")
            post(.blinkyDidFailToConnect(self, error: error))
            disconnect()
            return
        }
        if characteristic == buttonCharacteristic {
            if let value = characteristic.value {
                didReceiveButtonNotification(withValue: value)
            }
        } else if characteristic == ledCharacteristic {
            if let value = characteristic.value {
                didWriteValueToLED(value)
            }
        } else if characteristic == psmCharacteristic {
            if let value = characteristic.value, value.count >= 2 {
                let psm = CBL2CAPPSM(value[0]) | (CBL2CAPPSM(value[1]) << 8)
                print("PSM read: \(psm), opening L2CAP channel...")
                l2capPSM = psm
                basePeripheral.openL2CAPChannel(psm)
            }
        }
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didOpen channel: CBL2CAPChannel?, error: Error?) {
        guard error == nil, let channel = channel else {
            print("Opening L2CAP channel failed: \(error?.localizedDescription ?? "No error")")
            post(.blinkyDidFailToConnect(self, error: error))
            disconnect()
            return
        }
        print("L2CAP channel open, PSM: \(channel.psm)")
        l2capChannel = channel
        // As with a physical device, the streams must be opened and, for
        // delegate events, scheduled on a RunLoop.
        channel.inputStream.delegate = self
        channel.inputStream.schedule(in: .main, forMode: .default)
        channel.inputStream.open()
        channel.outputStream.schedule(in: .main, forMode: .default)
        channel.outputStream.open()
        // The device is ready: the LED can be controlled and the button state
        // will be reported over the channel (the current state is sent by the
        // device immediately after the channel opens).
        post(.blinky(self,
                didBecameReadyWithLedSupported: true,
                buttonSupported: true)
        )
    }

    func peripheral(_ peripheral: CBPeripheral,
                    didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        guard error == nil else {
            print("Enabling notifications failed: \(error!.localizedDescription)")
            post(.blinkyDidFailToConnect(self, error: error))
            disconnect()
            return
        }
        if characteristic == buttonCharacteristic {
            #if swift(>=5.5)
            assert(characteristic.service?.isPrimary ?? false)
            assert(characteristic.service?.peripheral?.identifier == basePeripheral.identifier)
            #else
            assert(characteristic.service.isPrimary)
            assert(characteristic.service.peripheral.identifier == basePeripheral.identifier)
            #endif
            assert(characteristic.isNotifying)
            print("Button notifications enabled")
            post(.blinky(self,
                    didBecameReadyWithLedSupported: ledCharacteristic != nil,
                    buttonSupported: buttonCharacteristic != nil)
            )
            readButtonValue()
            readLEDValue()
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard error == nil else {
            print("Discovering services failed: \(error!.localizedDescription)")
            post(.blinkyDidFailToConnect(self, error: error))
            disconnect()
            return
        }
        if let services = peripheral.services {
            for service in services {
                if service.uuid == BlinkyPeripheral.l2capBlinkyServiceUUID {
                    print("L2CAP Blinky service found")
                    // Discover the characteristic containing the PSM of the
                    // L2CAP channel.
                    basePeripheral.discoverCharacteristics(
                        [BlinkyPeripheral.l2capPSMCharacteristicUUID],
                        for: service)
                    return
                }
                if service.uuid == BlinkyPeripheral.nordicBlinkyServiceUUID {
                    print("LED Button service found")
                    // Assert few assumptions. Note, that we're not checking
                    // if service.characteristics is nil, as this may not be true
                    // for reconnected devices (when Auto Reconnect feature is used).
                    assert(service.isPrimary)
                    #if swift(>=5.5)
                    assert(service.peripheral?.identifier == peripheral.identifier)
                    #else
                    assert(service.peripheral.identifier == peripheral.identifier)
                    #endif
                    // NOTE
                    // When a device is reconnected, the characteristics might be not nil.
                    // However, they have cached values of isNotifying, which may be wrong.
                    // We recommend to rediscover them again to get actual values.
                    discoverCharacteristicsForBlinkyService(service)
                    return
                }
            }
        }
        // Blinky service has not been found.
        print("Device not supported: Required service not found.")
        post(.blinky(self,
                didBecameReadyWithLedSupported: false,
                buttonSupported: false)
        )
    }
    
    func peripheral(_ peripheral: CBPeripheral,
                    didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard error == nil else {
            print("Discovering characteristics failed: \(error!.localizedDescription)")
            post(.blinkyDidFailToConnect(self, error: error))
            disconnect()
            return
        }
        if service.uuid == BlinkyPeripheral.l2capBlinkyServiceUUID {
            if let characteristic = service.characteristics?
                .first(where: { $0.uuid == BlinkyPeripheral.l2capPSMCharacteristicUUID }) {
                print("PSM characteristic found")
                psmCharacteristic = characteristic
                // Read the PSM of the L2CAP channel. The channel will be
                // opened when the value is received.
                basePeripheral.readValue(for: characteristic)
            } else {
                print("Device not supported: PSM characteristic not found.")
                post(.blinky(self,
                        didBecameReadyWithLedSupported: false,
                        buttonSupported: false)
                )
            }
            return
        }
        if let characteristics = service.characteristics {
            for characteristic in characteristics {
                assert(characteristic.service == service)
                if characteristic.uuid == BlinkyPeripheral.buttonCharacteristicUUID {
                    print("Button characteristic found")
                    buttonCharacteristic = characteristic
                } else if characteristic.uuid == BlinkyPeripheral.ledCharacteristicUUID {
                    print("LED characteristic found")
                    ledCharacteristic = characteristic
                }
            }
        }
        
        // If Button characteristic was found, try to enable notifications on it.
        if let _ = buttonCharacteristic {
            enableButtonNotifications()
        } else if let _ = ledCharacteristic {
            // else, notify the delegate and read LED state.
            post(.blinky(self,
                    didBecameReadyWithLedSupported: true,
                    buttonSupported: false)
            )
            readLEDValue()
        } else {
            print("Device not supported: Required characteristics not found.")
            post(.blinky(self,
                    didBecameReadyWithLedSupported: false,
                    buttonSupported: false)
            )
        }
    }
    
    func peripheral(_ peripheral: CBPeripheral,
                    didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        if let error = error {
            print("Writing value failed: \(error.localizedDescription)")
        }
        // LED value has been written, let's read it to confirm.
        if characteristic.properties.contains(.read) {
            readLEDValue()
        }
    }
}

// MARK: - StreamDelegate

extension BlinkyPeripheral: StreamDelegate {

    /// Handles events of the L2CAP channel streams.
    ///
    /// Every byte received from the device is a button state notification:
    /// 0x01 means the button was pressed, 0x00 that it was released.
    /// An end-of-stream event means the device has closed the channel.
    func stream(_ aStream: Stream, handle eventCode: Stream.Event) {
        switch eventCode {
        case .hasBytesAvailable:
            guard let inputStream = aStream as? InputStream else { return }
            var buffer = [UInt8](repeating: 0, count: 64)
            while inputStream.hasBytesAvailable {
                let bytesRead = inputStream.read(&buffer, maxLength: buffer.count)
                guard bytesRead > 0 else { break }
                for i in 0..<bytesRead {
                    didReceiveButtonNotification(withValue: Data([buffer[i]]))
                }
            }
        case .endEncountered, .errorOccurred:
            // The device has closed the channel.
            closeL2CAPChannel()
        default:
            break
        }
    }
}
