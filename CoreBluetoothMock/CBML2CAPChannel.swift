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

import CoreBluetooth
import Foundation

/// A live L2CAP connection to a remote device.
///
/// This protocol is a mockable counterpart of `CBL2CAPChannel`, in the same way
/// ``CBMPeripheral`` mirrors `CBPeripheral`. On physical devices the native
/// `CBL2CAPChannel` objects returned by Core Bluetooth conform to this protocol
/// and are delivered unchanged. In the mock implementation a
/// ``CBML2CAPChannelMock`` object is returned instead, with the streams
/// connected to the ``CBMPeripheralSpecDelegate``.
@available(iOS 11.0, tvOS 11.0, watchOS 4.0, *)
public protocol CBML2CAPChannel: AnyObject {

    /// The Protocol/Service Multiplexer (PSM) of the channel.
    var psm: CBML2CAPPSM { get }

    /// An `InputStream` used for reading data from the remote peer.
    var inputStream: InputStream! { get }

    /// An `OutputStream` used for writing data to the remote peer.
    var outputStream: OutputStream! { get }
}

@available(iOS 11.0, tvOS 11.0, watchOS 4.0, *)
extension CBL2CAPChannel: CBML2CAPChannel {
    // The native CBL2CAPChannel already provides all required properties.
}

/// Mock implementation of the ``CBML2CAPChannel``.
///
/// A mock L2CAP channel is created as a pair of endpoints connected with
/// bound stream pairs: everything written to the ``CBML2CAPChannel/outputStream``
/// of one endpoint can be read from the ``CBML2CAPChannel/inputStream``
/// of the other one, and vice versa.
///
/// When a mock central manager opens an L2CAP channel using
/// ``CBMPeripheral/openL2CAPChannel(_:)``, the central-side endpoint is
/// returned to the application using
/// `peripheral(_:didOpen:error:)` of ``CBMPeripheralDelegate``, while the
/// peripheral-side endpoint is delivered to the
/// `peripheral(_:didOpenL2CAPChannel:)` of ``CBMPeripheralSpecDelegate``,
/// where the mocked device implementation (or a test case) can read and write
/// data emulating the remote device.
///
/// As with the native `CBL2CAPChannel`, the streams must be opened before use
/// and, if stream events are to be delivered to a `StreamDelegate`, scheduled
/// on a `RunLoop`.
@available(iOS 11.0, tvOS 11.0, watchOS 4.0, *)
open class CBML2CAPChannelMock: NSObject, CBML2CAPChannel {

    /// The Protocol/Service Multiplexer (PSM) of the channel.
    public let psm: CBML2CAPPSM
    /// An `InputStream` used for reading data coming from the other endpoint.
    public private(set) var inputStream: InputStream!
    /// An `OutputStream` used for writing data to the other endpoint.
    public private(set) var outputStream: OutputStream!

    private init(psm: CBML2CAPPSM,
                 inputStream: InputStream,
                 outputStream: OutputStream) {
        self.psm = psm
        super.init()
        self.inputStream = inputStream
        self.outputStream = outputStream
    }

    /// Closes both streams of this endpoint.
    ///
    /// The other endpoint of the channel will receive `Stream.Event.endEncountered`
    /// on its input stream, exactly as when a real L2CAP channel gets closed
    /// by the remote peer.
    open func close() {
        inputStream.close()
        outputStream.close()
    }

    /// Writes the given data to this endpoint's ``outputStream``, so it can be
    /// read from the other endpoint's ``inputStream``.
    ///
    /// The output stream is opened if needed. This is used internally to
    /// deliver data pushed with
    /// ``CBMPeripheralSpec/simulateL2CAPData(_:onPSM:)``.
    /// - Parameter data: The data to send.
    /// - Returns: The number of bytes written.
    @discardableResult
    internal func send(_ data: Data) -> Int {
        guard !data.isEmpty else {
            return 0
        }
        if outputStream.streamStatus == .notOpen {
            outputStream.open()
        }
        var totalWritten = 0
        data.withUnsafeBytes { (pointer: UnsafeRawBufferPointer) in
            guard let base = pointer.bindMemory(to: UInt8.self).baseAddress else {
                return
            }
            // Bound streams accept data up to their buffer size. Test/control
            // payloads are small, so a bounded loop over available space is
            // sufficient without spinning a run loop.
            while totalWritten < data.count && outputStream.hasSpaceAvailable {
                let written = outputStream.write(base + totalWritten,
                                                 maxLength: data.count - totalWritten)
                guard written > 0 else { break }
                totalWritten += written
            }
        }
        return totalWritten
    }

    /// Creates a pair of connected L2CAP channel endpoints.
    ///
    /// Data written to the output stream of one endpoint can be read from the
    /// input stream of the other one, and vice versa.
    /// - Parameters:
    ///   - psm: The Protocol/Service Multiplexer (PSM) of the channel.
    ///   - bufferSize: The size of the buffers of the underlying bound streams.
    /// - Returns: The central-side and peripheral-side endpoints.
    public static func channelPair(psm: CBML2CAPPSM, bufferSize: Int = 4096)
        -> (centralEndpoint: CBML2CAPChannelMock, peripheralEndpoint: CBML2CAPChannelMock) {
        // Streams from the central to the peripheral.
        var centralToPeripheralInput: InputStream?
        var centralToPeripheralOutput: OutputStream?
        Stream.getBoundStreams(withBufferSize: bufferSize,
                               inputStream: &centralToPeripheralInput,
                               outputStream: &centralToPeripheralOutput)
        // Streams from the peripheral to the central.
        var peripheralToCentralInput: InputStream?
        var peripheralToCentralOutput: OutputStream?
        Stream.getBoundStreams(withBufferSize: bufferSize,
                               inputStream: &peripheralToCentralInput,
                               outputStream: &peripheralToCentralOutput)
        let centralEndpoint = CBML2CAPChannelMock(
            psm: psm,
            inputStream: peripheralToCentralInput!,
            outputStream: centralToPeripheralOutput!
        )
        let peripheralEndpoint = CBML2CAPChannelMock(
            psm: psm,
            inputStream: centralToPeripheralInput!,
            outputStream: peripheralToCentralOutput!
        )
        return (centralEndpoint, peripheralEndpoint)
    }
}
