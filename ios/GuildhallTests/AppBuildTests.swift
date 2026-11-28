import Foundation
import Testing

@testable import Guildhall

/// The version Settings shows for the app, beside the one the server reports.
struct AppBuildTests {
	@Test func readsLikeTheServersVersion() {
		#expect(AppBuild.describe(["CFBundleShortVersionString": "0.16.0", "GuildhallCommit": "9ea0377"]) == "0.16.0 · 9ea0377")
		#expect(AppBuild.describe(["CFBundleShortVersionString": "0.16.0", "GuildhallCommit": ""]) == "0.16.0", "outside a checkout")
		#expect(AppBuild.describe([:]) == "0.0.0")
	}

	@Test func differentCommitsOfOneReleaseAreTheSameVersion() {
		#expect(AppBuild.number("0.16.0 · 9ea0377") == AppBuild.number("0.16.0 · ecd6b73"))
		#expect(AppBuild.number("0.16.0") == AppBuild.number("0.16.0 · ecd6b73"))
		#expect(AppBuild.number("0.15.0 · c6ab0e1") != AppBuild.number("0.16.0 · 9ea0377"))
	}

	/// The build phase in project.yml really ran: the hosted app's own Info.plist carries
	/// package.json's version and a commit, not the 0.0.0 an unstamped build shows.
	@Test func theBuiltAppIsStamped() {
		let info = Bundle.main.infoDictionary ?? [:]
		let version = info["CFBundleShortVersionString"] as? String ?? ""
		#expect(version != "0.0.0" && version.wholeMatch(of: /\d+\.\d+\.\d+/) != nil, "got \(version)")
		#expect((info["GuildhallCommit"] as? String)?.count == 7)
	}
}
