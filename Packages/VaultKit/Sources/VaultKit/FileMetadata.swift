import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Copies the metadata an atomic replace would otherwise lose: extended attributes (Finder tags, `user.*`
/// on Linux) and ACLs. Works on open descriptors, so nothing is looked up by path a second time.
///
/// Every step is best effort: a file system without xattr support, a missing privilege or any other failure is
/// ignored, because saving the user's text matters more than preserving a tag.
enum FileMetadata {
    static func copy(from source: Int32, to destination: Int32) {
        #if canImport(Darwin)
        // COPYFILE_XATTR carries every extended attribute (Finder tags, quarantine, ...); COPYFILE_ACL the ACL.
        _ = fcopyfile(source, destination, nil, copyfile_flags_t(COPYFILE_XATTR | COPYFILE_ACL))
        #else
        copyLinuxAttributes(from: source, to: destination)
        #endif
    }

    #if !canImport(Darwin)
    /// `user.*` attributes and the POSIX ACL attributes (`system.posix_acl_*`). Other namespaces
    /// (`security.*`, `trusted.*`) are managed by the kernel or need privileges and are left alone.
    private static func copyLinuxAttributes(from source: Int32, to destination: Int32) {
        guard let xattr = LinuxXattr.shared else { return }
        let size = xattr.list(source, nil, 0)
        guard size > 0 else { return }
        var names = [CChar](repeating: 0, count: size)
        guard xattr.list(source, &names, size) == size else { return }
        var start = 0
        for index in 0..<names.count where names[index] == 0 {
            let name = String(cString: Array(names[start...index]))
            start = index + 1
            guard name.hasPrefix("user.") || name.hasPrefix("system.posix_acl_") else { continue }
            let length = xattr.get(source, name, nil, 0)
            guard length >= 0 else { continue }
            var value = [UInt8](repeating: 0, count: length)
            let read = xattr.get(source, name, &value, length)
            guard read >= 0 else { continue }
            _ = xattr.set(destination, name, value, read, 0)
        }
    }
    #endif
}

#if !canImport(Darwin)
/// `flistxattr`, `fgetxattr` and `fsetxattr` of libc. Swift's Glibc module does not import `<sys/xattr.h>`, so
/// the functions are looked up at run time; when they are not found the attributes are simply not copied.
struct LinuxXattr: Sendable {
    typealias ListFunction = @convention(c) (Int32, UnsafeMutablePointer<CChar>?, Int) -> Int
    typealias GetFunction = @convention(c) (Int32, UnsafePointer<CChar>, UnsafeMutableRawPointer?, Int) -> Int
    typealias SetFunction = @convention(c) (Int32, UnsafePointer<CChar>, UnsafeRawPointer?, Int, Int32) -> Int32

    let list: ListFunction
    let get: GetFunction
    let set: SetFunction

    static let shared: LinuxXattr? = {
        // RTLD_DEFAULT is the null handle.
        guard let list = dlsym(nil, "flistxattr"), let get = dlsym(nil, "fgetxattr"),
            let set = dlsym(nil, "fsetxattr")
        else { return nil }
        return LinuxXattr(
            list: unsafeBitCast(list, to: ListFunction.self), get: unsafeBitCast(get, to: GetFunction.self),
            set: unsafeBitCast(set, to: SetFunction.self))
    }()
}
#endif
