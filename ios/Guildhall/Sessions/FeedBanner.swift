import SwiftUI

/// The strip above the list when its data is not live, with the way to fix it.
struct FeedBanner: View {
	struct Content: Equatable {
		enum Tone { case problem, warning, info }
		let tone: Tone
		let text: String
		let detail: String?
		/// Only for what Settings can fix: a passcode, a lockout, the address.
		let offersSettings: Bool
		let offersRetry: Bool
		/// Whether to say how old the data on screen is.
		let showsAge: Bool

		/// Nil when there is nothing to say (live, or nothing to connect to yet,
		/// which the empty state covers).
		init?(_ status: FeedStatus, lastError: String?) {
			switch status {
			case .live, .notConfigured, .connecting, .paused:
				return nil
			case .polling:
				(tone, text, detail) = (.info, "Live updates are not getting through; refreshing every few seconds instead.", nil)
				(offersSettings, offersRetry, showsAge) = (false, false, false)
			case .offline:
				(tone, text, detail) = (.warning, "Can’t reach the Mac. Retrying.", lastError)
				(offersSettings, offersRetry, showsAge) = (false, true, true)
			case .stopped(let error):
				let signIn: Bool
				switch error {
				case .wrongPasscode, .passcodeLocked, .signedOut, .notConfigured, .blockedByTransportSecurity: signIn = true
				default: signIn = false
				}
				(tone, text, detail) = (.problem, error.message, nil)
				(offersSettings, offersRetry, showsAge) = (signIn, true, true)
			}
		}
	}

	let content: Content
	let receivedAt: Date?
	@Environment(SessionStore.self) private var store
	@Environment(AppRouter.self) private var router

	var body: some View {
		VStack(alignment: .leading, spacing: 6) {
			Label {
				Text(content.text).font(.subheadline.weight(.semibold))
			} icon: {
				Image(systemName: symbol).foregroundStyle(color)
			}
			if let detail = content.detail {
				Text(detail).font(.footnote).foregroundStyle(.secondary)
			}
			if content.showsAge, let receivedAt {
				Text("Showing the list from \(receivedAt, style: .relative) ago.")
					.font(.footnote)
					.foregroundStyle(.secondary)
			}
			HStack {
				if content.offersSettings {
					// Bordered like Retry: prominent would put white text on the gold tint,
					// which in dark mode is about 1.4:1.
					Button("Open Settings") { router.show(.settings) }
						.buttonStyle(.bordered)
						.accessibilityIdentifier("banner-settings")
				}
				if content.offersRetry {
					Button("Retry") { store.reconnect() }
						.buttonStyle(.bordered)
				}
			}
			.controlSize(.small)
		}
		.frame(maxWidth: .infinity, alignment: .leading)
		.padding(12)
		.background(color.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
		.padding(.horizontal)
		.padding(.vertical, 6)
		.background(.bar)
		.accessibilityElement(children: .contain)
		.accessibilityIdentifier("feed-banner")
	}

	private var color: Color {
		switch content.tone {
		case .problem: .red
		case .warning: .orange
		case .info: .blue
		}
	}

	private var symbol: String {
		switch content.tone {
		case .problem: "exclamationmark.triangle.fill"
		case .warning: "wifi.exclamationmark"
		case .info: "arrow.triangle.2.circlepath"
		}
	}
}
