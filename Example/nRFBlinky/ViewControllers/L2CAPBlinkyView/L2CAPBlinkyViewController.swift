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

/// Controls a Blinky device that communicates over an L2CAP Connection
/// Oriented Channel instead of GATT characteristics.
///
/// The screen mirrors ``BlinkyViewController``: an LED switch and a button
/// state label. All communication, however, goes through the streams of the
/// L2CAP channel opened by ``BlinkyPeripheral``.
class L2CAPBlinkyViewController: UITableViewController {

    // MARK: - UI elements

    let ledSwitch = UISwitch()
    private let ledCell = UITableViewCell(style: .value1, reuseIdentifier: nil)
    private let buttonCell = UITableViewCell(style: .value1, reuseIdentifier: nil)
    private let channelCell = UITableViewCell(style: .value1, reuseIdentifier: nil)

    // MARK: - Properties

    private let blinky: BlinkyPeripheral
    private var observers: [NSObjectProtocol] = []

    // MARK: - UIViewController

    init(blinky: BlinkyPeripheral) {
        self.blinky = blinky
        if #available(iOS 13.0, *) {
            super.init(style: .insetGrouped)
        } else {
            super.init(style: .grouped)
        }
        title = blinky.advertisedName
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) is not supported")
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        tableView.accessibilityIdentifier = "l2capControl"
        tableView.allowsSelection = false

        ledCell.textLabel?.text = "LED".localized
        ledCell.accessoryView = ledSwitch
        ledSwitch.isEnabled = false
        ledSwitch.onTintColor = .nordicBlue
        ledSwitch.accessibilityIdentifier = "l2capLedSwitch"
        ledSwitch.addTarget(self, action: #selector(ledSwitchDidChange), for: .valueChanged)

        buttonCell.textLabel?.text = "Button".localized
        buttonCell.detailTextLabel?.text = "Waiting...".localized
        buttonCell.detailTextLabel?.accessibilityIdentifier = "l2capButtonState"

        channelCell.textLabel?.text = "Channel".localized
        channelCell.detailTextLabel?.text = "Connecting...".localized
        channelCell.detailTextLabel?.accessibilityIdentifier = "l2capChannelState"

        observers.append(blinky.onReady { [unowned self] ledSupported, buttonSupported in
            guard ledSupported && buttonSupported else {
                // The device turned out not to support the L2CAP Blinky
                // protocol; there is nothing to control.
                self.blinky.disconnect()
                return
            }
            self.ledSwitch.isEnabled = true
            let psm = self.blinky.l2capPSM.map { String($0) } ?? "?"
            self.channelCell.detailTextLabel?.text = "Open (PSM \(psm))"
        })
        observers.append(blinky.onLedStateDidChange { [unowned self] isOn in
            self.ledSwitch.setOn(isOn ?? false, animated: true)
        })
        observers.append(blinky.onButtonStateDidChange { [unowned self] isPressed in
            switch isPressed {
            case true:  self.buttonCell.detailTextLabel?.text = "PRESSED".localized
            case false: self.buttonCell.detailTextLabel?.text = "RELEASED".localized
            default:    self.buttonCell.detailTextLabel?.text = "UNKNOWN".localized
            }
        })
        observers.append(blinky.onConnectionError { [weak self] error in
            self?.showErrorMessage(error?.localizedDescription ?? "Connection failed.".localized)
        })
        observers.append(blinky.onDisconnected { [weak self] error in
            self?.ledSwitch.isEnabled = false
            self?.channelCell.detailTextLabel?.text = "Closed".localized
            if let error = error {
                self?.showErrorMessage(error.localizedDescription)
            }
        })
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        guard !blinky.isConnected else {
            return
        }
        blinky.connect()
    }

    override func viewDidDisappear(_ animated: Bool) {
        observers.forEach { blinky.dispose($0) }
        observers.removeAll()
        blinky.disconnect()
        super.viewDidDisappear(animated)
    }

    // MARK: - Actions

    @objc func ledSwitchDidChange(_ sender: UISwitch) {
        if sender.isOn {
            blinky.turnOnLED()
        } else {
            blinky.turnOffLED()
        }
    }

    // MARK: - UITableViewDataSource

    override func numberOfSections(in tableView: UITableView) -> Int {
        return 2
    }

    override func tableView(_ tableView: UITableView,
                            numberOfRowsInSection section: Int) -> Int {
        return section == 0 ? 2 : 1
    }

    override func tableView(_ tableView: UITableView,
                            titleForHeaderInSection section: Int) -> String? {
        return section == 0 ? "Nordic Blinky over L2CAP" : "L2CAP Channel"
    }

    override func tableView(_ tableView: UITableView,
                            titleForFooterInSection section: Int) -> String? {
        guard section == 1 else {
            return nil
        }
        return "This device implements the Blinky protocol over an L2CAP "
             + "Connection Oriented Channel. The PSM of the channel is read "
             + "from a GATT characteristic; LED commands and button "
             + "notifications are single bytes sent over the channel streams."
    }

    override func tableView(_ tableView: UITableView,
                            cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        switch (indexPath.section, indexPath.row) {
        case (0, 0): return ledCell
        case (0, 1): return buttonCell
        default:     return channelCell
        }
    }

    // MARK: - Implementation

    private func showErrorMessage(_ message: String) {
        DispatchQueue.main.async {
            let alert = UIAlertController(title: "Error".localized,
                                          message: message,
                                          preferredStyle: .alert)
            alert.addAction(UIAlertAction(title: "OK".localized, style: .cancel))
            self.present(alert, animated: true)
        }
    }
}
