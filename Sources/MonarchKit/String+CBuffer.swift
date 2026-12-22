extension String {
    /// The text in a C buffer filled by a system call (sysctl, proc_pidpath), up to its first
    /// NUL. `String(cString:)` on an array is deprecated.
    public init(cBuffer buf: [CChar]) {
        let bytes = buf.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
        self = String(decoding: bytes, as: UTF8.self)
    }
}
