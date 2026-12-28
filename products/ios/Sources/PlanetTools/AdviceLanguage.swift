import Foundation
import PlanetCore

extension AdviceLanguage {
    func tools(_ source: String, _ arguments: any CustomStringConvertible...) -> String {
        message(source, arguments, in: .module)
    }
}

extension PlayerPassage {
    func tools(_ source: String, _ arguments: String...) -> String {
        message(source, arguments, in: .module)
    }
}
