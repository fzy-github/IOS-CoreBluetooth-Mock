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

class UITests: XCTestCase {

    override func setUp() {
        continueAfterFailure = false
    }

    // This test requires the device to be in English language.
    func testConnection() {
        // UI tests must launch the application that they test.
        let app = XCUIApplication()
        app.launchArguments = ["mocking-enabled"]
        app.launch()
        
        // In the UI Test the Blinky is restored in .connecting state.
        // When a first packet is received, the app will connect
        // automatically and navigate to the control view.
        
        let control = app.tables["control"]
        let ledState = control.staticTexts["ledState"]
        let buttonState = control.staticTexts["buttonState"]
        let ledSwitch = control.switches["ledSwitch"]

        // Wait for the device to connect automatically.
        sleep(1)
        XCTAssertEqual(ledState.label, "OFF")
        XCTAssertEqual(buttonState.label, "RELEASED")
        XCTAssert(ledSwitch.isOn == false)
        
        // Tap LED switch to turn the LED on.
        ledSwitch.tap()
        XCTAssert(ledSwitch.isOn == true)
        XCTAssertEqual(ledState.label, "ON")

        // Tap the LED switch again to disable it.
        ledSwitch.tap()
        XCTAssert(ledSwitch.isOn == false)
        XCTAssertEqual(ledState.label, "OFF")
        
        // The device is scheduled to reset after 3 seconds after test started.
        // An error message will show up. Use OK button to close it.
        XCTAssert(app.buttons["OK"].waitForExistence(timeout: 2.0))
        app.buttons["OK"].tap()
        
        // Navigating back and disconnect.
        app.buttons["Scanner"].tap()

        // nRF Blinky should start advertising quickly.
        let scanner = app.tables["scanResults"]
        XCTAssertEqual(scanner.cells.count, 0)

        // Wait for devices to appear and tap the GATT Blinky.
        // Both the GATT and the L2CAP Blinky variants are advertising.
        XCTAssert(scanner.cells["nRF Blinky"].waitForExistence(timeout: 2.0))
        XCTAssert(scanner.cells["nRF Blinky L2CAP"].waitForExistence(timeout: 2.0))
        XCTAssertEqual(scanner.cells.count, 2)
        scanner.cells["nRF Blinky"].tap()
        
        // Wait for the device to connect.
        sleep(1)
        XCTAssertEqual(ledState.label, "OFF")
        XCTAssertEqual(buttonState.label, "RELEASED")
        XCTAssert(ledSwitch.isOn == false)
        
        // Tap LED switch to turn the LED on.
        ledSwitch.tap()
        XCTAssert(ledSwitch.isOn == true)
        XCTAssertEqual(ledState.label, "ON")
        
        // Tap the LED switch again to disable it.
        ledSwitch.tap()
        XCTAssert(ledSwitch.isOn == false)
        XCTAssertEqual(ledState.label, "OFF")
        
        // Navigating back and disconnecting.
        app.buttons["Scanner"].tap()
        XCTAssertEqual(scanner.cells.count, 0)

        // Both devices should start advertising again quickly.
        XCTAssert(scanner.cells["nRF Blinky"].waitForExistence(timeout: 2.0))
        XCTAssert(scanner.cells["nRF Blinky L2CAP"].waitForExistence(timeout: 2.0))
        XCTAssertEqual(scanner.cells.count, 2)
    }

    // This test requires the device to be in English language.
    func testL2CAPBlinky() {
        // UI tests must launch the application that they test.
        let app = XCUIApplication()
        app.launchArguments = ["mocking-enabled"]
        app.launch()

        // On launch the app restores the connection to the GATT Blinky and
        // shows its control view. Navigate back to the scanner.
        XCTAssert(app.tables["control"].waitForExistence(timeout: 2.0))
        app.buttons["Scanner"].tap()

        // Wait for the L2CAP variant of the Blinky and open its screen.
        // It offers the same functionality as the GATT Blinky, but
        // communicates over an L2CAP Connection Oriented Channel.
        let scanner = app.tables["scanResults"]
        XCTAssert(scanner.cells["nRF Blinky L2CAP"].waitForExistence(timeout: 2.0))
        scanner.cells["nRF Blinky L2CAP"].tap()

        let l2capControl = app.tables["l2capControl"]
        let l2capLedSwitch = l2capControl.switches["l2capLedSwitch"]
        let l2capButtonState = l2capControl.staticTexts["l2capButtonState"]

        // Wait for the device to connect and open the L2CAP channel.
        // On channel open the device sends the current button state.
        XCTAssert(l2capControl.waitForExistence(timeout: 2.0))
        sleep(1)
        XCTAssertEqual(l2capButtonState.label, "RELEASED")
        XCTAssert(l2capLedSwitch.isOn == false)

        // Tap the LED switch to turn the LED on over the L2CAP channel.
        l2capLedSwitch.tap()
        XCTAssert(l2capLedSwitch.isOn == true)

        // Tap the LED switch again to disable it.
        l2capLedSwitch.tap()
        XCTAssert(l2capLedSwitch.isOn == false)

        // Navigate back; the channel is closed on disconnection.
        app.buttons["Scanner"].tap()
        XCTAssert(scanner.cells["nRF Blinky L2CAP"].waitForExistence(timeout: 2.0))
    }

    func testLaunchPerformance() {
        if #available(macOS 10.15, iOS 13.0, tvOS 13.0, *) {
            // This measures how long it takes to launch your application.
            measure(metrics: [XCTOSSignpostMetric.applicationLaunch]) {
                XCUIApplication().launch()
            }
        }
    }
}

private extension XCUIElement {
    
    var isOn: Bool {
        if let value = value as? String {
            return value == "1"
        }
        return false
    }
    
}
