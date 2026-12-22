#if os(macOS)
    import AppKit
    @testable import EffectSwift
    import EffectSwiftTesting
    import SwiftUI
    import Testing

    private enum Lifetime: Hashable, Sendable {
        case presentation
        case survivor
    }

    @Service
    private protocol Haptics: Sendable {
        func impact(_ style: Lifetime) async
    }

    @Service
    private protocol Parking: Sendable {
        func park(_ lifetime: Lifetime) async -> Bool
    }

    @Layer(for: Time.self)
    private struct ObservedTime: Time {
        let clock: TestClock
        var now: ContinuousClock.Instant {
            let instant = clock.now
            reads.record(instant)
            return instant
        }

        let reads: Recording<ContinuousClock.Instant>

        func sleep(for duration: Duration) async throws {
            try await clock.sleep(for: duration)
        }
    }

    @Pipe
    private struct Panel {
        var body: some Pipeline {
            Input(\.left, Int.self, initial: 0)
            Input(\.right, Int.self, initial: 0)
            Input(\.scopedAnswer, Bool.self, initial: false)
            Input(\.survivorAnswer, Bool.self, initial: false)
            Event(\.bump)
            Event(\.fresh)
            Event(\.wait)
            Scan(\.bumps, Int.self, initial: 0, reset: \.fresh) { count, turn in
                count + (turn.bump ? 1 : 0)
            }
            Output(\.count, Int.self) { turn in turn.bumps }
            Output(\.first, Int.self, animation: { _ in .linear }) { turn in turn.left }
            Output(\.sibling, Int.self, animation: { _ in .spring }) { turn in turn.left * 2 }
            Output(\.second, Int.self) { turn in turn.right }
            Output(\.scoped, Bool.self) { turn in turn.scopedAnswer }
            Output(\.survived, Bool.self) { turn in turn.survivorAnswer }
            Effect(on: \.bump, strategy: .merge, survives: "feedback") { _ in
                await use(Haptics.self).impact(.presentation)
            }
            Effect(on: \.wait, reset: \.fresh, sends: \.scopedAnswer, strategy: .merge) { _ in
                await use(Parking.self).park(.presentation) ? true : nil
            }
            Effect(on: \.wait, sends: \.survivorAnswer, strategy: .merge,
                   survives: "delivers across presentations")
            { _ in
                await use(Parking.self).park(.survivor) ? true : nil
            }
        }
    }

    @Pipe
    private struct JoySheet {
        var body: some Pipeline {
            Input(\.hasTray, Bool.self, initial: hasTray)
            Output(\.showsTray, Bool.self) { turn in turn.hasTray }
        }

        let hasTray: Bool
    }

    private struct ConfiguredSheetView: View {
        @PipeState(JoySheet(hasTray: false)) private var sheet

        var body: some View {
            Text(sheet.showsTray ? "Tray" : "No tray")
        }
    }

    private struct PanelView: View {
        let animations: Recording<Animation?>?
        var body: some View {
            let _ = clockReadsAtRender?.record(clockReads?.values ?? [])
            let _ = renders.record("\(panel.first):\(panel.count)")
            Text("\(panel.first):\(panel.count)")
                .transaction { transaction in animations?.record(transaction.animation) }
                .onAppear { handles.record(panel) }
        }

        let clockReads: Recording<ContinuousClock.Instant>?
        let clockReadsAtRender: Recording<[ContinuousClock.Instant]>?
        let handles: Recording<PipeHandle<Panel>>
        let renders: Recording<String>

        @PipeState(Panel.self) private var panel
    }

    @MainActor
    @Suite(.serialized, .timeLimit(.minutes(1)))
    struct EffectSwiftTests {
        private let animations = Recording<Animation?>()
        private let cancelled = Recording<Lifetime>()
        private let clock = TestClock()
        private let handles = Recording<PipeHandle<Panel>>()
        private let impacts = Recording<HapticsLayer.Call>()
        private var parking: ParkingLayer {
            ParkingLayer(park: { [cancelled, clock] lifetime in
                await withTaskCancellationHandler {
                    do {
                        try await clock.sleep(for: .seconds(1))
                        return true
                    } catch {
                        return false
                    }
                } onCancel: {
                    cancelled.record(lifetime)
                }
            })
        }

        private let renders = Recording<String>()
        private var view: PanelView {
            PanelView(
                animations: animations,
                clockReads: nil,
                clockReadsAtRender: nil,
                handles: handles,
                renders: renders
            )
        }

        @Test
        func observesOnlyOutputsTheViewReads() async throws(any Error) {
            let window = host(ProvidedPanel)
            await layout(window) { !handles.values.isEmpty }
            let panel = try #require(handles.values.last)
            let initial = renders.values
            #expect(initial == ["0:0"])

            panel.send(\.right, 5)
            await layout(window)
            #expect(panel.second == 5)
            #expect(renders.values == initial)

            panel.send(\.left, 1)
            await layout(window) { renders.values.count > initial.count }
            #expect(renders.values == initial + ["1:0"])
        }

        @Test
        func animatedPublicationUpdatesTheHostedViewWithCoherentValues() async throws(any Error) {
            let window = host(ProvidedPanel)
            await layout(window) { !handles.values.isEmpty }
            let panel = try #require(handles.values.last)
            let observed = Recording<[Int]>()
            withObservationTracking {
                _ = panel.first
            } onChange: {
                MainActor.assumeIsolated { observed.record([panel.first, panel.sibling]) }
            }
            withObservationTracking {
                _ = panel.sibling
            } onChange: {
                MainActor.assumeIsolated { observed.record([panel.first, panel.sibling]) }
            }

            panel.send(\.left, 3)
            await layout(window) { renders.values.last == "3:0" }
            #expect(observed.values == [[3, 6], [3, 6]])
            #expect(animations.values.contains(.linear))
            #expect(renders.values.last == "3:0")
        }

        @Test
        func provisionShadowsByServiceAndSuppliesTimeBeforeFirstRender() async throws(any Error) {
            let atRender = Recording<[ContinuousClock.Instant]>()
            let clockReads = Recording<ContinuousClock.Instant>()
            let outer = Recording<HapticsLayer.Call>()
            let root = PanelView(
                animations: nil, clockReads: clockReads, clockReadsAtRender: atRender, handles: handles,
                renders: renders
            )
            .provide {
                HapticsLayer.recording(into: impacts)
                parking
            }
            .provide {
                TestClock(now: clock.now - .seconds(500))
                HapticsLayer.recording(into: outer)
                ObservedTime(clock: clock, reads: clockReads)
            }
            let window = host(root)
            await layout(window) { !handles.values.isEmpty }
            let panel = try #require(handles.values.last)
            #expect(atRender.values.first == [clock.now])
            #expect(clockReads.values == [clock.now])

            panel.send(\.bump)
            await layout(window) { !impacts.values.isEmpty || !outer.values.isEmpty }
            #expect(impacts.values == [.impact(.presentation)])
            #expect(outer.values.isEmpty)
        }

        @Test
        func resetsOnlyPresentationEffectsAndDeliversSurvivorFeedback() async throws(any Error) {
            let window = host(view.provide {
                HapticsLayer.recording(into: impacts)
                parking
            })
            await layout(window) { !handles.values.isEmpty }
            let panel = try #require(handles.values.last)
            panel.send(\.bump)
            panel.send(\.wait)
            await layout(window) { clock.sleeperCount == 2 }
            #expect(panel.count == 1)
            #expect(clock.sleeperCount == 2)

            panel.send(\.fresh)
            #expect(panel.count == 0)
            #expect(cancelled.values == [.presentation])
            #expect(clock.sleeperCount == 1)
            clock.advance(by: .seconds(1))
            await layout(window) { panel.survived || panel.scoped }
            #expect(!panel.scoped)
            #expect(panel.survived)
        }

        @Test
        func replacingViewIdentityCancelsEffectsDespiteAnEscapedHandle() async throws(any Error) {
            let hosting = NSHostingView(rootView: Identified(1))
            let window = host(hosting)
            await layout(window) { !handles.values.isEmpty }
            let first = try #require(handles.values.last)
            first.send(\.left, 9)
            first.send(\.wait)
            await layout(window) { clock.sleeperCount == 2 }
            #expect(clock.sleeperCount == 2)

            hosting.rootView = Identified(2)
            await layout(window) { handles.values.count >= 2 && clock.sleeperCount == 0 }
            let second = try #require(handles.values.last)
            #expect(handles.values.count == 2)
            #expect(Set(cancelled.values) == [.presentation, .survivor])
            #expect(clock.sleeperCount == 0)
            #expect(second.first == 0)
            first.send(\.left, 8)
            #expect(first.first == 9)
        }

        @Test
        func releasingViewStorageCancelsEffectsInTheSameActorTurn() async {
            var storage: PipeStorage<Panel>? = PipeStorage(makePipe: Panel.init)
            storage?
                .update(context: EffectContext().providing(clock).providing(parking)
                    .providing(HapticsLayer.recording(into: impacts)))
            #expect(storage?.runtime?.lastTurn.now == clock.now)
            storage?.runtime?.send(\.wait)
            while !Task.isCancelled, clock.sleeperCount < 2 {
                await drainMainQueue()
            }
            #expect(clock.sleeperCount == 2)
            storage = nil
            #expect(Set(cancelled.values) == [.presentation, .survivor])
            #expect(clock.sleeperCount == 0)
        }

        private var ProvidedPanel: some View {
            view.provide {
                HapticsLayer.recording(into: impacts)
                parking
            }
        }

        private func Identified(_ identity: Int) -> some View {
            ProvidedPanel.id(identity)
        }

        private func drainMainQueue() async {
            await withCheckedContinuation { continuation in
                DispatchQueue.main.async { continuation.resume() }
            }
        }

        private func host(_ view: some View) -> NSWindow {
            host(NSHostingView(rootView: view))
        }

        private func host(_ hosting: NSView) -> NSWindow {
            _ = NSApplication.shared
            let window = NSWindow(
                contentRect: NSRect(x: 0, y: 0, width: 200, height: 100), styleMask: [.borderless], backing: .buffered,
                defer: false
            )
            window.contentView = hosting
            hosting.layoutSubtreeIfNeeded()
            return window
        }

        private func layout(_ window: NSWindow, until condition: () -> Bool = { true }) async {
            repeat {
                guard !Task.isCancelled else { return }
                await drainMainQueue()
                window.contentView?.layoutSubtreeIfNeeded()
            } while !condition()
        }
    }
#endif
