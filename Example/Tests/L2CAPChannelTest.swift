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

import XCTest
@testable import nRF_Blinky
@testable import CoreBluetoothMock

// MARK: - Delegate proxies

private class L2CAPManagerDelegate: CBMCentralManagerDelegate {
    var didUpdateState: ((CBMCentralManager) -> Void)?
    var didDiscover: ((CBMCentralManager, CBMPeripheral, [String: Any], NSNumber) -> Void)?
    var didConnect: ((CBMCentralManager, CBMPeripheral) -> Void)?
    var didDisconnect: ((CBMCentralManager, CBMPeripheral, Error?) -> Void)?

    func centralManagerDidUpdateState(_ central: CBMCentralManager) {
        didUpdateState?(central)
    }

    func centralManager(_ central: CBMCentralManager,
                        didDiscover peripheral: CBMPeripheral,
                        advertisementData: [String: Any],
                        rssi RSSI: NSNumber) {
        didDiscover?(central, peripheral, advertisementData, RSSI)
    }

    func centralManager(_ central: CBMCentralManager,
                        didConnect peripheral: CBMPeripheral) {
        didConnect?(central, peripheral)
    }

    func centralManager(_ central: CBMCentralManager,
                        didDisconnectPeripheral peripheral: CBMPeripheral,
                        error: Error?) {
        didDisconnect?(central, peripheral, error)
    }
}

private class L2CAPPeripheralDelegate: CBMPeripheralDelegate {
    var didOpenChannel: ((CBMPeripheral, CBML2CAPChannel?, Error?) -> Void)?

    @available(iOS 11.0, tvOS 11.0, watchOS 4.0, *)
    func peripheral(_ peripheral: CBMPeripheral,
                    didOpen channel: CBML2CAPChannel?, error: Error?) {
        didOpenChannel?(peripheral, channel, error)
    }
}

private class StreamDelegateProxy: NSObject, StreamDelegate {
    var onEvent: ((Stream, Stream.Event) -> Void)?

    func stream(_ aStream: Stream, handle eventCode: Stream.Event) {
        onEvent?(aStream, eventCode)
    }
}

// MARK: - Tests

/// Verifies mocking of L2CAP channels using the `l2capBlinky` mock device,
/// which exposes Blinky's LED/Button functionality over an L2CAP channel:
///  * central → peripheral: 0x01 turns the LED on, 0x00 turns it off,
///  * peripheral → central: 0x01 button pressed, 0x00 released (also on open).
@available(iOS 11.0, tvOS 11.0, watchOS 4.0, *)
class L2CAPChannelTest: XCTestCase {

    private let testPSM: CBML2CAPPSM = 0x0080       // Published by l2capBlinky.
    private let invalidPSM: CBML2CAPPSM = 0x00FF    // Not published.

    private var manager: CBMCentralManagerMock!
    private var managerDelegate: L2CAPManagerDelegate!
    private var peripheralDelegate: L2CAPPeripheralDelegate!
    /// Retains stream delegate proxies for the duration of a test, as
    /// `Stream.delegate` is an unowned reference.
    private var streamProxies: [StreamDelegateProxy] = []

    override func setUpWithError() throws {
        CBMCentralManagerMock.simulatePeripherals([l2capBlinky])
        CBMCentralManagerMock.simulateInitialState(.poweredOn)
        l2capBlinky.simulateProximityChange(.immediate)
        l2capBlinky.simulateReset()
        l2capBlinkyDelegate.onLEDChange = nil

        managerDelegate = L2CAPManagerDelegate()
        peripheralDelegate = L2CAPPeripheralDelegate()

        let poweredOn = XCTestExpectation(description: "Powered on")
        managerDelegate.didUpdateState = { central in
            if central.state == .poweredOn {
                poweredOn.fulfill()
            }
        }
        manager = CBMCentralManagerMock(delegate: managerDelegate, queue: .main)
        wait(for: [poweredOn], timeout: 2)
    }

    override func tearDownWithError() throws {
        // Can't call tearDownSimulation() as it would invalidate the app's
        // BlinkyManager. Powering off allows the next test to set peripherals.
        CBMCentralManagerMock.simulatePowerOff()
        manager = nil
        managerDelegate = nil
        peripheralDelegate = nil
        streamProxies.removeAll()
        l2capBlinkyDelegate.onLEDChange = nil
    }

    // MARK: - Helpers

    private func connect() -> CBMPeripheral {
        var discovered: CBMPeripheral!
        let found = XCTestExpectation(description: "Discovered")
        managerDelegate.didDiscover = { central, peripheral, _, _ in
            guard peripheral.identifier == l2capBlinky.identifier else { return }
            discovered = peripheral
            central.stopScan()
            found.fulfill()
        }
        manager.scanForPeripherals(withServices: nil)
        wait(for: [found], timeout: 3)

        let connected = XCTestExpectation(description: "Connected")
        managerDelegate.didConnect = { _, _ in connected.fulfill() }
        discovered.delegate = peripheralDelegate
        manager.connect(discovered)
        wait(for: [connected], timeout: 3)

        return discovered
    }

    /// Opens the L2CAP channel and opens the central-side streams.
    private func openChannel(on peripheral: CBMPeripheral) -> CBML2CAPChannel {
        var opened: CBML2CAPChannel!
        let channelOpened = XCTestExpectation(description: "Channel opened")
        peripheralDelegate.didOpenChannel = { _, channel, error in
            XCTAssertNil(error)
            XCTAssertNotNil(channel)
            opened = channel
            channelOpened.fulfill()
        }
        peripheral.openL2CAPChannel(testPSM)
        wait(for: [channelOpened], timeout: 3)

        opened.inputStream.open()
        opened.outputStream.open()
        return opened
    }

    /// Writes the given data to the stream.
    @discardableResult
    private func write(_ data: Data, to stream: OutputStream) -> Int {
        return data.withUnsafeBytes { (pointer: UnsafeRawBufferPointer) -> Int in
            guard let base = pointer.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return stream.write(base, maxLength: data.count)
        }
    }

    /// Reads `count` bytes from the stream, pumping the run loop while waiting.
    private func read(_ count: Int, from stream: InputStream,
                      timeout: TimeInterval = 3) -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: count)
        let deadline = Date(timeIntervalSinceNow: timeout)
        while data.count < count && Date() < deadline {
            if stream.hasBytesAvailable {
                let n = stream.read(&buffer, maxLength: count - data.count)
                guard n > 0 else { break }
                data.append(contentsOf: buffer[0..<n])
            } else {
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
            }
        }
        return data
    }

    // MARK: - Opening channels

    func testOpenL2CAPChannel() {
        let peripheral = connect()
        let channel = openChannel(on: peripheral)
        XCTAssertEqual(channel.psm, testPSM)
    }

    func testOpenL2CAPChannelInvalidPSM() {
        let peripheral = connect()

        let failed = XCTestExpectation(description: "Open failed")
        peripheralDelegate.didOpenChannel = { _, channel, error in
            XCTAssertNil(channel)
            XCTAssertNotNil(error)
            failed.fulfill()
        }
        peripheral.openL2CAPChannel(invalidPSM)
        wait(for: [failed], timeout: 3)
    }

    func testOpenL2CAPChannelRejectedByDevice() {
        let peripheral = connect()

        // The device refuses the channel, e.g. due to insufficient encryption.
        l2capBlinkyDelegate.channelOpenError = CBMATTError(.insufficientEncryption)
        defer { l2capBlinkyDelegate.channelOpenError = nil }

        let rejected = XCTestExpectation(description: "Open rejected")
        peripheralDelegate.didOpenChannel = { _, channel, error in
            XCTAssertNil(channel)
            XCTAssertEqual((error as? CBMATTError)?.code, .insufficientEncryption)
            rejected.fulfill()
        }
        peripheral.openL2CAPChannel(testPSM)
        wait(for: [rejected], timeout: 3)
    }

    func testOpenL2CAPChannelWhenNotConnected() {
        // Discover the device, but do not connect.
        var discovered: CBMPeripheral!
        let found = XCTestExpectation(description: "Discovered")
        managerDelegate.didDiscover = { central, peripheral, _, _ in
            guard peripheral.identifier == l2capBlinky.identifier else { return }
            discovered = peripheral
            central.stopScan()
            found.fulfill()
        }
        manager.scanForPeripherals(withServices: nil)
        wait(for: [found], timeout: 3)

        // Opening a channel on a disconnected peripheral is an API misuse
        // and must not deliver any callback.
        let noCallback = XCTestExpectation(description: "No callback")
        noCallback.isInverted = true
        discovered.delegate = peripheralDelegate
        peripheralDelegate.didOpenChannel = { _, _, _ in noCallback.fulfill() }
        discovered.openL2CAPChannel(testPSM)
        wait(for: [noCallback], timeout: 1)
    }

    // MARK: - Data exchange

    func testInitialButtonStateOnOpen() {
        let peripheral = connect()
        let channel = openChannel(on: peripheral)

        // On open, the device sends the current button state (released = 0x00).
        let initial = read(1, from: channel.inputStream)
        XCTAssertEqual(initial, Data([0x00]))
    }

    func testLEDControlCentralToPeripheral() {
        let peripheral = connect()
        let channel = openChannel(on: peripheral)

        // Turn the LED on by writing 0x01 to the channel.
        let ledOn = XCTestExpectation(description: "LED on")
        l2capBlinkyDelegate.onLEDChange = { isOn in
            if isOn { ledOn.fulfill() }
        }
        XCTAssertEqual(write(Data([0x01]), to: channel.outputStream), 1)
        wait(for: [ledOn], timeout: 3)
        XCTAssertTrue(l2capBlinkyDelegate.ledEnabled)

        // Turn the LED off by writing 0x00.
        let ledOff = XCTestExpectation(description: "LED off")
        l2capBlinkyDelegate.onLEDChange = { isOn in
            if !isOn { ledOff.fulfill() }
        }
        XCTAssertEqual(write(Data([0x00]), to: channel.outputStream), 1)
        wait(for: [ledOff], timeout: 3)
        XCTAssertFalse(l2capBlinkyDelegate.ledEnabled)
    }

    func testButtonNotificationPeripheralToCentral() {
        let peripheral = connect()
        let channel = openChannel(on: peripheral)

        // Drain the initial state byte.
        XCTAssertEqual(read(1, from: channel.inputStream), Data([0x00]))

        // Simulate a button press; the central should read 0x01.
        l2capBlinky.simulateL2CAPBlinkyButton(pressed: true)
        XCTAssertEqual(read(1, from: channel.inputStream), Data([0x01]))

        // Simulate release; the central should read 0x00.
        l2capBlinky.simulateL2CAPBlinkyButton(pressed: false)
        XCTAssertEqual(read(1, from: channel.inputStream), Data([0x00]))
    }

    func testSimulateArbitraryL2CAPData() {
        let peripheral = connect()
        let channel = openChannel(on: peripheral)

        // Drain the initial state byte.
        XCTAssertEqual(read(1, from: channel.inputStream), Data([0x00]))

        let payload = Data("hello from peripheral".utf8)
        l2capBlinky.simulateL2CAPData(payload, onPSM: testPSM)
        XCTAssertEqual(read(payload.count, from: channel.inputStream), payload)
    }

    // MARK: - Closing channels

    func testL2CAPChannelClosedOnDisconnect() {
        let peripheral = connect()
        let channel = openChannel(on: peripheral)
        // Drain the buffered initial state byte so the input stream can reach
        // its end after the peer closes.
        XCTAssertEqual(read(1, from: channel.inputStream), Data([0x00]))

        let streamEnded = expectStreamEnd(on: channel)
        let disconnected = XCTestExpectation(description: "Disconnected")
        managerDelegate.didDisconnect = { _, _, _ in disconnected.fulfill() }

        l2capBlinky.simulateDisconnection()
        wait(for: [streamEnded, disconnected], timeout: 3)

        XCTAssertEqual(channel.inputStream.streamStatus, .closed)
        XCTAssertEqual(channel.outputStream.streamStatus, .closed)
    }

    func testSimulateL2CAPDisconnection() {
        let peripheral = connect()
        let channel = openChannel(on: peripheral)
        // Drain the buffered initial state byte.
        XCTAssertEqual(read(1, from: channel.inputStream), Data([0x00]))

        let streamEnded = expectStreamEnd(on: channel)
        l2capBlinky.simulateL2CAPDisconnection(psm: testPSM)
        wait(for: [streamEnded], timeout: 3)

        XCTAssertEqual(channel.inputStream.streamStatus, .closed)
    }

    func testL2CAPChannelClosedOnPowerOff() {
        let peripheral = connect()
        let channel = openChannel(on: peripheral)
        // Drain the buffered initial state byte.
        XCTAssertEqual(read(1, from: channel.inputStream), Data([0x00]))

        let streamEnded = expectStreamEnd(on: channel)
        CBMCentralManagerMock.simulatePowerOff()
        wait(for: [streamEnded], timeout: 3)

        XCTAssertEqual(channel.inputStream.streamStatus, .closed)
        XCTAssertEqual(channel.outputStream.streamStatus, .closed)
    }

    /// Observes the central's input stream and fulfills when the peer closes it,
    /// then closes both central streams — the realistic app response to an
    /// end-of-stream event on a live L2CAP channel.
    private func expectStreamEnd(on channel: CBML2CAPChannel) -> XCTestExpectation {
        let streamEnded = XCTestExpectation(description: "Stream ended")
        let streamProxy = StreamDelegateProxy()
        streamProxies.append(streamProxy)
        streamProxy.onEvent = { stream, event in
            if event.contains(.hasBytesAvailable), let input = stream as? InputStream {
                var buffer = [UInt8](repeating: 0, count: 64)
                _ = input.read(&buffer, maxLength: buffer.count)
            }
            if event.contains(.endEncountered) || event.contains(.errorOccurred) {
                channel.inputStream.close()
                channel.outputStream.close()
                streamEnded.fulfill()
            }
        }
        channel.inputStream.delegate = streamProxy
        channel.inputStream.schedule(in: .main, forMode: .default)
        return streamEnded
    }
}
