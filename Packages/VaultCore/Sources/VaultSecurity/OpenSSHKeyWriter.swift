import Foundation

/// Writes unencrypted "openssh-key-v1" files. Used only in memory, to hand RSA keys to
/// Citadel (whose RSA type has no initializer from raw components).
public enum OpenSSHKeyWriter {
    public static func rsaPublicBlob(_ rsa: RSAComponents) -> Data {
        var w = SSHWriter()
        w.writeString("ssh-rsa")
        w.writeMPInt(Array(rsa.publicExponent))
        w.writeMPInt(Array(rsa.modulus))
        return Data(w.bytes)
    }

    public static func unencryptedRSAFile(_ rsa: RSAComponents, comment: String = "") -> String {
        var priv = SSHWriter()
        let check = UInt32.random(in: .min ... .max)
        priv.write(check)
        priv.write(check)
        priv.writeString("ssh-rsa")
        priv.writeMPInt(Array(rsa.modulus))
        priv.writeMPInt(Array(rsa.publicExponent))
        priv.writeMPInt(Array(rsa.privateExponent))
        priv.writeMPInt(Array(rsa.iqmp))
        priv.writeMPInt(Array(rsa.p))
        priv.writeMPInt(Array(rsa.q))
        priv.writeString(comment)
        var privateBytes = priv.bytes
        var pad: UInt8 = 1
        while privateBytes.count % 8 != 0 {
            privateBytes.append(pad)
            pad += 1
        }

        var outer = SSHWriter()
        var bytes = Array("openssh-key-v1".utf8) + [0]
        outer.writeString("none")
        outer.writeString("none")
        outer.writeString([UInt8]())
        outer.write(1)
        outer.writeString(Array(rsaPublicBlob(rsa)))
        outer.writeString(privateBytes)
        bytes += outer.bytes

        let base64 = Data(bytes).base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
        return "-----BEGIN OPENSSH PRIVATE KEY-----\n\(base64)\n-----END OPENSSH PRIVATE KEY-----\n"
    }
}
