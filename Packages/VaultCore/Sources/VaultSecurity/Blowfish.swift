/// Minimal Blowfish core used by bcrypt_pbkdf (OpenSSH private key encryption).
/// Storage is raw memory so the hot loop has no bounds checks or copy-on-write.
final class BlowfishState {
    private let p: UnsafeMutablePointer<UInt32>   // 18 words
    private let s: UnsafeMutablePointer<UInt32>   // 4 × 256 words

    init() {
        p = .allocate(capacity: 18)
        s = .allocate(capacity: 1024)
        BlowfishTables.p.withUnsafeBufferPointer { p.initialize(from: $0.baseAddress!, count: 18) }
        BlowfishTables.s.withUnsafeBufferPointer { s.initialize(from: $0.baseAddress!, count: 1024) }
    }

    deinit {
        p.deinitialize(count: 18); p.deallocate()
        s.deinitialize(count: 1024); s.deallocate()
    }

    @inline(__always)
    private func f(_ x: UInt32) -> UInt32 {
        let a = s[Int(x >> 24)]
        let b = s[256 + Int((x >> 16) & 0xFF)]
        let c = s[512 + Int((x >> 8) & 0xFF)]
        let d = s[768 + Int(x & 0xFF)]
        return ((a &+ b) ^ c) &+ d
    }

    @inline(__always)
    func encipher(_ l: inout UInt32, _ r: inout UInt32) {
        var xl = l ^ p[0]
        var xr = r
        var i = 1
        while i <= 16 {
            xr ^= f(xl) ^ p[i]
            xl ^= f(xr) ^ p[i + 1]
            i += 2
        }
        l = xr ^ p[17]
        r = xl
    }

    /// Cyclic big-endian 32-bit word reader over `data`.
    @inline(__always)
    private static func streamWord(_ data: UnsafeBufferPointer<UInt8>, _ j: inout Int) -> UInt32 {
        var word: UInt32 = 0
        for _ in 0..<4 {
            if j >= data.count { j = 0 }
            word = (word << 8) | UInt32(data[j])
            j += 1
        }
        return word
    }

    /// Blowfish_expandstate: key schedule salted with `data`.
    func expand(data: UnsafeBufferPointer<UInt8>, key: UnsafeBufferPointer<UInt8>) {
        var j = 0
        for i in 0..<18 { p[i] ^= Self.streamWord(key, &j) }
        j = 0
        var l: UInt32 = 0, r: UInt32 = 0
        var i = 0
        while i < 18 {
            l ^= Self.streamWord(data, &j)
            r ^= Self.streamWord(data, &j)
            encipher(&l, &r)
            p[i] = l; p[i + 1] = r
            i += 2
        }
        i = 0
        while i < 1024 {
            l ^= Self.streamWord(data, &j)
            r ^= Self.streamWord(data, &j)
            encipher(&l, &r)
            s[i] = l; s[i + 1] = r
            i += 2
        }
    }

    /// Blowfish_expand0state: plain key schedule.
    func expand0(key: UnsafeBufferPointer<UInt8>) {
        var j = 0
        for i in 0..<18 { p[i] ^= Self.streamWord(key, &j) }
        var l: UInt32 = 0, r: UInt32 = 0
        var i = 0
        while i < 18 {
            encipher(&l, &r)
            p[i] = l; p[i + 1] = r
            i += 2
        }
        i = 0
        while i < 1024 {
            encipher(&l, &r)
            s[i] = l; s[i + 1] = r
            i += 2
        }
    }
}
