// Signature self-check (0.4 Guard G7 and C2). Kiyo Studio and the Kiyo Pro camera each check their own code
// signature at run time: strict validation, an Apple-issued certificate chain, and a Team ID. The Team ID is
// never written in this source: it is read from the signature. Kiyo Studio compares its own Team ID with the
// camera's. A release build can also set KIYO_TEAM_HASH (the SHA-256 of the expected Team ID, not the ID),
// and then both parts compare against it. A re-signed copy fails one of those checks.
// Honest limit: anyone who can change the binary can also remove this check. It catches casual re-signing
// and damaged copies; it is not DRM.
import Foundation
import Security
import CryptoKit

enum SelfCheck {
    struct Result {
        let ok: Bool
        let team: String?
        let detail: String
    }

    static func check(_ code: SecStaticCode) -> Result {
        let flags = SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckAllArchitectures | kSecCSCheckNestedCode)
        var req: SecRequirement?
        SecRequirementCreateWithString("anchor apple generic" as CFString, [], &req)
        let st = SecStaticCodeCheckValidity(code, flags, req)
        var info: CFDictionary?
        SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info)
        let team = (info as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String
        if st != errSecSuccess {
            return Result(ok: false, team: team, detail: "signature check failed (\(st))")
        }
        guard let t = team, !t.isEmpty else { return Result(ok: false, team: nil, detail: "no Team ID") }
        if let want = Bundle.main.object(forInfoDictionaryKey: "KiyoTeamHash") as? String,
           want.count == 64 {
            let got = SHA256.hash(data: Data(t.utf8)).map { String(format: "%02x", $0) }.joined()
            if got != want.lowercased() { return Result(ok: false, team: t, detail: "not the official signer") }
        }
        return Result(ok: true, team: t, detail: "signed")
    }

    static func check(path: URL) -> Result {
        var s: SecStaticCode?
        guard SecStaticCodeCreateWithPath(path as CFURL, [], &s) == errSecSuccess, let s else {
            return Result(ok: false, team: nil, detail: "missing")
        }
        return check(s)
    }

    /// This running program.
    static func checkSelf() -> Result {
        var c: SecCode?, s: SecStaticCode?
        guard SecCodeCopySelf([], &c) == errSecSuccess, let c,
              SecCodeCopyStaticCode(c, [], &s) == errSecSuccess, let s else {
            return Result(ok: false, team: nil, detail: "cannot read own signature")
        }
        return check(s)
    }

    /// 0.4 C5, light anti-debug. Only in builds made by driver/release.sh (KIYO_RELEASE); Debug and everyday
    /// Release builds are untouched. PT_DENY_ATTACH turns away a debugger that tries to attach later, and
    /// P_TRACED says whether one was already attached at launch. Honest limit: a skilled reverser gets
    /// around both in minutes. The hardened runtime (no get-task-allow) is the real block; this is a speed bump.
    @discardableResult
    static func denyDebugger() -> Bool {
        #if KIYO_RELEASE
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, getpid()]
        let traced = sysctl(&mib, 4, &info, &size, nil, 0) == 0 && (info.kp_proc.p_flag & P_TRACED) != 0
        // Swift does not import ptrace(2); look it up in libc. PT_DENY_ATTACH is 31 in <sys/ptrace.h>.
        typealias PtraceFn = @convention(c) (CInt, pid_t, UnsafeMutableRawPointer?, CInt) -> CInt
        if let sym = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "ptrace") {   // RTLD_DEFAULT
            _ = unsafeBitCast(sym, to: PtraceFn.self)(31, 0, nil, 0)
        }
        return traced
        #else
        return false
        #endif
    }

    /// Kiyo Studio: itself, the camera inside it, and the same Team ID on both.
    static func checkApp() -> Result {
        let me = checkSelf()
        guard me.ok else { return me }
        let ext = Bundle.main.bundleURL.appendingPathComponent(
            "Contents/Library/SystemExtensions/io.github.kiyoctl.KiyoDriver.Camera.systemextension")
        let cam = check(path: ext)
        guard cam.ok else { return Result(ok: false, team: me.team, detail: "camera: \(cam.detail)") }
        guard cam.team == me.team else { return Result(ok: false, team: me.team, detail: "camera has another signer") }
        return me
    }
}
