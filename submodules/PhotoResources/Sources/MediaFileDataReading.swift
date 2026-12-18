import Foundation
import Postbox

public func readMediaFileData(path: String, complete: Bool) -> Data? {
    if MediaBoxContent.isProtected(path: path) {
        return MediaBoxContent.read(path: path)
    }
    return try? Data(contentsOf: URL(fileURLWithPath: path), options: complete ? .mappedIfSafe : [])
}
