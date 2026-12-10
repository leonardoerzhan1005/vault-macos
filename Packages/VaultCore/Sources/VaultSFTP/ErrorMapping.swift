@preconcurrency import Citadel
import Foundation
import NIOCore
import NIOPosix
import VaultModels

/// Turns NIO / Citadel errors into the clear, user-facing `VaultError` cases.
enum ConnectErrorMapper {
    static func map(_ error: Error, host: String, hostKeyOutcome: HostKeyDelegate.Outcome?) -> VaultError {
        switch hostKeyOutcome {
        case .changedRejected: return .hostKeyChanged(host)
        case .rejected: return .hostKeyRejected
        case .trusted, nil: break
        }
        if let vault = error as? VaultError { return vault }
        if error is AuthenticationFailed { return .authenticationRejected }
        if let ssh = error as? SSHClientError {
            switch ssh {
            case .allAuthenticationOptionsFailed, .unsupportedPasswordAuthentication,
                 .unsupportedPrivateKeyAuthentication, .unsupportedHostBasedAuthentication:
                return .authenticationRejected
            default:
                return .remote(String(describing: ssh))
            }
        }
        if error is InvalidHostKey { return .hostKeyRejected }
        if let channel = error as? ChannelError {
            switch channel {
            case .connectTimeout: return .connectionTimedOut(host)
            default: return .connectionLost
            }
        }
        if let connection = error as? NIOConnectionError {
            if connection.dnsAError != nil, connection.dnsAAAAError != nil, connection.connectionErrors.isEmpty {
                return .hostUnreachable(host)
            }
            for attempt in connection.connectionErrors {
                if let io = attempt.error as? IOError, io.errnoCode == ECONNREFUSED { return .connectionRefused(host) }
                if let channel = attempt.error as? ChannelError, case .connectTimeout = channel {
                    return .connectionTimedOut(host)
                }
            }
            return .hostUnreachable(host)
        }
        if let io = error as? IOError {
            switch io.errnoCode {
            case ECONNREFUSED: return .connectionRefused(host)
            case ETIMEDOUT: return .connectionTimedOut(host)
            case EHOSTUNREACH, ENETUNREACH, ENETDOWN: return .hostUnreachable(host)
            default: return .connectionLost
            }
        }
        return .remote(String(describing: error))
    }
}

enum SFTPErrorMapper {
    static func map(_ error: Error, path: String) -> VaultError {
        if let vault = error as? VaultError { return vault }
        if let sftp = error as? SFTPError {
            switch sftp {
            case .errorStatus(let status):
                switch status.errorCode {
                case .noSuchFile: return .noSuchFile(path)
                case .permissionDenied: return .permissionDenied(path)
                case .noConnection, .connectionLost: return .connectionLost
                default: return .remote(status.message.isEmpty ? String(describing: status.errorCode) : status.message)
                }
            case .connectionClosed: return .connectionLost
            default: return .remote(String(describing: sftp))
            }
        }
        if let status = error as? SFTPMessage.Status {
            return map(SFTPError.errorStatus(status), path: path)
        }
        if error is ChannelError || error is IOError { return .connectionLost }
        return .remote(String(describing: error))
    }
}
