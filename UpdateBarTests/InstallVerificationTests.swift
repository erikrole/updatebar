import XCTest
@testable import UpdateBar

final class InstallVerificationTests: XCTestCase {
    private func app(_ version: String?, build: String? = nil, id: String = "test.App") -> InstalledApp {
        InstalledApp(bundleIdentifier: id, name: "Example", url: URL(filePath: "/tmp/Example.app"),
                     shortVersion: version, buildVersion: build, sparkleFeedURL: nil, hasAppStoreReceipt: false)
    }

    private func row(_ version: String = "1.5", build: String? = nil, action: UpdateAction? = nil) -> AppUpdate {
        let update = AvailableUpdate(
            bundleIdentifier: "test.App", source: build == nil ? .homebrew : .sparkle,
            version: version, comparableVersion: build ?? version, releaseDate: nil, releaseNotes: nil,
            releaseNotesURL: nil, downloadURL: nil,
            action: action ?? (build == nil ? .archiveInstall(URL(filePath: "/tmp/Example.zip")) : .sparkleInstall)
        )
        return AppUpdate(app: app("1.0", build: "100"), update: update, alsoReportedBy: [])
    }

    func testArchiveMustContainTheApprovedReleaseBeforeReplacement() {
        let approved = row().update
        for offered in [nil, app(nil), app("1.5", id: "test.Other"), app("1.4"), app("1.5b1"), app("1.6")] {
            XCTAssertFalse(DMGInstaller.isApproved(offered, by: approved))
        }
        XCTAssertTrue(DMGInstaller.isApproved(app("1.5.0"), by: approved))
    }

    func testReadbackMustConfirmTheRightAppAndVersion() {
        let target = row()
        for installed in [nil, app(nil), app("1.5", id: "test.Other"), target.app, app("1.4")] {
            for unattended in [true, false] {
                XCTAssertNotNil(InstallVerification.failure(for: target, installed: installed, unattended: unattended))
            }
        }
        XCTAssertNil(InstallVerification.failure(for: target, installed: app("1.5.0"), unattended: true))
        XCTAssertNotNil(InstallVerification.failure(for: target, installed: app("1.6"), unattended: true))
        XCTAssertNil(InstallVerification.failure(for: target, installed: app("1.6"), unattended: false))
        XCTAssertNil(InstallVerification.failure(for: row("26.228.1122.0003"),
                                                installed: app("26.228.1122", build: "26228.1122.0003"), unattended: true))
    }

    func testPackageHandoffDoesNotRequireAnInstalledBundle() {
        let package = row(action: .pkgInstall(URL(filePath: "/tmp/Example.pkg")))
        XCTAssertNil(InstallVerification.failure(for: package, installed: nil, unattended: false))
    }

    func testSparkleOfferCannotSwapTheBuildVersionOrChannel() {
        let approved = row(build: "150").update
        func matches(_ build: String, _ version: String, _ channel: String? = nil) -> Bool {
            InstallVerification.matchesSparkleOffer(build: build, version: version, channel: channel, approved: approved)
        }
        XCTAssertTrue(matches("150", "1.5"))
        XCTAssertTrue(matches("150", "1.5", "stable"))
        XCTAssertFalse(matches("151", "150"))
        XCTAssertFalse(matches("150", "2.0"))
        XCTAssertFalse(matches("150", "1.5", "beta"))
    }

    func testSparkleReadbackChecksBothPartsOfTheReleaseWhenAvailable() {
        let target = row(build: "150")
        for installed in [app("1.5"), app("1.5", build: "149"), app("1.4", build: "150"), app("1.5", build: "151")] {
            XCTAssertNotNil(InstallVerification.failure(for: target, installed: installed, unattended: true))
        }
        let installed = app("1.5", build: "150")
        XCTAssertNil(InstallVerification.failure(for: target, installed: installed, unattended: true))
        XCTAssertNil(InstallVerification.failure(for: target, installed: app("1.5", build: "151"), unattended: false))
        XCTAssertNil(InstallVerification.failure(for: row("150", build: "150"), installed: installed, unattended: true))
        XCTAssertNotNil(InstallVerification.failure(for: row("150", build: "150"),
                                                   installed: app("150", build: "149"), unattended: true))
    }

    @MainActor
    func testBrewIndexChangingDuringFetchStopsTheUpgrade() async {
        for offeredAfterFetch in ["1.5,205", "1.6", nil] {
            var fetched = false
            let outcome = await BrewAppInstaller.fetchApproved(
                "1.5", offered: { fetched ? offeredAfterFetch : "1.5,204" },
                updateIndex: { XCTFail("Already current"); return .success },
                fetch: { fetched = true; return .success }
            )
            guard case let .failure(reason) = outcome else { return XCTFail("Expected a version mismatch") }
            XCTAssertEqual(reason, InstallOptions.versionChanged)
        }
    }
}
