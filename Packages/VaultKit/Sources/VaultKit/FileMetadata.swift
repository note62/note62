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
        let size = listxattr(source, nil, 0)
        guard size > 0 else { return }
        var names = [CChar](repeating: 0, count: size)
        guard listxattr(source, &names, size) == size else { return }
        var start = 0
        for index in 0..<names.count where names[index] == 0 {
            let name = String(cString: Array(names[start...index]))
            start = index + 1
            guard name.hasPrefix("user.") || name.hasPrefix("system.posix_acl_") else { continue }
            let length = getxattr(source, name, nil, 0)
            guard length >= 0 else { continue }
            var value = [UInt8](repeating: 0, count: length)
            let read = getxattr(source, name, &value, length)
            guard read >= 0 else { continue }
            _ = setxattr(destination, name, value, read, 0)
        }
    }
    #endif
}
