//
//  ShimmerThinkingText.swift
//  AssistantUI
//
//  FlowDown-style thinking status label:
//  - Subdued secondary opacity at rest, smooth breathing shimmer while active
//  - Enforces a 1-second minimum display hold between rapid live status updates
//    so fast tool/thought changes never flicker, and honors Reduce Motion / scenePhase.
//

import SwiftUI

public struct ShimmerThinkingText: View {
    public let text: String
    public let isActive: Bool
    public let font: Font

    /// Non-observable holder for scheduling metadata so mutating task handles or
    /// transition timestamps never invalidates the SwiftUI `body`.
    @MainActor
    private final class TransitionState {
        var lastTransitionAt: Date = .distantPast
        var pendingTask: Task<Void, Never>?

        func cancel() {
            pendingTask?.cancel()
            pendingTask = nil
        }
    }

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var displayedText: String
    @State private var transitionState = TransitionState()
    @State private var breathing = false

    private static let minimumHoldInterval: TimeInterval = 1.0

    public init(
        _ text: String,
        isActive: Bool = true,
        font: Font = .subheadline.weight(.medium)
    ) {
        self.text = text
        self.isActive = isActive
        self.font = font
        _displayedText = State(initialValue: text)
    }

    private var shouldAnimate: Bool {
        isActive && !reduceMotion && scenePhase == .active
    }

    public var body: some View {
        Text(displayedText)
            .font(font)
            .foregroundStyle(.secondary)
            .opacity(shouldAnimate ? (breathing ? 0.48 : 0.96) : (isActive ? 0.85 : 0.72))
            .fixedSize(horizontal: false, vertical: true)
            .onAppear { syncAnimation() }
            .onChange(of: text) { _, next in
                scheduleTextTransition(to: next)
            }
            .onChange(of: isActive) { _, active in
                if !active {
                    transitionState.cancel()
                    displayedText = text
                }
                syncAnimation()
            }
            .onChange(of: scenePhase) { _, _ in
                syncAnimation()
            }
            .onChange(of: reduceMotion) { _, _ in
                syncAnimation()
            }
            .onDisappear {
                transitionState.cancel()
                breathing = false
            }
    }

    private func syncAnimation() {
        if shouldAnimate {
            guard !breathing else { return }
            withAnimation(.easeInOut(duration: 1.05).repeatForever(autoreverses: true)) {
                breathing = true
            }
        } else if breathing {
            withAnimation(.default) {
                breathing = false
            }
        }
    }

    private func scheduleTextTransition(to next: String) {
        guard next != displayedText else { return }
        transitionState.cancel()

        if !isActive {
            displayedText = next
            transitionState.lastTransitionAt = Date()
            return
        }

        let elapsed = Date().timeIntervalSince(transitionState.lastTransitionAt)
        if elapsed >= Self.minimumHoldInterval {
            displayedText = next
            transitionState.lastTransitionAt = Date()
            return
        }

        let delay = Self.minimumHoldInterval - elapsed
        let state = transitionState
        state.pendingTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled else { return }
            displayedText = next
            state.lastTransitionAt = Date()
            state.pendingTask = nil
        }
    }
}
