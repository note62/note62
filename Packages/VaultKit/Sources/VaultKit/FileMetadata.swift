import Foundation

#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

/// Copies the metadata an atomic replace would otherwise lose: extended attributes (Finder tags, `user.*`
/// on Linux), ACLs, and owner/group where the process is allowed to set them.
///
/// Every step is best effort: a file system without xattr support, a missing privilege or any other failure is
/// ignored, because saving the user's text matters more than preserving a tag.
enum FileMetadata {
    static func copy(from source: String, to destination: String) {
        #if canImport(Darwin)
        // COPYFILE_XATTR carries every extended attribute (Finder tags, quarantine, ...); COPYFILE_ACL the ACL.
        _ = copyfile(source, destination, nil, copyfile_flags_t(COPYFILE_XATTR | COPYFILE_ACL))
        #else
        copyLinuxAttributes(from: source, to: destination)
        #endif
        copyOwner(from: source, to: destination)
    }

    /// Owner and group of the old file. Setting the owner needs root, the group a membership; failures are fine.
    private static func copyOwner(from source: String, to destination: String) {
        var info = stat()
        guard stat(source, &info) == 0 else { return }
        _ = chown(destination, info.st_uid, info.st_gid)
    }

    #if !canImport(Darwin)
    /// `user.*` attributes and the POSIX ACL attributes (`system.posix_acl_*`). Other namespaces
    /// (`security.*`, `trusted.*`) are managed by the kernel or need privileges and are left alone.
    private static func copyLinuxAttributes(from source: String, to destination: String) {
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
/// `listxattr`, `getxattr` and `setxattr` of libc. Swift's Glibc module does not import `<sys/xattr.h>`, so the
/// functions are looked up at run time; when they are not found the attributes are simply not copied.
struct LinuxXattr: Sendable {
    typealias ListFunction = @convention(c) (UnsafePointer<CChar>, UnsafeMutablePointer<CChar>?, Int) -> Int
    typealias GetFunction =
        @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafeMutableRawPointer?, Int) -> Int
    typealias SetFunction =
        @convention(c) (UnsafePointer<CChar>, UnsafePointer<CChar>, UnsafeRawPointer?, Int, Int32) -> Int32

    let list: ListFunction
    let get: GetFunction
    let set: SetFunction

    static let shared: LinuxXattr? = {
        // RTLD_DEFAULT is the null handle.
        guard let list = dlsym(nil, "listxattr"), let get = dlsym(nil, "getxattr"), let set = dlsym(nil, "setxattr")
        else { return nil }
        return LinuxXattr(
            list: unsafeBitCast(list, to: ListFunction.self), get: unsafeBitCast(get, to: GetFunction.self),
            set: unsafeBitCast(set, to: SetFunction.self))
    }()
}
#endif
