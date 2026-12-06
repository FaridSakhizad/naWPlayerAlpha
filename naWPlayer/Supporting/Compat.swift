import SwiftUI

// MARK: - iOS version seams
//
// The app targets iOS 16 today, but the audience includes iPhone 7 (max iOS 15.8).
// Every iOS 16+ SwiftUI API goes through a wrapper in this file, so a later
// backport to iOS 15 only needs changes here (`if #available(iOS 16, *)` + fallback).
//
// Rules for new code:
//   • Use these wrappers instead of the underlying APIs.
//   • Don't use iOS 17+ APIs (@Observable/Observation, SwiftData, two-parameter
//     onChange, ContentUnavailableView, scrollPosition, TipKit, …).
//   • Check backport cost now and then: set the deployment target to 15.0, build,
//     count the errors, revert.

/// `NavigationStack` (iOS 16). iOS 15 fallback: `NavigationView` + `.navigationViewStyle(.stack)`.
struct AppNavigation<Content: View>: View {
    private let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    var body: some View {
        NavigationStack {
            content
        }
    }
}

/// `LabeledContent` (iOS 16). iOS 15 fallback: `HStack { Text(title); Spacer(); Text(value).foregroundStyle(.secondary) }`.
struct LabeledRow: View {
    private let title: LocalizedStringKey
    private let value: String

    init(_ title: LocalizedStringKey, value: String) {
        self.title = title
        self.value = value
    }

    var body: some View {
        LabeledContent(title, value: value)
    }
}

extension View {
    /// Half-height sheet: `presentationDetents([.medium])` (iOS 16).
    /// iOS 15 fallback: full sheet, or UIKit `sheetPresentationController` with `.medium()`.
    func compactSheet() -> some View {
        presentationDetents([.medium])
    }

    /// `navigationDestination(isPresented:)` (iOS 16).
    /// iOS 15 fallback: a hidden `NavigationLink(isActive:)` in the background.
    func appNavigationDestination<Destination: View>(
        isPresented: Binding<Bool>,
        @ViewBuilder destination: @escaping () -> Destination
    ) -> some View {
        navigationDestination(isPresented: isPresented, destination: destination)
    }
}
