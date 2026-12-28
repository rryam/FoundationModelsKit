import Foundation

extension String? {
  /// The model often sends an empty text for an argument that it means to leave out.
  var nonBlank: String? {
    self?.allSatisfy(\.isWhitespace) == false ? self : nil
  }
}
