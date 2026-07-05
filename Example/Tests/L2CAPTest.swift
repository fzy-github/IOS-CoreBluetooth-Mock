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

/// The PSM of the L2CAP channel published by the mock device used in this test.
private let testPSM: CBML2CAPPSM = 0x00C3
/// A PSM that is not published by the mock device.
private let unpublishedPSM: CBML2CAPPSM = 0x00C4

/// A mock peripheral implementation that captures the peripheral-side endpoint
/// of opened L2CAP channels, so the test can read and write data emulating
/// the remote device.
private class L2CAPCBMPeripheralSpecDelegate: CBMPeripheralSpecDelegate {
    private(set) var peripheralEndpoint: CBML2CAPChannelMock?
    var onChannelOpened: ((CBML2CAPChannelMock) -> ())?
    var onChannelClosed: ((CBML2CAPChannelMock) -> ())?

    func peripheral(_ peripheral: CBMPeripheralSpec,
                    didOpenL2CAPChannel channel: CBML2CAPChannelMock) {
        peripheralEndpoint = channel
        channel.inputStream.open()
        channel.outputStream.open()
        onChannelOpened?(channel)
    }

    func peripheral(_ peripheral: CBMPeripheralSpec,
                    didCloseL2CAPChannel channel: CBML2CAPChannelMock) {
        peripheralEndpoint = nil
        onChannelClosed?(channel)
    }
}

/// This test verifies mocking L2CAP channels.
///
/// A mock central manager opens an L2CAP channel to a mock peripheral,
/// exchanges data in both directions using the channel streams, and verifies
/// that the channel is closed when the device disconnects.
class L2CAPTest: XCTestCase {
    private var specDelegate: L2CAPCBMPeripheralSpecDelegate!
    private var device: CBMPeripheralSpec!

    override func setUpWithError() throws {
        specDelegate = L2CAPCBMPeripheralSpecDelegate()
        device = CBMPeripheralSpec
            .simulatePeripheral(proximity: .near)
            .connected(
                name: "L2CAP Echo",
                services: [
                    CBMServiceMock(type: CBMUUID(string: "180A"), primary: true)
                ],
                delegate: specDelegate,
                connectionInterval: 0.045,
                mtu: 23)
            .publishL2CAPChannel(withPSM: testPSM)
            .build()
        CBMCentralManagerMock.simulatePeripherals([device])
        CBMCentralManagerMock.simulateInitialState(.poweredOn)
    }

    override func tearDownWithError() throws {
        // We can't call CBMCentralManagerMock.tearDownSimulation() here.
        // That would invalidate the BlinkyManager in ScannerTableViewController.
        // The central manager must be reused, so let's just power mock off,
        // which will allow us to set different set of peripherals in another test.
        CBMCentralManagerMock.simulatePowerOff()
    }

    /// Connects to the mock device and returns the connected peripheral.
    private func connect(using manager: CBMCentralManagerMock,
                         managerDelegate: CBMCentralManagerDelegateProxy) -> CBMPeripheral? {
        let poweredOn = XCTestExpectation(description: "Powered On")
        managerDelegate.didUpdateState = { manager in
            if manager.state == .poweredOn {
                poweredOn.fulfill()
            }
        }
        manager.delegate = managerDelegate
        wait(for: [poweredOn], timeout: 1.0)

        // The device was created using .connected(...), so it is available
        // for retrieval without scanning.
        let peripherals = manager.retrievePeripherals(withIdentifiers: [device.identifier])
        XCTAssertEqual(peripherals.count, 1)
        guard let peripheral = peripherals.first else {
            return nil
        }

        let connected = XCTestExpectation(description: "Connected")
        managerDelegate.didConnect = { _, _ in
            connected.fulfill()
        }
        manager.connect(peripheral)
        wait(for: [connected], timeout: 1.0)
        XCTAssertEqual(peripheral.state, .connected)
        return peripheral
    }

    func testOpeningL2CAPChannelAndExchangingData() {
        let manager = CBMCentralManagerMock()
        let managerDelegate = CBMCentralManagerDelegateProxy()
        guard let peripheral = connect(using: manager, managerDelegate: managerDelegate) else {
            return
        }

        // Open the L2CAP channel using the published PSM.
        let channelOpened = XCTestExpectation(description: "Channel opened")
        var centralEndpoint: CBML2CAPChannel?
        let peripheralDelegate = CBMPeripheralDelegateProxyWithL2CAPChannel()
        peripheralDelegate.didOpenChannel = { _, channel, error in
            XCTAssertNil(error)
            XCTAssertNotNil(channel)
            XCTAssertEqual(channel?.psm, testPSM)
            centralEndpoint = channel
            channelOpened.fulfill()
        }
        peripheral.delegate = peripheralDelegate
        peripheral.openL2CAPChannel(testPSM)
        wait(for: [channelOpened], timeout: 1.0)

        guard let channel = centralEndpoint,
              let peripheralChannel = specDelegate.peripheralEndpoint else {
            XCTFail("L2CAP channel was not opened")
            return
        }
        XCTAssertEqual(peripheralChannel.psm, testPSM)

        // As with the native CBL2CAPChannel, streams must be opened before use.
        channel.inputStream.open()
        channel.outputStream.open()

        // Send data from the central to the peripheral.
        let request = Data([0x01, 0x02, 0x03, 0x04])
        XCTAssertEqual(write(request, to: channel.outputStream), request.count)
        XCTAssertEqual(read(from: peripheralChannel.inputStream, count: request.count), request)

        // Send data from the peripheral to the central.
        let response = Data([0x05, 0x06, 0x07, 0x08, 0x09])
        XCTAssertEqual(write(response, to: peripheralChannel.outputStream), response.count)
        XCTAssertEqual(read(from: channel.inputStream, count: response.count), response)
    }

    func testOpeningL2CAPChannelWithUnpublishedPSM() {
        let manager = CBMCentralManagerMock()
        let managerDelegate = CBMCentralManagerDelegateProxy()
        guard let peripheral = connect(using: manager, managerDelegate: managerDelegate) else {
            return
        }

        // Opening a channel with a PSM that was not published must fail.
        let openingFailed = XCTestExpectation(description: "Opening failed")
        let peripheralDelegate = CBMPeripheralDelegateProxyWithL2CAPChannel()
        peripheralDelegate.didOpenChannel = { _, channel, error in
            XCTAssertNil(channel)
            XCTAssertNotNil(error)
            openingFailed.fulfill()
        }
        peripheral.delegate = peripheralDelegate
        peripheral.openL2CAPChannel(unpublishedPSM)
        wait(for: [openingFailed], timeout: 1.0)
        XCTAssertNil(specDelegate.peripheralEndpoint)
    }

    func testL2CAPChannelClosesOnDisconnection() {
        let manager = CBMCentralManagerMock()
        let managerDelegate = CBMCentralManagerDelegateProxy()
        guard let peripheral = connect(using: manager, managerDelegate: managerDelegate) else {
            return
        }

        // Open the L2CAP channel.
        let channelOpened = XCTestExpectation(description: "Channel opened")
        var centralEndpoint: CBML2CAPChannel?
        let peripheralDelegate = CBMPeripheralDelegateProxyWithL2CAPChannel()
        peripheralDelegate.didOpenChannel = { _, channel, error in
            XCTAssertNil(error)
            centralEndpoint = channel
            channelOpened.fulfill()
        }
        peripheral.delegate = peripheralDelegate
        peripheral.openL2CAPChannel(testPSM)
        wait(for: [channelOpened], timeout: 1.0)

        guard let channel = centralEndpoint else {
            XCTFail("L2CAP channel was not opened")
            return
        }
        channel.inputStream.open()
        channel.outputStream.open()

        // Simulate the device disconnecting. The channel must get closed
        // and the mock delegate notified.
        let channelClosed = XCTestExpectation(description: "Channel closed")
        specDelegate.onChannelClosed = { closedChannel in
            XCTAssertEqual(closedChannel.psm, testPSM)
            channelClosed.fulfill()
        }
        let disconnected = XCTestExpectation(description: "Disconnected")
        managerDelegate.didDisconnect = { _, _, _, _, error in
            XCTAssertNotNil(error)
            disconnected.fulfill()
        }
        device.simulateDisconnection()
        wait(for: [channelClosed, disconnected], timeout: 1.0)

        XCTAssertEqual(channel.inputStream.streamStatus, .closed)
        XCTAssertEqual(channel.outputStream.streamStatus, .closed)
    }

    // MARK: - Stream helpers

    /// Writes the given data to the stream.
    /// - Returns: The number of bytes written.
    private func write(_ data: Data, to stream: OutputStream) -> Int {
        return data.withUnsafeBytes { (pointer: UnsafeRawBufferPointer) -> Int in
            guard let bytes = pointer.bindMemory(to: UInt8.self).baseAddress else {
                return 0
            }
            return stream.write(bytes, maxLength: data.count)
        }
    }

    /// Reads the given number of bytes from the stream, running the run loop
    /// while waiting for the data to arrive.
    private func read(from stream: InputStream, count: Int,
                      timeout: TimeInterval = 1.0) -> Data {
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: count)
        let deadline = Date(timeIntervalSinceNow: timeout)
        while data.count < count && Date() < deadline {
            if stream.hasBytesAvailable {
                let bytesRead = stream.read(&buffer, maxLength: count - data.count)
                guard bytesRead > 0 else { break }
                data.append(contentsOf: buffer[0..<bytesRead])
            } else {
                RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.02))
            }
        }
        return data
    }

}
