/// An action a view passes down through the environment. An `@Entry` of a bare closure type is a compiler warning;
/// SwiftUI compares this wrapper no better than the closure, so views update as before.
public struct EnvironmentAction<Input> {
    private let action: @MainActor (Input) -> Void

    public init(_ action: @escaping @MainActor (Input) -> Void) {
        self.action = action
    }

    @MainActor public func callAsFunction(_ input: Input) {
        action(input)
    }
}

extension EnvironmentAction where Input == Void {
    @MainActor public func callAsFunction() {
        action(())
    }
}
