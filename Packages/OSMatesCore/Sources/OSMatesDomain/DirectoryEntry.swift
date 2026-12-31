import Darwin

extension UnsafeMutablePointer where Pointee == dirent {
    // The name's bytes in the record itself. readdir gives a record only the room its name takes, so `pointee.d_name`,
    // a copy of all 1,024 bytes, reads past the end of the directory's buffer.
    public var nameBytes: UnsafeRawBufferPointer {
        guard let offset = MemoryLayout<dirent>.offset(of: \.d_name) else {
            return UnsafeRawBufferPointer(start: nil, count: 0)
        }
        return UnsafeRawBufferPointer(start: UnsafeRawPointer(self) + offset, count: Int(pointee.d_namlen))
    }
}
