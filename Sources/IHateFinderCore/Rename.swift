import Foundation

extension FileOps {
    /// Why a new name cannot be used; nil when it can.
    public static func nameProblem(_ name: String) -> String? {
        if name.isEmpty { return "이름이 비어 있습니다." }
        if name.contains("/") { return "이름에 ‘/’는 쓸 수 없습니다." }
        if name == "." || name == ".." { return "그 이름은 쓸 수 없습니다." }
        if name.rangeOfCharacter(from: .newlines) != nil { return "이름에 줄바꿈은 쓸 수 없습니다." }
        return nil
    }
}
