//
//  SocketIOManager.swift
//  Scanner
//
//  Created by Carl on 2024/6/25.
//

import Foundation
import SocketIO

enum ConnectionStatus {
    case disconnected, connecting, connected
}

class SocketIOManager: ObservableObject {
    static let shared = SocketIOManager()

    @Published var manager: SocketManager?
    @Published var socket: SocketIOClient?
    @Published var connectionCompletion: ((Bool) -> Void)?
    @Published var connectionStatus: ConnectionStatus = .disconnected

    static let enabledKey = "websocketEnabled"

    @Published var isEnabled: Bool = UserDefaults.standard.object(forKey: SocketIOManager.enabledKey) as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(isEnabled, forKey: SocketIOManager.enabledKey)
            if !isEnabled { disconnect() }
        }
    }

    private init() {}

    func disconnect() {
        socket?.removeAllHandlers()
        socket?.disconnect()
        manager?.disconnect()
        socket = nil
        manager = nil
        connectionCompletion = nil
        DispatchQueue.main.async { self.connectionStatus = .disconnected }
    }

    func connect(url: URL, completion: @escaping (Bool) -> Void) {
        guard isEnabled else {
            completion(false)
            return
        }

        print("connect status: \(String(describing: socket?.status))")
        
        // if already connected, dont connect
        if socket?.status == .connected || socket?.status == .connecting {
            completion(true)
            return
        }
        
        // The server identifies the phone by `deviceId` in the connection's query string and
        // rejects payloads from devices that aren't registered on it
        manager = SocketManager(socketURL: url, config: [
            .log(true),
            .compress,
            .connectParams(["deviceId": DeviceID.current])
        ])
        socket = manager?.defaultSocket
        
        socket?.on(clientEvent: .connect) { data, ack in
            print("socket connected")
            DispatchQueue.main.async {
                self.connectionStatus = .connected
                completion(true)
            }
        }
        
        socket?.on("message") { data, ack in
            if let message = data[0] as? String {
                print("received message: \(message)")
                if message == "Hello from server" {
                    print("server verification completed")
                }
            } else {
                print("received unknown data: \(data)")
            }
        }
        
        socket?.on(clientEvent: .disconnect) { data, ack in
            print("socket disconnected")
            DispatchQueue.main.async { self.connectionStatus = .disconnected }
        }

        socket?.on(clientEvent: .error) { data, ack in
            print("socket error: \(data)")
            DispatchQueue.main.async {
                self.connectionStatus = .disconnected
                completion(false)
            }
        }

        DispatchQueue.main.async { self.connectionStatus = .connecting }
        socket?.connect()
        self.connectionCompletion = completion
    }
    
    func sendMessage(msgType: String, message: String) {
        guard isEnabled else { return }
        socket?.emit(msgType, message)
    }
    
    // MARK: - Image upload

    // created_at in the server's format, e.g. 2026-12-14T16:25:10.000Z (UTC, milliseconds)
    private static let createdAtFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        formatter.timeZone = TimeZone(identifier: "UTC")
        return formatter
    }()

    // Sends one photo as a single "image" event:
    // { barcode, image (base64 JPEG), created_at, uploaded_by, device_id (both this device's id) }
    // `completion` runs on the main thread with how the server answered.
    func sendImage(barcode: String, imageData: Data, createdAt: Date = Date(),
                   completion: @escaping (ImageUploadResult) -> Void) {
        let done: (ImageUploadResult) -> Void = { result in DispatchQueue.main.async { completion(result) } }
        guard isEnabled else { return done(.notSent) }
        guard let socket = socket, socket.status == .connected else { return done(.notConnected) }

        let payload: [String: Any] = [
            "barcode": barcode,
            "image": imageData.base64EncodedString(),
            "created_at": Self.createdAtFormatter.string(from: createdAt),
            "uploaded_by": DeviceID.current,
            // Also sent on the connection (?deviceId=); the server checks this one first
            "device_id": DeviceID.current
        ]
        socket.emitWithAck("image", payload).timingOut(after: 10) { data in
            done(ImageUploadResult(ackData: data))
        }
    }
}

// How the server answered an "image" event
enum ImageUploadResult {
    // Websocket turned off: nothing was sent
    case notSent
    // Websocket on but not connected to a server: nothing was sent
    case notConnected
    // No reply within the timeout
    case timedOut
    // Stored (or already stored, when `duplicate`). `warnings` lists fields the server filled in.
    case stored(id: Int, duplicate: Bool, warnings: [String])
    // Rejected; nothing was written. `error` is the server's message.
    case rejected(error: String)
    // A reply that doesn't match any known shape
    case invalidResponse

    init(ackData data: [Any]) {
        // socket.io-client-swift answers a timed-out ack with the string "NO ACK"
        if let first = data.first as? String, first == SocketAckStatus.noAck.rawValue {
            self = .timedOut
            return
        }
        guard let reply = data.first as? [String: Any], let ok = reply["ok"] as? Bool else {
            self = .invalidResponse
            return
        }
        if ok {
            let id = (reply["id"] as? NSNumber)?.intValue ?? -1
            let duplicate = reply["duplicate"] as? Bool ?? false
            let warnings = reply["warnings"] as? [String] ?? []
            self = .stored(id: id, duplicate: duplicate, warnings: warnings)
        } else {
            self = .rejected(error: reply["error"] as? String ?? "Unknown error")
        }
    }
}

// A random 10-character id (a-z, A-Z, 0-9) made on this device's first launch and kept in
// UserDefaults, so it stays the same until the app is uninstalled (uninstalling clears it; a
// reinstall makes a new one).
enum DeviceID {
    private static let key = "deviceID"
    private static let length = 10
    private static let characters = Array("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789")

    static let current: String = {
        let defaults = UserDefaults.standard
        // Keep a stored id only if it is in this format (older builds stored a UUID)
        if let existing = defaults.string(forKey: key), isValid(existing) {
            return existing
        }
        var generator = SystemRandomNumberGenerator()
        let id = String((0..<length).map { _ in characters.randomElement(using: &generator)! })
        defaults.set(id, forKey: key)
        return id
    }()

    private static func isValid(_ id: String) -> Bool {
        id.count == length && id.allSatisfy { characters.contains($0) }
    }
}
