import Foundation
import CryptoKit

/// 与安卓端 Crypto + Identity 协议完全对齐的加密层。
/// 字节格式必须一致才能互通：
/// - 身份：EC P-256，公钥 X.509 DER（SubjectPublicKeyInfo）
/// - 指纹：SHA-256(公钥DER) 的 64 位小写 hex
/// - 共享密钥：ECDH(P-256) → HKDF-SHA256(salt=32字节0, info="directtalk-v1", 32字节)
/// - 消息：nonce(12字节随机) + AES-256-GCM(密文+16字节tag)
enum CryptoKitBridge {
    static let nonceLen = 12
    static let tagLen = 16

    // MARK: - 身份

    /// 生成或读取本机 P-256 密钥对（私钥存 Keychain，持久化）
    static func loadOrCreateIdentity() -> P256.KeyAgreement.PrivateKey {
        let tag = "com.ilex.directtalk.ipad.identity"
        let query: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: tag,
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecReturnData as String: true
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecSuccess, let data = item as? Data,
           let key = try? P256.KeyAgreement.PrivateKey(rawRepresentation: data) {
            return key
        }
        let key = P256.KeyAgreement.PrivateKey()
        let add: [String: Any] = [
            kSecClass as String: kSecClassKey,
            kSecAttrApplicationTag as String: tag,
            kSecAttrKeyType as String: kSecAttrKeyTypeECSECPrimeRandom,
            kSecValueData as String: key.rawRepresentation,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        SecItemAdd(add as CFDictionary, nil)
        return key
    }

    /// 公钥 X.509 DER（对应安卓 Identity.publicKeyBytes / publicKeyBase64）
    static func publicKeyDER(_ key: P256.KeyAgreement.PrivateKey) -> Data {
        key.publicKey.x963Representation.isEmpty ? Data() : derFromX963(key.publicKey.x963Representation)
    }

    /// 把 X9.63（04||X||Y，65字节）包成 X.509 SubjectPublicKeyInfo DER。
    /// 安卓 java PublicKey.encoded 就是 SPKI DER，必须一致。
    static func derFromX963(_ x963: Data) -> Data {
        // SPKI = SEQUENCE { SEQUENCE { OID id-ecPublicKey, OID prime256v1 }, BIT STRING x963 }
        let algHeader: [UInt8] = [
            0x30, 0x13,                                     // SEQUENCE(19)
            0x06, 0x07, 0x2A,0x86,0x48,0xCE,0x3D,0x02,0x01, // OID 1.2.840.10045.2.1 (id-ecPublicKey)
            0x06, 0x08, 0x2A,0x86,0x48,0xCE,0x3D,0x03,0x01,0x07 // OID 1.2.840.10045.3.1.7 (prime256v1)
        ]
        var bitString: [UInt8] = [0x03, UInt8(x963.count + 1), 0x00] // BIT STRING, 0 unused bits
        bitString.append(contentsOf: x963)
        let body = algHeader + bitString
        var spki: [UInt8] = [0x30]
        if body.count < 128 {
            spki.append(UInt8(body.count))
        } else {
            spki.append(0x81)
            spki.append(UInt8(body.count))
        }
        spki.append(contentsOf: body)
        return Data(spki)
    }

    /// 从 X.509 DER / Base64 还原公钥（对应安卓 Identity.parsePublicKey）
    static func publicKeyFromDER(_ der: Data) throws -> P256.KeyAgreement.PublicKey {
        let x963 = try x963FromDER(der)
        return try P256.KeyAgreement.PublicKey(x963Representation: x963)
    }

    /// 从 SPKI DER 里抠出 X9.63（定位最后的 BIT STRING 内容）
    static func x963FromDER(_ der: Data) throws -> Data {
        let b = [UInt8](der)
        // 找 0x03 (BIT STRING) 紧跟长度，再跟 0x00 unused bits，后面就是 x963(65字节)
        for i in 0..<(b.count - 3) {
            if b[i] == 0x03 && b[i + 2] == 0x00 {
                let len = Int(b[i + 1])
                let start = i + 3
                if start + 65 <= b.count && len == 66 {
                    return Data(b[start..<(start + 65)])
                }
            }
        }
        throw CryptoError.badPublicKey
    }

    /// 指纹 = SHA256(公钥DER) hex（对应安卓 Identity.fingerprintHex）
    static func fingerprintHex(_ pubDER: Data) -> String {
        SHA256.hash(data: pubDER).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - 密钥协商

    /// ECDH + HKDF（对应安卓 Crypto.deriveSharedKey）
    /// 安卓：HKDF-SHA256(sharedSecret, salt=32字节0, info="directtalk-v1", 32)
    static func deriveSharedKey(own: P256.KeyAgreement.PrivateKey, peerPubDER: Data) throws -> SymmetricKey {
        let peer = try publicKeyFromDER(peerPubDER)
        let shared = try own.sharedSecretFromKeyAgreement(with: peer)
        let salt = Data(repeating: 0, count: 32)
        let info = Data("directtalk-v1".utf8)
        return shared.hkdfDerivedSymmetricKey(using: SHA256.self, salt: salt, sharedInfo: info, outputByteCount: 32)
    }

    // MARK: - 消息加解密

    /// 加密文本 → nonce(12) + ciphertext+tag。对应安卓 Crypto.encrypt(key, text)
    static func encrypt(_ key: SymmetricKey, _ text: String) -> Data {
        let nonce = AES.GCM.Nonce()
        let sealed = try! AES.GCM.seal(Data(text.utf8), using: key, nonce: nonce)
        return Data(nonce) + sealed.ciphertext + sealed.tag
    }

    /// 解密，失败返回 nil。对应安卓 Crypto.decrypt
    static func decrypt(_ key: SymmetricKey, _ data: Data) -> String? {
        guard data.count >= nonceLen + tagLen else { return nil }
        let nonceData = data.prefix(nonceLen)
        let cipher = data.dropFirst(nonceLen).prefix(data.count - nonceLen - tagLen)
        let tag = data.suffix(tagLen)
        guard let nonce = try? AES.GCM.Nonce(data: nonceData),
              let sealed = try? AES.GCM.SealedBox(nonce: nonce, ciphertext: cipher, tag: tag),
              let plain = try? AES.GCM.open(sealed, using: key) else { return nil }
        return String(data: plain, encoding: .utf8)
    }

    enum CryptoError: Error { case badPublicKey }
}
