import SwiftUI

/// The home screen as an office (`OfficePlan`): workers at their desks under the windows,
/// the finished and idle in the break room, and anyone who needs you queued at your desk
/// with their question in a bubble. The same sessions as the list, with the same banner and
/// pull to refresh; a tap on anyone opens their session the way a row does. The empty and
/// first-connection states are the list's own (`HomeView` shows the list until there is
/// somebody to seat).
struct OfficeView: View {
	@Environment(SessionStore.self) private var store
	@Environment(AppRouter.self) private var router
	@Environment(\.scenePhase) private var scenePhase
	/// Whether this screen is the one on top: a pushed terminal keeps it in the tree, and
	/// its workers would go on typing behind it.
	@State private var onScreen = false

	var body: some View {
		GeometryReader { geometry in
			let scale = OfficeRoom.scale(width: geometry.size.width)
			// The ages in each person's spoken sentence tick on their own clock, as the list's do.
			TimelineView(.periodic(from: .now, by: 15)) { context in
				ScrollView {
					VStack(spacing: 12) {
						if let link = router.rejectedLink {
							Label("That link could not be opened: \(link.absoluteString)", systemImage: "link.badge.plus")
								.font(.subheadline)
								.foregroundStyle(.secondary)
								.padding(14)
								.frame(maxWidth: .infinity, alignment: .leading)
								.background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
						}
						OfficeRoom(sessions: store.sessions, width: OfficeRoom.pixels(width: geometry.size.width, scale: scale), scale: scale,
						           receivedAt: store.receivedAt, now: context.date, active: onScreen && scenePhase == .active)
					}
					.padding(.horizontal, 8)
					.padding(.top, 4)
					.padding(.bottom, 24)
					.frame(maxWidth: .infinity)
				}
				.refreshable { await store.refresh() }
			}
		}
		.background(Color(.systemGroupedBackground))
		.safeAreaInset(edge: .top, spacing: 0) {
			if let banner = FeedBanner.Content(store.status, lastError: store.lastError) {
				FeedBanner(content: banner, receivedAt: store.receivedAt)
			}
		}
		.onAppear { onScreen = true }
		.onDisappear { onScreen = false }
	}
}

/// The room: its painted picture, the workers typing over it, the names and bubbles, and a
/// tap target per person. Apart from `OfficeView` so a snapshot can draw it from made-up
/// sessions.
struct OfficeRoom: View {
	let sessions: [Session]
	/// Sprite pixels across.
	let width: Int
	/// Points per sprite pixel.
	let scale: Int
	let receivedAt: Date?
	let now: Date
	/// Whether things may move: on screen, app in front.
	var active = true

	/// Two points a pixel on every iPhone held upright (a 393-point phone is 188 pixels
	/// across, room for five desks); three on its side or on an iPad, where two would leave
	/// the people tiny in a huge room.
	static func scale(width: CGFloat) -> Int { width >= 560 ? 3 : 2 }

	/// The room's width in pixels: the screen less an 8-point margin each side.
	static func pixels(width: CGFloat, scale: Int) -> Int { max(120, Int((width - 16) / CGFloat(scale))) }

	var body: some View {
		let plan = OfficePlan(width: width, sessions: sessions)
		let byID = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
		let colors = OfficeOrder.colors(sessions)
		let s = CGFloat(scale)
		ZStack(alignment: .topLeading) {
			if let image = OfficePaint.image(plan, sessions) {
				Image(decorative: image, scale: 1)
					.resizable()
					.interpolation(.none)
					.frame(width: CGFloat(plan.width) * s, height: CGFloat(plan.height) * s)
			}
			ForEach(plan.people.filter { $0.pose == .seated }, id: \.id) { person in
				if let session = byID[person.id] {
					OfficeWorker(session: session, x: person.x, y: person.y, scale: scale, active: active)
				}
			}
			ForEach(Array(plan.labels.enumerated()), id: \.offset) { _, label in
				OfficeLabel(label: label, session: label.id.flatMap { byID[$0] },
				            color: label.id.flatMap { byID[$0] }.flatMap { colors[OfficeOrder.project($0)] }, scale: scale)
			}
			ForEach(plan.hits, id: \.id) { hit in
				if let session = byID[hit.id] { target(hit, session) }
			}
			OfficeLounge(plan: plan, sessions: plan.loungers.compactMap { byID[$0] }, colors: colors, scale: scale, active: active) { hit, session in
				target(hit, session)
			}
		}
		.frame(width: CGFloat(plan.width) * s, height: CGFloat(plan.height) * s, alignment: .topLeading)
		.clipShape(RoundedRectangle(cornerRadius: Theme.cardRadius, style: .continuous))
	}

	@ViewBuilder private func target(_ hit: OfficePlan.Hit, _ session: Session) -> some View {
		let s = CGFloat(scale)
		let group = SessionGroup(session.state)
		let age = Age.seconds(stale: session.stale, receivedAt: receivedAt, now: now)
		// The list's own sentence for this session, so VoiceOver says the same in either view.
		let spoken = SessionRow(session: session, age: age, size: SessionRowSize(group)).spoken(StateStyle(session.state))
		let area = Rectangle().fill(.clear).contentShape(Rectangle())
			.frame(width: CGFloat(hit.w) * s, height: CGFloat(hit.h) * s)
			.accessibilityElement(children: .ignore)
			.accessibilityLabel(spoken)
			.accessibilityIdentifier("office-desk")
		Group {
			if let id = SessionID(session.id) {
				NavigationLink(value: Route.session(id)) { area }
					.buttonStyle(OfficeDeskPressStyle())
			} else {
				// Not routable (see the list): in the room, so it is complete, but not openable.
				area
			}
		}
		.offset(x: CGFloat(hit.x) * s, y: CGFloat(hit.y) * s)
	}
}

/// The break room's people, where `OfficeLife` says they are: one clock for the whole
/// room, the one every sprite shares, and only while the room can be seen. Held still it
/// shows the moment it stopped, so nobody jumps when it starts again.
private struct OfficeLounge<Target: View>: View {
	let plan: OfficePlan
	let sessions: [Session]
	let colors: [String: OfficeArt.RGB]
	let scale: Int
	let active: Bool
	@ViewBuilder let target: (OfficePlan.Hit, Session) -> Target
	@Environment(\.accessibilityReduceMotion) private var reduceMotion

	var body: some View {
		let cast = OfficeLife.cast(sessions)
		let byID = Dictionary(sessions.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
		if active && !reduceMotion {
			TimelineView(CharacterLook.clock(every: CharacterLook.frameSeconds)) { context in
				room(cast, byID, at: context.date.timeIntervalSinceReferenceDate)
			}
		} else {
			room(cast, byID, at: 0)
		}
	}

	/// One ZStack from the room's top-left corner, every piece offset from it. Returned as
	/// loose views, SwiftUI stacked them in an implicit VStack: each sprite, name and "z"
	/// was pushed below the last, the walkers fell off the bottom of the room, and a room of
	/// one worker and eight parked showed two people (reported, then reproduced in
	/// `OfficeSnapshotTests.mostlyParkedOffice`).
	private func room(_ cast: [(id: String, role: OfficeLife.Role)], _ byID: [String: Session], at t: TimeInterval) -> some View {
		ZStack(alignment: .topLeading) { pieces(cast, byID, at: t) }
			.frame(width: CGFloat(plan.width * scale), height: CGFloat(plan.height * scale), alignment: .topLeading)
	}

	@ViewBuilder private func pieces(_ cast: [(id: String, role: OfficeLife.Role)], _ byID: [String: Session], at t: TimeInterval) -> some View {
		let s = CGFloat(scale)
		let r = plan.lounge
		if cast.contains(where: { $0.role == .pingPong(side: 0) }) {
			let ball = OfficeLife.ball(r, at: t)
			Rectangle().fill(.white)
				.frame(width: 2 * s, height: 2 * s)
				.offset(x: CGFloat(ball.x) * s, y: CGFloat(ball.y) * s)
				.accessibilityHidden(true)
		}
		ForEach(cast, id: \.id) { member in
			if let session = byID[member.id] {
				let f = OfficeLife.frame(member.role, id: member.id, room: r, at: t)
				person(session, f)
				// The sprite's own width: a chatting pair stands 18 pixels apart.
				target(OfficePlan.Hit(id: member.id, x: f.x, y: f.y, w: 16, h: 40), session)
			}
		}
	}

	@ViewBuilder private func person(_ session: Session, _ f: OfficeLife.Frame) -> some View {
		let s = CGFloat(scale)
		let top = CharacterSprite.cropTop(f.pose)
		ZStack(alignment: .topLeading) {
			PixelImage(image: CharacterImages.image(Self.look(session, f), step: f.step, rows: CharacterSprite.frameHeight - top),
			           x: f.x, y: f.y + top, scale: scale)
			if session.unread == true {
				PixelImage(image: OfficeImages.image("note") { OfficeArt.note() }, x: f.x + 13, y: f.y - 2, scale: scale)
			}
			switch f.mark {
			case .talking:
				Text("…").font(.system(size: 10 * s / 2, weight: .black)).foregroundStyle(Color(OfficeArt.ink))
					.padding(.horizontal, 3).background(.white, in: Capsule())
					.offset(x: CGFloat(f.x + 8) * s, y: CGFloat(f.y - 4) * s)
			case .asleep:
				Text("z").font(.system(size: 9 * s / 2, weight: .heavy)).foregroundStyle(.white.opacity(0.85))
					.offset(x: CGFloat(f.x + 14) * s, y: CGFloat(f.y + 2) * s)
			case nil:
				EmptyView()
			}
			Text(session.displayName)
				.font(.system(size: 8 * s / 2, weight: .bold))
				.foregroundStyle(Color(OfficeArt.ink))
				.lineLimit(1).minimumScaleFactor(0.75).truncationMode(.middle)
				.padding(.horizontal, 2)
				.background(Color(colors[OfficeOrder.project(session)] ?? OfficeArt.roofs[0]), in: RoundedRectangle(cornerRadius: 2))
				.frame(width: 30 * s)
				.offset(x: CGFloat(f.x - 7) * s, y: CGFloat(f.y + 31) * s)
		}
		.accessibilityHidden(true)
		.allowsHitTesting(false)
	}

	/// The session's character, turned and posed as the moment says.
	private static func look(_ session: Session, _ f: OfficeLife.Frame) -> CharacterLook {
		var look = CharacterLook(session)
		look.facing = f.facing
		look.pose = f.pose
		return look
	}
}

/// Someone at their desk, back to you, facing the screen, on the one clock every sprite
/// shares, and only while it can be seen.
private struct OfficeWorker: View {
	let session: Session
	let x: Int
	let y: Int
	let scale: Int
	let active: Bool
	@Environment(\.accessibilityReduceMotion) private var reduceMotion

	var body: some View {
		let look = DeskLook(session).worker
		let top = CharacterSprite.cropTop(look.pose)
		let rows = CharacterSprite.frameHeight - top
		Group {
			if look.animated && active && !reduceMotion {
				TimelineView(CharacterLook.clock(every: CharacterLook.frameSeconds)) { context in
					PixelImage(image: CharacterImages.image(look, step: look.step(at: context.date, id: session.id), rows: rows),
					           x: x, y: y + top, scale: scale)
				}
			} else {
				PixelImage(image: CharacterImages.image(look, step: look.animated ? 0 : look.restingStep, rows: rows),
				           x: x, y: y + top, scale: scale)
			}
		}
		.accessibilityHidden(true)
		.allowsHitTesting(false)
	}
}

/// A name, a line of what someone is doing, a question in a bubble, or a sign on the wall.
private struct OfficeLabel: View {
	let label: OfficePlan.Label
	let session: Session?
	let color: OfficeArt.RGB?
	let scale: Int

	var body: some View {
		let s = CGFloat(scale)
		let idle = session.map { SessionGroup($0.state) == .idle } ?? false
		content(idle: idle)
			.frame(width: CGFloat(label.w) * s, alignment: .center)
			.offset(x: CGFloat(label.x) * s, y: CGFloat(label.y) * s)
			.accessibilityHidden(true)
			.allowsHitTesting(false)
	}

	@ViewBuilder private func content(idle: Bool) -> some View {
		let k = CGFloat(scale) / 2
		switch label.kind {
		case .plate:
			// Dark ink on the project's color, as the browser's plates are (`OfficeArtTests`
			// checks every color holds 4.5:1).
			Text(label.text)
				.font(.system(size: 9 * k, weight: .bold))
				.foregroundStyle(Color(OfficeArt.ink))
				.lineLimit(1).minimumScaleFactor(0.75).truncationMode(.middle)
				.padding(.horizontal, 3 * k).padding(.vertical, 1)
				.background(Color(color ?? OfficeArt.roofs[0]), in: RoundedRectangle(cornerRadius: 2))
				.opacity(idle ? 0.6 : 1)
		case .caption:
			Text(label.text)
				.font(.system(size: 8.5 * k, weight: .medium))
				.foregroundStyle(.white.opacity(0.85))
				.lineLimit(label.lines).multilineTextAlignment(.center).minimumScaleFactor(0.85)
				.shadow(color: .black.opacity(0.9), radius: 0, x: 0, y: 1)
		case .speech:
			Text(label.text)
				.font(.system(size: 9.5 * k, weight: .semibold))
				.foregroundStyle(Color(OfficeArt.ink))
				.lineLimit(label.lines).multilineTextAlignment(.center).minimumScaleFactor(0.8)
				.padding(.horizontal, 5 * k).padding(.vertical, 3 * k)
				.background(.white, in: RoundedRectangle(cornerRadius: 6))
				.overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.you, lineWidth: 1.5))
		case .sign:
			Text(label.text)
				.font(.system(size: 8 * k, weight: .heavy)).tracking(0.6)
				.foregroundStyle(Color(OfficeArt.gold))
		}
	}
}
