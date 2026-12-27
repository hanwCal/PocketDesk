import Darwin
import Foundation

/// One local terminal per session. The owner is responsible for authorizing
/// access, calling stop on disconnect and pausing reads when its queue is full.
@MainActor
final class TerminalProcess {
    private var master: Int32 = -1
    private var pid: pid_t = 0
    private var reader: DispatchSourceRead?
    private var watcher: DispatchSourceProcess?
    private var output: ((Data) -> Void)?
    private var exited: (() -> Void)?
    private var paused = false
    private var ended = false
    private var pending = Data()
    private var generation: UInt = 0
    private nonisolated static let childFlag = "--pocketdesk-local-pty"

    isolated deinit { stop() }

    /// Called before the host initializes AppKit. posix_spawn made this
    /// process a session leader, with the PTY slave as its three standard fds.
    /// No arguments, working directories or environment variables come from
    /// input bytes. Avoid executing Swift in a forked, multithreaded host.
    nonisolated static func runChildIfNeeded() {
        guard CommandLine.arguments.dropFirst().first == childFlag else { return }
        guard CommandLine.arguments.count == 2, getuid() != 0, geteuid() == getuid(),
              getsid(0) == getpid(), isatty(STDIN_FILENO) == 1,
              ioctl(STDIN_FILENO, TIOCSCTTY, 0) == 0,
              tcsetpgrp(STDIN_FILENO, getpgrp()) == 0 else { _exit(126) }
        #if TERMINAL_PROCESS_CHECKS
        let options = "-if" // No user startup files or persistent history during tests.
        #else
        let options = "-il"
        #endif
        withStrings(["zsh", options]) { argv in
            _ = execv("/bin/zsh", argv)
        }
        _exit(127)
    }

    func start(columns: Int, rows: Int, output: @escaping (Data) -> Void,
               exited: @escaping () -> Void) throws {
        guard master == -1 else { throw POSIXError(.EBUSY) }
        guard getuid() != 0, getuid() == geteuid(), getgid() == getegid() else { throw POSIXError(.EPERM) }
        var size = Self.window(columns, rows)
        var primary: Int32 = -1, slave: Int32 = -1
        guard openpty(&primary, &slave, nil, nil, &size) == 0 else { throw Self.error(errno) }
        defer { close(slave) }
        do {
            guard fcntl(primary, F_SETFD, FD_CLOEXEC) != -1,
                  fcntl(slave, F_SETFD, FD_CLOEXEC) != -1,
                  fcntl(primary, F_SETFL, O_NONBLOCK) != -1 else { throw Self.error(errno) }
            pid = try Self.spawn(slave)
        } catch {
            close(primary)
            throw error
        }
        master = primary
        self.output = output
        self.exited = exited
        let current = generation
        let readSource = DispatchSource.makeReadSource(fileDescriptor: primary, queue: .main)
        readSource.setEventHandler { [weak self] in
            guard let self, self.generation == current else { return }
            self.readAvailable()
        }
        // Delay close until GCD has unregistered this fd, even if the same
        // terminal object starts another shell immediately.
        let descriptor = primary
        readSource.setCancelHandler { close(descriptor) }
        reader = readSource
        readSource.activate()

        let process = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .main)
        process.setEventHandler { [weak self] in
            guard let self, self.generation == current else { return }
            self.ended = true
            self.readAvailable()
        }
        watcher = process
        process.activate()
    }

    private nonisolated static func spawn(_ slave: Int32) throws -> pid_t {
        guard let executable = Bundle.main.executableURL?.path else { throw POSIXError(.ENOENT) }
        var actions: posix_spawn_file_actions_t?, attributes: posix_spawnattr_t?
        try check(posix_spawn_file_actions_init(&actions))
        defer { posix_spawn_file_actions_destroy(&actions) }
        try check(posix_spawnattr_init(&attributes))
        defer { posix_spawnattr_destroy(&attributes) }
        for fd in [STDIN_FILENO, STDOUT_FILENO, STDERR_FILENO] {
            try check(posix_spawn_file_actions_adddup2(&actions, slave, fd))
        }
        let home = NSHomeDirectory()
        try check(posix_spawn_file_actions_addchdir(&actions, home))
        let flags = POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_RESETIDS
            | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF
        var mask = sigset_t(), defaults = sigset_t()
        sigemptyset(&mask)
        sigfillset(&defaults)
        try check(posix_spawnattr_setflags(&attributes, Int16(flags)))
        try check(posix_spawnattr_setsigmask(&attributes, &mask))
        try check(posix_spawnattr_setsigdefault(&attributes, &defaults))
        let user = NSUserName()
        let environment = [
            "HOME=" + home, "USER=" + user, "LOGNAME=" + user, "SHELL=/bin/zsh",
            "PATH=/usr/bin:/bin:/usr/sbin:/sbin", "TMPDIR=" + NSTemporaryDirectory(),
            "TERM=xterm-256color", "COLORTERM=truecolor", "TERM_PROGRAM=PocketDesk", "LANG=en_US.UTF-8"
        ]
        var child: pid_t = 0
        let result = withStrings([executable, childFlag]) { argv in
            withStrings(environment) { env in
                posix_spawn(&child, executable, &actions, &attributes, argv, env)
            }
        }
        try check(result)
        return child
    }

    private nonisolated static func withStrings<T>(_ values: [String],
        _ body: (UnsafePointer<UnsafeMutablePointer<CChar>?>) -> T) -> T {
        let cStrings = values.map { strdup($0) } + [nil]
        defer { cStrings.forEach { free($0) } }
        return cStrings.withUnsafeBufferPointer { body($0.baseAddress!) }
    }

    private nonisolated static func error(_ code: Int32) -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
    }
    private nonisolated static func check(_ code: Int32) throws {
        if code != 0 { throw error(code) }
    }

    private static func window(_ columns: Int, _ rows: Int) -> winsize {
        winsize(ws_row: UInt16(min(512, max(1, rows))), ws_col: UInt16(min(1024, max(1, columns))),
                ws_xpixel: 0, ws_ypixel: 0)
    }

    func resize(columns: Int, rows: Int) {
        guard master >= 0 else { return }
        var size = Self.window(columns, rows)
        _ = ioctl(master, TIOCSWINSZ, &size)
    }

    func setPaused(_ value: Bool) {
        guard let reader, paused != value else { return }
        paused = value
        if paused { reader.suspend() }
        else {
            reader.resume()
            if ended { readAvailable() }
        }
    }

    private func readAvailable() {
        guard !paused, master >= 0 else { return }
        let current = generation
        var bytes = [UInt8](repeating: 0, count: 16 * 1024)
        let count = bytes.withUnsafeMutableBytes { Darwin.read(master, $0.baseAddress, $0.count) }
        if count > 0 {
            output?(Data(bytes.prefix(count)))
            // The process notification may precede its final PTY bytes.
            if ended && generation == current {
                DispatchQueue.main.async { [weak self] in
                    if self?.generation == current { self?.readAvailable() }
                }
            }
        } else if count == 0 || (errno != EINTR && (errno != EAGAIN || ended)) {
            finish()
        }
    }

    func input(_ bytes: Data) {
        guard master >= 0, !ended, !bytes.isEmpty else { return }
        // A stopped foreground program must not allow an unbounded paste.
        guard bytes.count <= 256 * 1024 - pending.count else { finish(); return }
        let drain = pending.isEmpty
        pending.append(bytes)
        if drain { writeAvailable() }
    }

    private func writeAvailable() {
        guard master >= 0, !ended, !pending.isEmpty else { return }
        let count = pending.withUnsafeBytes { Darwin.write(master, $0.baseAddress, min($0.count, 16 * 1024)) }
        if count > 0 { pending.removeFirst(count) }
        else if count == 0 || (errno != EINTR && errno != EAGAIN) { finish(); return }
        guard !pending.isEmpty else { return }
        let current = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(5)) { [weak self] in
            if self?.generation == current { self?.writeAvailable() }
        }
    }

    private func finish() {
        let notify = exited
        stop()
        notify?()
    }

    func stop() {
        guard master >= 0 else { return }
        generation &+= 1
        let child = pid
        let foreground = tcgetpgrp(master)
        watcher?.cancel()
        watcher = nil
        if paused { reader?.resume() }
        reader?.cancel()
        reader = nil
        master = -1
        pid = 0
        paused = false
        ended = false
        pending = Data()
        output = nil
        exited = nil
        // Signal only this terminal's foreground job and shell. Reap off
        // the UI thread, including if the helper is still starting up.
        if foreground > 1, foreground != child, getsid(foreground) == child {
            killpg(foreground, SIGHUP)
        }
        kill(child, SIGHUP)
        DispatchQueue.global(qos: .utility).async {
            for _ in 0..<20 {
                let result = waitpid(child, nil, WNOHANG)
                if result == child || (result < 0 && errno == ECHILD) { return }
                usleep(25_000)
            }
            // An unreaped child still owns its PID. Do not signal a PID that
            // no longer belongs to this process.
            if waitpid(child, nil, WNOHANG) == 0 {
                kill(child, SIGKILL)
                while waitpid(child, nil, 0) == -1 && errno == EINTR {}
            }
        }
    }
}
