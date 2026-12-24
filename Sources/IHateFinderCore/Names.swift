import Foundation

extension String {
    /// The end of a file's name that says what it is. `보고서 1.2 최종` and `메모 v1.3` have none, although there is a dot in them.
    public var fileExtension: String {
        let type = (self as NSString).pathExtension
        return type.contains(where: \.isWhitespace) || (type.count < 3 && type.allSatisfy(\.isNumber)) ? "" : type
    }
}
