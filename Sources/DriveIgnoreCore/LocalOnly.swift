import Darwin
import Foundation

/// Reads and writes the macOS File Provider "ignore" flag that Google Drive for desktop honors.
///
/// Verified behaviour with Drive for desktop on macOS 26 (File Provider mode):
/// - an item flagged before Drive uploads it is never uploaded;
/// - an item flagged after upload keeps its local files (online-only files are downloaded first)
///   and its cloud copy is moved to Drive's trash;
/// - removing the flag makes Drive upload the item again.
public enum LocalOnly {
    /// The File Provider attribute. The `#P` suffix keeps the attribute local to this Mac.
    public static let ignoreAttribute = "com.apple.fileprovider.ignore#P"
    /// Set by Drive for desktop on items that exist in the cloud.
    public static let driveItemAttribute = "com.google.drivefs.item-id#S"

    public static func isExcluded(_ url: URL) -> Bool {
        hasAttribute(ignoreAttribute, at: url)
    }

    /// True when Drive has already uploaded this item, so excluding it moves the cloud copy to trash.
    public static func isInCloud(_ url: URL) -> Bool {
        hasAttribute(driveItemAttribute, at: url)
    }

    public static func setExcluded(_ excluded: Bool, at url: URL) throws {
        let path = url.path
        if excluded {
            let value: [UInt8] = [0x31] // "1"
            if setxattr(path, ignoreAttribute, value, value.count, 0, XATTR_NOFOLLOW) != 0 {
                throw posixError(path)
            }
        } else if removexattr(path, ignoreAttribute, XATTR_NOFOLLOW) != 0, errno != ENOATTR {
            throw posixError(path)
        }
    }

    static func hasAttribute(_ name: String, at url: URL) -> Bool {
        getxattr(url.path, name, nil, 0, 0, XATTR_NOFOLLOW) >= 0
    }

    static func posixError(_ path: String) -> Error {
        let code = errno
        return NSError(domain: NSPOSIXErrorDomain, code: Int(code), userInfo: [
            NSLocalizedDescriptionKey: "Could not change the sync flag on \(path): \(String(cString: strerror(code)))"
        ])
    }

    /// True for a folder whose contents were never downloaded to this Mac (a File Provider placeholder).
    /// Repositories people work in always have local contents, so placeholders are not searched;
    /// listing them would make Drive fetch folder listings from the network.
    public static func isDatalessFolder(_ url: URL) -> Bool {
        var info = stat()
        guard lstat(url.path, &info) == 0 else { return false }
        return info.st_flags & UInt32(SF_DATALESS) != 0
    }
}
