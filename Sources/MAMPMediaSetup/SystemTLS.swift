import Darwin
import Foundation

enum SystemTLS {
    static let directory = URL(fileURLWithPath: "/Library/Application Support/MAMP Media Setup TLS", isDirectory: true)

    static func localHostname(_ value: String) throws -> String {
        let host = try SSLService.hostname(value)
        guard host == "localhost" || [".localhost", ".test", ".local"].contains(where: host.hasSuffix) else {
            throw SSLService.Failure("Use localhost or a local .localhost, .test, or .local hostname for system trust.")
        }
        return host
    }

    static func install(hostname: String) throws -> SSLCertificate {
        let host = try localHostname(hostname)
        let id = UUID()
        let certificate = SSLCertificate(folder: directory.appendingPathComponent(id.uuidString, isDirectory: true))
        try administratorScript(installation, arguments: [host, String(getuid()), id.uuidString])
        return certificate
    }

    static func identifier(for certificate: SSLCertificate) -> UUID? {
        guard certificate.folder.deletingLastPathComponent().standardizedFileURL.path == directory.path else { return nil }
        return UUID(uuidString: certificate.folder.lastPathComponent)
    }

    static func remove(id: UUID) throws {
        try administratorScript(removal, arguments: [id.uuidString])
    }

    private static func administratorScript(_ script: String, arguments: [String]) throws {
        let command = (["/bin/bash", "-c", script, "--"] + arguments).map { value in
            "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }.joined(separator: " ")
        try TLSProcess.run("/usr/bin/osascript", ["-e", """
            on run argv
                with timeout of 300 seconds
                    do shell script (item 1 of argv) with administrator privileges
                end timeout
            end run
            """, "--", command])
    }

    // The elevated process generates its own key and uses only the fixed system folder.
    static let issue = #"""
    issue_identity() {
        local host="$1" folder="$2" id="$3"
        cat > "$folder/ca.cnf" <<CONFIG
    [req]
    distinguished_name=subject
    x509_extensions=ca
    prompt=no
    [subject]
    CN=MAMP Local TLS $id
    [ca]
    basicConstraints=critical,CA:true,pathlen:0
    keyUsage=critical,keyCertSign,cRLSign
    extendedKeyUsage=serverAuth
    subjectKeyIdentifier=hash
    nameConstraints=critical,@names
    [names]
    permitted;DNS.1=$host
    CONFIG
        cat > "$folder/site.cnf" <<CONFIG
    [req]
    distinguished_name=subject
    prompt=no
    [subject]
    CN=MAMP local development
    [server]
    basicConstraints=critical,CA:false
    keyUsage=critical,digitalSignature,keyEncipherment
    extendedKeyUsage=serverAuth
    subjectKeyIdentifier=hash
    authorityKeyIdentifier=keyid,issuer
    subjectAltName=@names
    [names]
    DNS.1=$host
    CONFIG
        if [[ "$host" == localhost ]]; then
            printf '%s\n' 'permitted;IP.1=127.0.0.1/255.255.255.255' \
                'permitted;IP.2=::1/ffff:ffff:ffff:ffff:ffff:ffff:ffff:ffff' >> "$folder/ca.cnf"
            printf '%s\n' 'IP.1=127.0.0.1' 'IP.2=::1' >> "$folder/site.cnf"
        else
            printf '%s\n' 'excluded;IP.1=0.0.0.0/0.0.0.0' 'excluded;IP.2=::/::' >> "$folder/ca.cnf"
        fi
        /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -sha256 -days 366 -config "$folder/ca.cnf" \
            -keyout "$folder/ca.key" -out "$folder/authority.crt" 2>/dev/null
        /usr/bin/openssl req -new -newkey rsa:2048 -nodes -sha256 -config "$folder/site.cnf" \
            -keyout "$folder/private-key.key" -out "$folder/site.csr" 2>/dev/null
        /usr/bin/openssl x509 -req -sha256 -days 365 -in "$folder/site.csr" \
            -CA "$folder/authority.crt" -CAkey "$folder/ca.key" -CAcreateserial \
            -extfile "$folder/site.cnf" -extensions server -out "$folder/certificate.crt" 2>/dev/null
        /usr/bin/openssl verify -purpose sslserver -CAfile "$folder/authority.crt" "$folder/certificate.crt" >/dev/null
        /bin/rm -f "$folder/ca.key" "$folder/authority.srl" "$folder/ca.cnf" "$folder/site.cnf" "$folder/site.csr"
    }
    """#

    private static let common = #"""
    set -euo pipefail
    export LC_ALL=C
    export PATH=/usr/bin:/bin:/usr/sbin:/sbin
    umask 077
    base='/Library/Application Support/MAMP Media Setup TLS'
    keychain='/Library/Keychains/System.keychain'
    [[ "$(/usr/bin/id -u)" = 0 ]] || exit 1
    valid_id() { [[ "$1" =~ ^[A-F0-9]{8}-[A-F0-9]{4}-[A-F0-9]{4}-[A-F0-9]{4}-[A-F0-9]{12}$ ]]; }
    check_base() {
        [[ -d "$base" && ! -L "$base" && "$(/usr/bin/stat -f '%u:%Lp' "$base")" = '0:755' ]]
    }
    revoke() {
        local certificate="$1" fingerprint found
        fingerprint="$(/usr/bin/openssl x509 -in "$certificate" -noout -fingerprint -sha256 | /usr/bin/cut -d= -f2 | /usr/bin/tr -d :)"
        [[ "$fingerprint" =~ ^[A-Fa-f0-9]{64}$ ]] || return 1
        /usr/bin/security remove-trusted-cert -d "$certificate" 2>/dev/null || true
        found="$(/usr/bin/security find-certificate -a -Z "$keychain")" || return 1
        if /usr/bin/grep -Fxi "SHA-256 hash: $fingerprint" <<< "$found" >/dev/null; then
            /usr/bin/security delete-certificate -Z "$fingerprint" "$keychain" || return 1
        fi
    }
    """#

    private static let installation = common + "\n" + issue + "\n" + #"""
    host="$1"
    uid="$2"
    id="$3"
    [[ "$host" =~ ^[a-z0-9]([a-z0-9.-]*[a-z0-9])?$ ]]
    [[ "$(printf '%s' "$host" | /usr/bin/wc -c)" -le 253 ]]
    case "$host" in localhost|*.localhost|*.test|*.local) ;; *) exit 1 ;; esac
    [[ "$uid" =~ ^[0-9]{1,10}$ ]]
    account="$(/usr/bin/id -un "$uid")"
    [[ "$account" =~ ^[[:alnum:]_.-]+$ ]]
    valid_id "$id"
    if [[ ! -e "$base" && ! -L "$base" ]]; then /bin/mkdir -m 0755 "$base"; fi
    check_base
    folder="$base/$id"
    /bin/mkdir -m 0700 "$folder"
    cleanup() {
        local result=$?
        if [[ "$result" != 0 ]]; then
            if [[ -f "$folder/authority.crt" ]]; then revoke "$folder/authority.crt" || true; fi
            /bin/rm -rf "$folder"
        fi
    }
    trap cleanup EXIT
    issue_identity "$host" "$folder" "$id"
    /bin/chmod 0600 "$folder/private-key.key"
    /bin/chmod +a "user:$account allow read,readattr,readextattr,readsecurity" "$folder/private-key.key"
    /bin/chmod 0644 "$folder/authority.crt" "$folder/certificate.crt"
    /bin/chmod 0711 "$folder"
    /bin/chmod +a "user:$account allow list,search,readattr,readextattr,readsecurity" "$folder"
    /usr/bin/security add-trusted-cert -d -r trustRoot -p ssl -k "$keychain" "$folder/authority.crt"
    """#

    private static let removal = common + "\n" + #"""
    id="$1"
    valid_id "$id"
    check_base
    folder="$base/$id"
    [[ -d "$folder" && ! -L "$folder" && "$(/usr/bin/stat -f '%u:%Lp' "$folder")" = '0:711' ]]
    [[ -f "$folder/authority.crt" && ! -L "$folder/authority.crt" ]]
    revoke "$folder/authority.crt"
    /bin/rm -f "$folder/authority.crt" "$folder/certificate.crt" "$folder/private-key.key"
    /bin/rmdir "$folder"
    """#
}

enum TLSProcess {
    // Bound syntax checks only. An interactive authorization prompt or a large
    // archive operation must not inherit the configuration validation timeout.
    @discardableResult
    static func validate(_ command: String, _ arguments: [String], timeout: Int = 30) throws -> String {
        let alarm = #"alarm shift; exec @ARGV or die "Cannot start validator: $!\n";"#
        return try run("/usr/bin/perl", ["-e", alarm, String(timeout), command] + arguments,
                       validationTimeout: timeout)
    }

    @discardableResult
    static func run(_ command: String, _ arguments: [String], validationTimeout: Int? = nil) throws -> String {
        let process = Process()
        let pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: command)
        process.arguments = arguments
        process.environment = SetupProcess.childEnvironment
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = pipe
        try process.run()
        pipe.fileHandleForWriting.closeFile()
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        if let validationTimeout, process.terminationReason == .uncaughtSignal, process.terminationStatus == SIGALRM {
            throw SSLService.Failure("Web server configuration validation timed out after \(validationTimeout) seconds.")
        }
        let output = String(decoding: data.suffix(8192), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard process.terminationStatus == 0 else {
            throw SSLService.Failure(output.isEmpty ? "\(URL(fileURLWithPath: command).lastPathComponent) failed." : output)
        }
        return output
    }
}
