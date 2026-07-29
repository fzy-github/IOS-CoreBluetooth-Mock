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

/// This test simulates the full L2CAP Blinky flow through the app:
/// discovery → selection → the L2CAP screen is pushed, the app connects,
/// reads the PSM characteristic, opens the L2CAP channel, controls the LED
/// and receives button notifications over the channel streams.
class L2CAPScreenTest: XCTestCase {

    override func setUpWithError() throws {
        // Only the L2CAP variant of the Blinky is simulated in this test,
        // so the discovery callback below fires for the right device.
        CBMCentralManagerMock.simulatePeripherals([l2capBlinky])
        CBMCentralManagerMock.simulateInitialState(.poweredOn)
    }

    override func tearDownWithError() throws {
        // We can't call CBMCentralManagerMock.tearDownSimulation() here.
        // That would invalidate the BlinkyManager in ScannerTableViewController.
        // The central manager must be reused, so let's just power mock off,
        // which will allow us to set different set of peripherals in another test.
        CBMCentralManagerMock.simulatePowerOff()
        l2capBlinkyDelegate.onLEDChange = nil
    }

    func testL2CAPBlinkyScreen() {
        // Set up the device in range.
        l2capBlinky.simulateProximityChange(.immediate)
        l2capBlinky.simulateReset()

        // Wait until the L2CAP Blinky is found.
        var target: BlinkyPeripheral?
        let found = XCTestExpectation(description: "Device found")
        Sim.onBlinkyDiscovery { blinky in
            XCTAssertEqual(blinky.advertisedName, "nRF Blinky L2CAP")
            XCTAssertTrue(blinky.supportsL2CAP)
            target = blinky
            found.fulfill()
        }
        wait(for: [found], timeout: 3)
        XCTAssertNotNil(target, "nRF Blinky L2CAP not found. Make sure you run the test on a simulator.")
        guard let target = target else {
            // Going further would cause a crash.
            return
        }

        // Register observers before selecting the device: the initial button
        // state is sent by the peripheral immediately when the channel opens.
        let connected = XCTestExpectation(description: "Connected")
        let ready = XCTestExpectation(description: "Ready")
        let buttonReleased = XCTestExpectation(description: "Initial button state received")
        let connectionObserver = target.onConnected {
            connected.fulfill()
        }
        let readyObserver = target.onReady { ledSupported, buttonSupported in
            if ledSupported && buttonSupported {
                ready.fulfill()
            }
        }
        let initialButtonObserver = target.onButtonStateDidChange { isPressed in
            if isPressed == false {
                buttonReleased.fulfill()
            }
        }

        // Select found device. The scanner routes L2CAP devices to the
        // L2CAP Blinky screen, which connects on appearing.
        Sim.post(.selectPeripheral(target))

        wait(for: [connected, ready, buttonReleased], timeout: 3)
        Sim.dispose(connectionObserver)
        Sim.dispose(readyObserver)
        Sim.dispose(initialButtonObserver)

        // The PSM was read from the GATT characteristic and the channel is open.
        XCTAssertEqual(target.l2capPSM, l2capBlinkyPSM)
        XCTAssertNotNil(target.l2capChannel)

        // The L2CAP screen should have been pushed by the scanner.
        let appDelegate = UIApplication.shared.delegate as! AppDelegate
        let navigationController = appDelegate.window!.rootViewController as! UINavigationController
        guard let controller = navigationController.topViewController as? L2CAPBlinkyViewController else {
            XCTFail("L2CAPBlinkyViewController was not pushed")
            return
        }

        // Toggle the LED switch on the screen; the command travels over the
        // L2CAP channel to the mock peripheral.
        let ledEnabled = XCTestExpectation(description: "LED enabled")
        l2capBlinkyDelegate.onLEDChange = { isOn in
            if isOn {
                ledEnabled.fulfill()
            }
        }
        controller.ledSwitch.setOn(true, animated: false)
        controller.ledSwitchDidChange(controller.ledSwitch)
        wait(for: [ledEnabled], timeout: 3)
        XCTAssertTrue(l2capBlinkyDelegate.ledEnabled)

        // Simulate a button press on the device; the notification travels
        // over the L2CAP channel to the app.
        let buttonPressed = XCTestExpectation(description: "Button pressed")
        let buttonObserver = target.onButtonStateDidChange { isPressed in
            if isPressed == true {
                buttonPressed.fulfill()
            }
        }
        l2capBlinky.simulateL2CAPBlinkyButton(pressed: true)
        wait(for: [buttonPressed], timeout: 3)
        Sim.dispose(buttonObserver)

        // Simulate graceful disconnect. The channel must get closed.
        let disconnection = XCTestExpectation(description: "Disconnection")
        let disconnectionObserver = target.onDisconnected { error in
            XCTAssertEqual((error as? CBMError)?.code, CBError.peripheralDisconnected)
            disconnection.fulfill()
        }
        l2capBlinky.simulateDisconnection()
        wait(for: [disconnection], timeout: 3)
        Sim.dispose(disconnectionObserver)
        XCTAssertNil(target.l2capChannel)

        // Pop the screen. As the device was connected with the Auto Reconnect
        // option, the disconnection above left a pending reconnection. Popping
        // the view controller cancels it (in viewDidDisappear); wait until the
        // cancellation completes, so the connection isn't carried over to
        // other tests by the shared BlinkyManager.
        let cancelled = XCTestExpectation(description: "Connection cancelled")
        cancelled.assertForOverFulfill = false
        let cancelObserver = target.onDisconnected { _ in
            cancelled.fulfill()
        }
        navigationController.popViewController(animated: false)
        if target.state != .disconnected {
            wait(for: [cancelled], timeout: 3)
        }
        Sim.dispose(cancelObserver)
        XCTAssertEqual(target.state, .disconnected)
    }

}
