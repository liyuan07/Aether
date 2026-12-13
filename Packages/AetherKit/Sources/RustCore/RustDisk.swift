// Copyright (C) 2026 Li Yuan. SPDX-License-Identifier: GPL-3.0-or-later
import Foundation
import CAetherCore

public struct RustDiskError: Error {
    public let status: UInt32
    public init(status: UInt32) { self.status = status }
}

public struct RustMessageError: Error {
    public let status: UInt32
    public let message: String
    public init(status: UInt32, message: String) { self.status = status; self.message = message }
}

/// Shared zero-copy UTF-8 / Data bridge helpers for C ABI AetherBytes spans.
public enum RustBytes {
    public static func withUTF8<T>(_ text: String, _ body: (AetherBytes) throws -> T) rethrows -> T {
        if let result = try text.utf8.withContiguousStorageIfAvailable({
            try body(AetherBytes(data: $0.baseAddress, length: $0.count))
        }) {
            return result
        }
        return try Array(text.utf8).withUnsafeBufferPointer {
            try body(AetherBytes(data: $0.baseAddress, length: $0.count))
        }
    }

    public static func withData<T>(_ data: Data, _ body: (AetherBytes) throws -> T) rethrows -> T {
        try data.withUnsafeBytes { raw in
            try body(AetherBytes(data: raw.bindMemory(to: UInt8.self).baseAddress, length: raw.count))
        }
    }

    public static func string(from bytes: AetherBytes) -> String {
        guard bytes.length != 0, let data = bytes.data else { return "" }
        return String(decoding: UnsafeBufferPointer(start: data, count: bytes.length), as: UTF8.self)
    }
}

/// Owns the buffer returned by the core; Data receives that ownership without
/// copying the JSON bytes. The Rust handle is released by Data's deallocator.
public enum RustBuffer {
    public static func take(_ handle: UnsafeMutableRawPointer?) throws -> Data {
        let view = aether_buffer_view(handle)
        guard view.status == 0 else {
            aether_buffer_destroy(handle)
            throw RustDiskError(status: view.status)
        }
        return wrap(handle, view: view)
    }

    public static func takeOrMessage(_ handle: UnsafeMutableRawPointer?) throws -> Data {
        let view = aether_buffer_view(handle)
        guard view.status == 0 else {
            let message = view.length > 0 && view.bytes != nil
                ? String(decoding: UnsafeBufferPointer(start: view.bytes!, count: view.length), as: UTF8.self)
                : ""
            aether_buffer_destroy(handle)
            throw RustMessageError(status: view.status, message: message)
        }
        return wrap(handle, view: view)
    }

    fileprivate static func wrap(_ handle: UnsafeMutableRawPointer?, view: AetherBufferView) -> Data {
        guard view.length > 0, let bytes = view.bytes else {
            aether_buffer_destroy(handle)
            return Data()
        }
        return Data(bytesNoCopy: bytes, count: view.length, deallocator: .custom { _, _ in
            aether_buffer_destroy(handle)
        })
    }
}

public enum RustDisk {
    public static func read(_ file: URL, rejectSymbolicLinks: Bool = true) throws -> Data? {
        let handle = file.withUnsafeFileSystemRepresentation { aether_file_read($0, rejectSymbolicLinks ? 1 : 0) }
        let view = aether_buffer_view(handle)
        if view.status == 1 { aether_buffer_destroy(handle); return nil }
        guard view.status == 0 else {
            aether_buffer_destroy(handle)
            throw RustDiskError(status: view.status)
        }
        return RustBuffer.wrap(handle, view: view)
    }
    public static func write(_ data: Data, to file: URL, privateFile: Bool = true, synchronize: Bool = false) throws {
        let status = file.withUnsafeFileSystemRepresentation { path in
            data.withUnsafeBytes { bytes in
                aether_file_write(path, bytes.bindMemory(to: UInt8.self).baseAddress, bytes.count, privateFile ? 1 : 0, synchronize ? 1 : 0)
            }
        }
        guard status == 0 else { throw RustDiskError(status: status) }
    }
}
