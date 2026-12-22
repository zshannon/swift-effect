@_exported import Observation
import SwiftUI

public typealias PipeAnimation = Animation

/// Publishes per-output notifications once the owner has installed its complete value snapshot.
@MainActor
public struct PipeOutputChanges {
    private var groups: [(animation: Animation?, notify: [() -> Void])] = [(nil, [])]

    public init() {}

    public mutating func append(animation: Animation?, _ notify: @escaping () -> Void) {
        if let index = groups.firstIndex(where: { $0.animation == animation }) {
            groups[index].notify.append(notify)
        } else {
            groups.append((animation, [notify]))
        }
    }

    public func publish() {
        for group in groups where !group.notify.isEmpty {
            let transaction = group.animation.map(Transaction.init(animation:)) ?? Transaction()
            withTransaction(transaction) {
                for notify in group.notify {
                    notify()
                }
            }
        }
    }
}
