import Foundation
import PlanetCore

extension AdviceLanguage {
    func tools(_ source: String, _ arguments: any CustomStringConvertible...) -> String {
        message(source, arguments, in: .module)
    }

    func toolsCount(_ source: String, _ count: Int, _ arguments: any CustomStringConvertible...,
                    one: String? = nil) -> String {
        countedMessage(source, count, arguments, one: one, in: .module)
    }
}

extension PlayerPassage {
    func tools(_ source: String, _ arguments: String...) -> String {
        message(source, arguments, in: .module)
    }
}
