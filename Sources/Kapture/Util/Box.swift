import Combine

/// Observable value holder. Used instead of SwiftUI's @State, which is a compiler macro whose
/// plugin isn't shipped with the Command Line Tools (only with full Xcode).
final class Box<T>: ObservableObject {
    @Published var value: T
    init(_ value: T) { self.value = value }
}
