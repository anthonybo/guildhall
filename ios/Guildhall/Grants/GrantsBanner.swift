import SwiftUI

/// The top of the home screen while any computer has a control request waiting: one line
/// per request, each opening Control requests on that computer. Deliberately loud — the
/// owner's words were "there should be a CLEAR notification in there that I can click".
struct GrantsBanner: View {
	@Environment(GrantsWatcher.self) private var watcher
	@Environment(AppRouter.self) private var router

	var body: some View {
		let banner = watcher.banner
		if !banner.shown.isEmpty {
			VStack(alignment: .leading, spacing: 0) {
				ForEach(banner.shown) { line in
					Button { router.show(GrantsWatcher.route(for: line)) } label: {
						row(GrantsWatcher.words(for: line), icon: "lock.open.trianglebadge.exclamationmark")
					}
					.accessibilityIdentifier("grants-banner-line")
				}
				if banner.more > 0 {
					Button { router.show(.allGrants) } label: {
						row("and \(banner.more) more", icon: "ellipsis.circle")
					}
					.accessibilityIdentifier("grants-banner-more")
				}
			}
			.buttonStyle(.plain)
			.foregroundStyle(.white)
			.background(.red, in: RoundedRectangle(cornerRadius: 12))
			.padding(.horizontal)
			.padding(.vertical, 6)
		}
	}

	private func row(_ text: String, icon: String) -> some View {
		HStack(spacing: 10) {
			Image(systemName: icon).font(.title3)
			Text(text).font(.subheadline.weight(.semibold)).multilineTextAlignment(.leading)
			Spacer(minLength: 0)
			Image(systemName: "chevron.right").font(.footnote.weight(.bold))
		}
		.padding(.horizontal, 14)
		.padding(.vertical, 10)
		.contentShape(Rectangle())
	}
}

/// A count in a red circle, over a toolbar icon or beside a row: how many requests wait.
struct GrantsCount: View {
	let count: Int

	var body: some View {
		if count > 0 {
			Text("\(count)")
				.font(.caption2.weight(.bold).monospacedDigit())
				.foregroundStyle(.white)
				.padding(.horizontal, 5)
				.frame(minWidth: 18, minHeight: 18)
				.background(.red, in: Capsule())
				.accessibilityIdentifier("grants-count")
		}
	}
}

/// Keeps the watcher reading exactly while the home screen is on top and the app is in
/// front, on the computers Settings can currently ask.
///
/// The computers are taken only while the home screen is on top, never under a form, for
/// the reason `SessionFeedDriver` gives: a half-typed control password sent to a computer
/// is a wrong try.
struct GrantsWatchDriver: ViewModifier {
	@Environment(GrantsWatcher.self) private var watcher
	@Environment(SettingsStore.self) private var settings
	@Environment(AppRouter.self) private var router
	@Environment(\.scenePhase) private var phase

	func body(content: Content) -> some View {
		content
			.task {
				watcher.setActive(phase == .active)
				apply()
			}
			.onChange(of: router.path) { apply() }
			// Switching computer or adding one from the home screen's menu.
			.onChange(of: settings.currentID) { apply() }
			.onChange(of: settings.computers) { apply() }
			// `.inactive` too (Control Center, the app switcher): nobody is looking.
			.onChange(of: phase) { _, phase in watcher.setActive(phase == .active) }
			.onChange(of: watcher.count, initial: true) { Task { await watcher.publishBadge() } }
	}

	private func apply() {
		let home = router.path.isEmpty
		if home { watcher.watch(settings.grantConnections) }
		watcher.setVisible(home)
	}
}
