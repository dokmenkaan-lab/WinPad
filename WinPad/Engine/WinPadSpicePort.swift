import Foundation
import QEMUKitInternal
import CocoaSpiceNoUsb

@objc(WinPadSpicePort)
final class WinPadSpicePort: NSObject, QEMUPort, CSPortDelegate {
    var readDataHandler: readDataHandler_t? {
        didSet {
            queue.async { [self] in
                if let pendingData {
                    readDataHandler?(pendingData)
                    self.pendingData = nil
                }
            }
        }
    }

    var errorHandler: errorHandler_t? {
        didSet {
            queue.async { [self] in
                if let pendingError {
                    errorHandler?(pendingError)
                    self.pendingError = nil
                }
            }
        }
    }

    var disconnectHandler: disconnectHandler_t? {
        didSet {
            queue.async { [self] in
                if !isOpen {
                    disconnectHandler?()
                }
            }
        }
    }

    private(set) var isOpen: Bool = true
    private let port: CSPort
    private let queue = DispatchQueue(label: "com.winpad.app.spiceport")
    private var pendingData: Data?
    private var pendingError: String?

    @objc init(spicePort: CSPort) {
        self.port = spicePort
        super.init()
        spicePort.delegate = self
    }

    func write(_ data: Data) {
        port.write(data)
    }

    func portDidDisconect(_ port: CSPort) {
        queue.async { [self] in
            isOpen = false
            disconnectHandler?()
        }
    }

    func port(_ port: CSPort, didError error: String) {
        queue.async { [self] in
            if let errorHandler {
                errorHandler(error)
            } else {
                pendingError = error
            }
        }
    }

    func port(_ port: CSPort, didRecieveData data: Data) {
        queue.async { [self] in
            if let readDataHandler {
                readDataHandler(data)
            } else {
                pendingData = data
            }
        }
    }
}
