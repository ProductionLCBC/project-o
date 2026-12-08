// OApp — Spec 10 §2 as corrected 2026-12-08 on Adam's answer after his try of Area 28's build.

import Darwin

/// Spec 10 §2 as corrected 2026-12-08 on Adam's answer after his try of Area
/// 28's build (G-182) — "The app ends a crash of its own quietly: it catches
/// the signal the crash raises and exits at once, so macOS shows no "quit
/// unexpectedly" dialog and writes no crash report, and the engine opens it
/// again."
///
/// macOS reports a process that a signal ends; a process that exits gets no
/// report and no dialog. So each signal a crash raises (an abort, a Swift
/// trap, a bad memory access, a bad instruction, an arithmetic fault, a bad
/// system call) ends the app through `_exit` with 128 plus the signal's
/// number, the shell's convention for a signal's end. A signal handler may
/// safely make only a few calls, and `_exit` is one of them. The handler runs on a
/// stack of its own on the main thread, so a main thread that overflowed its
/// stack ends quietly too; an overflow on another thread still ends by its
/// signal (Area 28 reading). A debugger still stops at the crash: it takes the
/// fault before the fault becomes a signal.
public enum QuietCrash {
    /// The signals a crash raises.
    public static let signals: [Int32] = [SIGABRT, SIGTRAP, SIGSEGV, SIGBUS, SIGILL, SIGFPE, SIGSYS]

    /// The status the app exits with after `signal` ends it quietly.
    public static func exitStatus(for signal: Int32) -> Int32 { 128 + signal }

    /// Sets the quiet end for each of `signals`. Called once, on the main
    /// thread, first thing in the app's process; never in a test's own
    /// process, where a crash must show as one.
    public static func install() {
        let size = Int(SIGSTKSZ) * 4
        if let memory = malloc(size) {
            // Kept for the life of the process: the main thread's stack for the handler.
            var stack = stack_t(ss_sp: memory, ss_size: size, ss_flags: 0)
            sigaltstack(&stack, nil)
        }
        var action = sigaction()
        action.__sigaction_u.__sa_handler = quietEnd
        sigemptyset(&action.sa_mask)
        action.sa_flags = SA_ONSTACK
        for signal in signals { sigaction(signal, &action, nil) }
    }
}

/// The handler: the app ends here, at once, by `_exit` and nothing else.
private func quietEnd(_ signal: Int32) {
    _exit(QuietCrash.exitStatus(for: signal))
}
