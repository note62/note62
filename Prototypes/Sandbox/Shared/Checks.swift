import Darwin
import Foundation

/// Low-level environment checks shared by the probe app and the fake agent.
/// They use POSIX calls so the errno of a sandbox denial is reported verbatim.
enum Checks {
    static func errnoText() -> String {
        let code = errno
        return "errno=\(code) (\(String(cString: strerror(code))))"
    }

    /// The real home directory (`getpwuid`), not the sandbox container `$HOME`.
    static var realHome: String {
        if let pw = getpwuid(getuid()), let dir = pw.pointee.pw_dir { return String(cString: dir) }
        return "?"
    }

    static func list(_ path: String) -> String {
        guard let dir = opendir(path) else { return "DENIED opendir \(path): \(errnoText())" }
        defer { closedir(dir) }
        var count = 0
        while readdir(dir) != nil { count += 1 }
        return "OK opendir \(path): \(count) entries"
    }

    static func read(_ path: String) -> String {
        let fd = open(path, O_RDONLY)
        if fd < 0 { return "DENIED open(r) \(path): \(errnoText())" }
        defer { close(fd) }
        var buf = [UInt8](repeating: 0, count: 64)
        let n = Darwin.read(fd, &buf, buf.count)
        return n >= 0 ? "OK read \(path): \(n) bytes" : "DENIED read \(path): \(errnoText())"
    }

    static func write(_ path: String) -> String {
        let fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0o644)
        if fd < 0 { return "DENIED open(w) \(path): \(errnoText())" }
        defer { close(fd) }
        let text = "written by pid \(getpid())\n"
        let n = Darwin.write(fd, text, text.utf8.count)
        return n > 0 ? "OK write \(path)" : "DENIED write \(path): \(errnoText())"
    }

    /// DNS lookup via getaddrinfo (needs network-client in the sandbox).
    static func dns(_ host: String) -> String {
        var hints = addrinfo()
        hints.ai_socktype = SOCK_STREAM
        var res: UnsafeMutablePointer<addrinfo>?
        let rc = getaddrinfo(host, "443", &hints, &res)
        if rc == 0 {
            freeaddrinfo(res)
            return "OK dns \(host)"
        }
        return "FAIL dns \(host): \(String(cString: gai_strerror(rc))) (\(rc))"
    }

    /// TCP connect to a literal IPv4 address (no DNS) with a 4 s timeout.
    static func tcp(_ ip: String, _ port: UInt16) -> String {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        if fd < 0 { return "DENIED socket: \(errnoText())" }
        defer { close(fd) }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        inet_pton(AF_INET, ip, &addr.sin_addr)
        let flags = fcntl(fd, F_GETFL)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)
        let rc = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if rc == 0 { return "OK tcp \(ip):\(port)" }
        if errno != EINPROGRESS { return "DENIED connect \(ip):\(port): \(errnoText())" }
        var pfd = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        if poll(&pfd, 1, 4000) <= 0 { return "TIMEOUT connect \(ip):\(port)" }
        var err: Int32 = 0
        var len = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(fd, SOL_SOCKET, SO_ERROR, &err, &len)
        if err == 0 { return "OK tcp \(ip):\(port)" }
        return "DENIED connect \(ip):\(port): errno=\(err) (\(String(cString: strerror(err))))"
    }

    /// All checks an agent would need, as ordered (name, result) pairs.
    static func all(vault: String?, homeFile: String?) -> [(String, String)] {
        var out: [(String, String)] = []
        let env = ProcessInfo.processInfo.environment
        out.append(("pid", "\(getpid())"))
        out.append(("sandboxed", env["APP_SANDBOX_CONTAINER_ID"] ?? "no"))
        out.append(("HOME env", env["HOME"] ?? "?"))
        if let vault {
            out.append(("vault list", list(vault)))
            out.append(("vault read", read(vault + "/note.md")))
            out.append(("vault write", write(vault + "/written-by-\(getpid()).md")))
        }
        out.append(("home list", list(realHome)))
        if let homeFile { out.append(("home read", read(homeFile))) }
        out.append(("home write", write(realHome + "/n62-sandbox-probe-\(getpid()).tmp")))
        out.append(("dns", dns("example.com")))
        out.append(("tcp", tcp("1.1.1.1", 443)))
        return out
    }
}
