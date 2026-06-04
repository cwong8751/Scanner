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

    private init() {}
    
    func connect(url: URL, completion: @escaping (Bool) -> Void) {
        print("connect status: \(String(describing: socket?.status))")
        
        // if already connected, dont connect
        if socket?.status == .connected || socket?.status == .connecting {
            completion(true)
            return
        }
        
        manager = SocketManager(socketURL: url, config: [.log(true), .compress])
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
        socket?.emit(msgType, message)
    }
    
    func sendMessageWithAck(msgType: String, message: String, completion: @escaping () -> Void) {
        socket?.emitWithAck(msgType, message).timingOut(after: 10) { data in
            completion()
        }
    }
}
