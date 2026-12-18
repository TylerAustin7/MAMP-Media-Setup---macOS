// Run only on a trusted provider Mac. This file is outside the app target.
import CryptoKit
import Foundation

struct ProviderError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

func base64URL(_ data: Data) -> String {
    data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
}

let messages = [
    "update": "A software update is available.",
    "backup": "Backup completed.",
    "restore": "Restore completed.",
    "canceled": "The transfer was canceled. No destination changes were kept.",
    "failed": "A transfer needs attention. Review the details in MAMP Media Setup."
]

func makeRequest(event: String, token: String, sandbox: Bool, team: String, keyID: String,
                 key: P256.Signing.PrivateKey) throws -> URLRequest {
    let host = sandbox ? "api.sandbox.push.apple.com" : "api.push.apple.com"
    guard let message = messages[event], !token.isEmpty, token.count.isMultiple(of: 2),
          token.allSatisfy({ $0.isASCII && $0.isHexDigit }),
          [team, keyID].allSatisfy({ $0.range(of: #"^[A-Z0-9]{10}$"#, options: .regularExpression) != nil }),
          let url = URL(string: "https://\(host)/3/device/\(token)") else {
        throw ProviderError("Check the event, device token, team ID and key ID.")
    }
    let header = try JSONSerialization.data(withJSONObject: ["alg": "ES256", "kid": keyID])
    let claims = try JSONSerialization.data(withJSONObject: ["iss": team, "iat": Int(Date().timeIntervalSince1970)])
    let input = base64URL(header) + "." + base64URL(claims)
    let signature = try key.signature(for: Data(input.utf8))
    var request = URLRequest(url: url, timeoutInterval: 30)
    request.httpMethod = "POST"
    request.setValue("bearer \(input).\(base64URL(signature.rawRepresentation))", forHTTPHeaderField: "authorization")
    request.setValue("dev.tyleraustin.mamp-media-setup", forHTTPHeaderField: "apns-topic")
    request.setValue("alert", forHTTPHeaderField: "apns-push-type")
    request.setValue("application/json", forHTTPHeaderField: "content-type")
    request.httpBody = try JSONSerialization.data(withJSONObject: [
        "aps": ["alert": ["title": "MAMP Media Setup", "body": message], "sound": "default"]
    ])
    return request
}

func send() async throws {
    let arguments = Array(CommandLine.arguments.dropFirst())
    if arguments == ["--self-test"] {
        let key = P256.Signing.PrivateKey()
        for event in messages.keys {
            let request = try makeRequest(event: event, token: String(repeating: "ab", count: 32),
                                          sandbox: true, team: "TESTTEAM01", keyID: "TESTKEY001", key: key)
            let parts = (request.value(forHTTPHeaderField: "authorization") ?? "").dropFirst(7).split(separator: ".")
            guard parts.count == 3, let body = request.httpBody, body.count <= 4096,
                  request.url?.host == "api.sandbox.push.apple.com",
                  let bytes = Data(base64Encoded: parts[2].replacingOccurrences(of: "-", with: "+")
                    .replacingOccurrences(of: "_", with: "/") + "=="),
                  try key.publicKey.isValidSignature(P256.Signing.ECDSASignature(rawRepresentation: bytes),
                    for: Data(parts.prefix(2).joined(separator: ".").utf8)) else {
                throw ProviderError("Offline signing test failed.")
            }
        }
        print("Verified all APNs request signatures offline.")
        return
    }
    let env = ProcessInfo.processInfo.environment
    guard arguments.count == 2, ["sandbox", "production"].contains(arguments[0]),
          let team = env["APNS_TEAM_ID"], let keyID = env["APNS_KEY_ID"],
          let path = env["APNS_KEY_FILE"], let token = readLine() else {
        throw ProviderError("Supply the environment and event, APNs key settings, and a device token on standard input.")
    }
    let key = try P256.Signing.PrivateKey(pemRepresentation: String(contentsOfFile: path, encoding: .utf8))
    let request = try makeRequest(event: arguments[1], token: token, sandbox: arguments[0] == "sandbox",
                                  team: team, keyID: keyID, key: key)
    let session = URLSession(configuration: .ephemeral)
    defer { session.invalidateAndCancel() }
    let (data, response) = try await session.data(for: request)
    guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
        let result = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        throw ProviderError("APNs rejected the request. \(result?["reason"] as? String ?? "Check provider settings.")")
    }
    print("APNs accepted the request.")
}

do {
    try await send()
} catch {
    // Transport errors can contain the complete device URL.
    print((error as? ProviderError)?.message ?? "Check the signing key and network connection.")
    exit(1)
}
