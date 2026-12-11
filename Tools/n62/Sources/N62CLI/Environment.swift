import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// Everything the commands need from the process: output streams, environment variables, the password prompt
/// and the clock. Tests replace it, so commands run in the test process without touching the real terminal.
public struct CLIEnvironment: Sendable {
    public var standardOutput: @Sendable (String) -> Void
    public var standardError: @Sendable (String) -> Void
    public var variables: [String: String]
    /// True when passwords may be asked for interactively (standard input is a terminal).
    public var isInteractive: Bool
    /// Reads one line of a secret. `prompt` is shown first when the input is a terminal. `nil` means no input
    /// (end of file).
    public var readSecret: @Sendable (_ prompt: String) throws -> String?
    public var now: @Sendable () -> Date
    public var timeZone: TimeZone

    public init(
        standardOutput: @escaping @Sendable (String) -> Void,
        standardError: @escaping @Sendable (String) -> Void,
        variables: [String: String] = [:],
        isInteractive: Bool = false,
        readSecret: @escaping @Sendable (String) throws -> String? = { _ in nil },
        now: @escaping @Sendable () -> Date = { Date() },
        timeZone: TimeZone = .current
    ) {
        self.standardOutput = standardOutput
        self.standardError = standardError
        self.variables = variables
        self.isInteractive = isInteractive
        self.readSecret = readSecret
        self.now = now
        self.timeZone = timeZone
    }

    /// The real process.
    public static var live: CLIEnvironment {
        CLIEnvironment(
            standardOutput: { FileHandle.standardOutput.write(Data($0.utf8)) },
            standardError: { FileHandle.standardError.write(Data($0.utf8)) },
            variables: ProcessInfo.processInfo.environment,
            isInteractive: isatty(STDIN_FILENO) != 0,
            readSecret: { try Terminal.readSecret(prompt: $0) }
        )
    }

    func print(_ text: String) { standardOutput(text + "\n") }
    func warn(_ text: String) { standardError(text + "\n") }
}

/// Reading a password from the terminal (no echo) or from a pipe.
enum Terminal {
    static func readSecret(prompt: String) throws -> String? {
        guard isatty(STDIN_FILENO) != 0 else { return readLine(strippingNewline: true) }
        FileHandle.standardError.write(Data(prompt.utf8))
        var original = termios()
        let canDisableEcho = tcgetattr(STDIN_FILENO, &original) == 0
        if canDisableEcho {
            var silent = original
            silent.c_lflag &= ~tcflag_t(ECHO)
            tcsetattr(STDIN_FILENO, TCSAFLUSH, &silent)
        }
        defer {
            if canDisableEcho { tcsetattr(STDIN_FILENO, TCSAFLUSH, &original) }
            FileHandle.standardError.write(Data("\n".utf8))
        }
        return readLine(strippingNewline: true)
    }
}
