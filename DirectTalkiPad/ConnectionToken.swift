import Foundation

/// 与安卓 ConnectionToken 协议完全对齐的连接码编解码。
/// 格式：DT1-<Base64URL(JSON)>，JSON 字段：v/appv/type/sdp/fp/pubkey/name/session
enum ConnectionToken {
    static let prefix = "DT1-"
    /// iPad Demo 用一个高于安卓的版本号，便于双方按新版协议互通
    static let appVersion = 300

    struct Token {
        var type: String      // "offer" / "answer"
        var sdp: String
        var fingerprint: String
        var pubkey: String    // Base64(X.509 DER)
        var name: String
        var appv: Int
        var session: String
    }

    static func encodeOffer(sdp: String, fingerprint: String, pubkeyB64: String, name: String, session: String = "") -> String {
        encode(Token(type: "offer", sdp: sdp, fingerprint: fingerprint, pubkey: pubkeyB64, name: name, appv: appVersion, session: session))
    }

    static func encodeAnswer(sdp: String, fingerprint: String, pubkeyB64: String, name: String, session: String = "") -> String {
        encode(Token(type: "answer", sdp: sdp, fingerprint: fingerprint, pubkey: pubkeyB64, name: name, appv: appVersion, session: session))
    }

    private static func encode(_ t: Token) -> String {
        var obj: [String: Any] = [
            "v": 1, "appv": t.appv, "type": t.type, "sdp": t.sdp,
            "fp": t.fingerprint, "pubkey": t.pubkey, "name": t.name
        ]
        if !t.session.isEmpty { obj["session"] = t.session }
        let data = try! JSONSerialization.data(withJSONObject: obj, options: [])
        return prefix + base64UrlEncode(data)
    }

    static func decode(_ raw: String) -> Token? {
        let text = raw.filter { !$0.isWhitespace }
        guard text.hasPrefix(prefix) else { return nil }
        guard let data = base64UrlDecode(String(text.dropFirst(prefix.count))),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let v = obj["v"] as? Int, v == 1,
              let type = obj["type"] as? String, type == "offer" || type == "answer",
              let sdp = obj["sdp"] as? String,
              let fp = obj["fp"] as? String,
              let pubkey = obj["pubkey"] as? String,
              let name = obj["name"] as? String else { return nil }
        return Token(
            type: type, sdp: sdp, fingerprint: fp, pubkey: pubkey, name: name,
            appv: obj["appv"] as? Int ?? 0,
            session: obj["session"] as? String ?? ""
        )
    }

    /// 指纹绑定校验：连接码里自报的指纹必须和公钥算出来的一致
    static func verifyIdentity(_ t: Token) -> Bool {
        guard let der = base64UrlDecode(t.pubkey),
              let fp = try? CryptoKitBridge.publicKeyFromDER(der) else { return false }
        return CryptoKitBridge.fingerprintHex(CryptoKitBridge.derFromX963(fp.x963Representation)) == t.fingerprint
    }

    // MARK: - Base64URL（无 padding，与安卓 Base64.URL_SAFE or NO_WRAP 对齐）
    static func base64UrlEncode(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func base64UrlDecode(_ s: String) -> Data? {
        var t = s.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        let pad = (4 - t.count % 4) % 4
        t += String(repeating: "=", count: pad)
        return Data(base64Encoded: t)
    }
}
