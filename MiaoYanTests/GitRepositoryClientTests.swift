import Foundation
import XCTest
import CLibGit2

@testable import MiaoYan

final class GitRepositoryClientTests: XCTestCase {
    private var temporaryDirectory: URL!

    override func setUpWithError() throws {
        temporaryDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("MiaoYanGitRepositoryClientTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: temporaryDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: temporaryDirectory)
    }

    func testCommitFetchMergePushAndConflictWithoutOverwritingWorktree() async throws {
        git_libgit2_init()
        defer { git_libgit2_shutdown() }

        let remoteURL = temporaryDirectory.appendingPathComponent("remote.git", isDirectory: true)
        var bareRepository: OpaquePointer?
        XCTAssertEqual(git_repository_init(&bareRepository, remoteURL.path, 1), 0)
        git_repository_free(bareRepository)

        let firstURL = temporaryDirectory.appendingPathComponent("first", isDirectory: true)
        try FileManager.default.createDirectory(at: firstURL, withIntermediateDirectories: true)
        let firstClient = GitRepositoryClient(allowFileRemotesForTesting: true)
        let authentication = GitHTTPAuthentication(username: "", token: "")
        try await firstClient.prepareRepository(at: firstURL, remoteURL: remoteURL)
        try "initial\n".write(to: firstURL.appendingPathComponent("note.md"), atomically: true, encoding: .utf8)
        try await firstClient.stage(relativePaths: ["note.md"], in: firstURL)
        let initialCommitted = try await firstClient.commitIndex(
            in: firstURL,
            message: "Initial",
            authorName: "MiaoYan Tests",
            authorEmail: "tests@localhost"
        )
        XCTAssertTrue(initialCommitted)
        try await firstClient.pushMain(in: firstURL, configuredRemoteURL: remoteURL, authentication: authentication)

        // An empty local library adopts an existing origin/main without
        // creating an unrelated empty root commit.
        let emptyURL = temporaryDirectory.appendingPathComponent("empty-adopter", isDirectory: true)
        try FileManager.default.createDirectory(at: emptyURL, withIntermediateDirectories: true)
        let emptyClient = GitRepositoryClient(allowFileRemotesForTesting: true)
        try await emptyClient.prepareRepository(at: emptyURL, remoteURL: remoteURL)
        let emptyCommit = try await commit(emptyClient, at: emptyURL, message: "Must stay unborn")
        XCTAssertFalse(emptyCommit)
        try await emptyClient.fetchOrigin(in: emptyURL, configuredRemoteURL: remoteURL, authentication: authentication)
        let emptyIncoming = try await emptyClient.incomingChangesFromOriginMain(in: emptyURL)
        let adopted = try await emptyClient.integrateOriginMain(
            in: emptyURL,
            expectedRemoteRevision: emptyIncoming.remoteRevision,
            authorName: "MiaoYan Tests",
            authorEmail: "tests@localhost"
        )
        XCTAssertEqual(adopted, .fastForward)
        XCTAssertEqual(try String(contentsOf: emptyURL.appendingPathComponent("note.md")), "initial\n")

        let secondURL = temporaryDirectory.appendingPathComponent("second", isDirectory: true)
        let secondClient = GitRepositoryClient(allowFileRemotesForTesting: true)
        try await secondClient.clone(
            remoteURL: remoteURL,
            to: secondURL,
            authentication: authentication
        )

        // A remote-only commit fast-forwards the first worktree.
        try "remote update\n".write(to: secondURL.appendingPathComponent("note.md"), atomically: true, encoding: .utf8)
        let attachmentDirectory = secondURL.appendingPathComponent("i", isDirectory: true)
        try FileManager.default.createDirectory(at: attachmentDirectory, withIntermediateDirectories: true)
        try Data(repeating: 7, count: 11).write(to: attachmentDirectory.appendingPathComponent("payload.bin"))
        try await secondClient.stage(relativePaths: ["note.md", "i/payload.bin"], in: secondURL)
        let remoteUpdateCommitted = try await commit(secondClient, at: secondURL, message: "Remote update")
        XCTAssertTrue(remoteUpdateCommitted)
        try await secondClient.pushMain(in: secondURL, configuredRemoteURL: remoteURL, authentication: authentication)
        try await firstClient.fetchOrigin(in: firstURL, configuredRemoteURL: remoteURL, authentication: authentication)
        let incoming = try await firstClient.incomingChangesFromOriginMain(in: firstURL)
        XCTAssertEqual(incoming.changes.first(where: { $0.path == "i/payload.bin" })?.byteCount, 11)
        let fastForward = try await firstClient.integrateOriginMain(
            in: firstURL,
            expectedRemoteRevision: incoming.remoteRevision,
            authorName: "MiaoYan Tests",
            authorEmail: "tests@localhost"
        )
        XCTAssertEqual(fastForward, .fastForward)
        XCTAssertEqual(try String(contentsOf: firstURL.appendingPathComponent("note.md")), "remote update\n")

        // Different files on both sides produce a normal two-parent merge.
        try "local\n".write(to: firstURL.appendingPathComponent("local.md"), atomically: true, encoding: .utf8)
        try await firstClient.stage(relativePaths: ["local.md"], in: firstURL)
        let localFileCommitted = try await commit(firstClient, at: firstURL, message: "Local file")
        XCTAssertTrue(localFileCommitted)
        try "remote\n".write(to: secondURL.appendingPathComponent("remote.md"), atomically: true, encoding: .utf8)
        try await secondClient.stage(relativePaths: ["remote.md"], in: secondURL)
        let remoteFileCommitted = try await commit(secondClient, at: secondURL, message: "Remote file")
        XCTAssertTrue(remoteFileCommitted)
        try await secondClient.pushMain(in: secondURL, configuredRemoteURL: remoteURL, authentication: authentication)
        try await firstClient.fetchOrigin(in: firstURL, configuredRemoteURL: remoteURL, authentication: authentication)
        let revisionBeforeMerge = try await firstClient.headRevision(in: firstURL)
        let mergeIncoming = try await firstClient.incomingChangesFromOriginMain(in: firstURL)
        let merge = try await firstClient.integrateOriginMain(
            in: firstURL,
            expectedRemoteRevision: mergeIncoming.remoteRevision,
            authorName: "MiaoYan Tests",
            authorEmail: "tests@localhost"
        )
        XCTAssertEqual(merge, .mergeCommit)
        XCTAssertTrue(FileManager.default.fileExists(atPath: firstURL.appendingPathComponent("local.md").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: firstURL.appendingPathComponent("remote.md").path))
        let appliedMergeChanges = try await firstClient.changesAppliedSince(revisionBeforeMerge, in: firstURL)
        XCTAssertEqual(appliedMergeChanges.map(\.path), ["remote.md"])
        try await firstClient.pushMain(in: firstURL, configuredRemoteURL: remoteURL, authentication: authentication)

        // Bring the second worktree forward, then edit the same note on both
        // sides. Conflict analysis must leave first/note.md untouched.
        try await secondClient.fetchOrigin(in: secondURL, configuredRemoteURL: remoteURL, authentication: authentication)
        let secondIncoming = try await secondClient.incomingChangesFromOriginMain(in: secondURL)
        _ = try await secondClient.integrateOriginMain(
            in: secondURL,
            expectedRemoteRevision: secondIncoming.remoteRevision,
            authorName: "MiaoYan Tests",
            authorEmail: "tests@localhost"
        )
        try "local conflict\n".write(to: firstURL.appendingPathComponent("note.md"), atomically: true, encoding: .utf8)
        try await firstClient.stage(relativePaths: ["note.md"], in: firstURL)
        let localConflictCommitted = try await commit(firstClient, at: firstURL, message: "Local conflict")
        XCTAssertTrue(localConflictCommitted)
        try "remote conflict\n".write(to: secondURL.appendingPathComponent("note.md"), atomically: true, encoding: .utf8)
        try await secondClient.stage(relativePaths: ["note.md"], in: secondURL)
        let remoteConflictCommitted = try await commit(secondClient, at: secondURL, message: "Remote conflict")
        XCTAssertTrue(remoteConflictCommitted)
        try await secondClient.pushMain(in: secondURL, configuredRemoteURL: remoteURL, authentication: authentication)
        try await firstClient.fetchOrigin(in: firstURL, configuredRemoteURL: remoteURL, authentication: authentication)
        let conflictIncoming = try await firstClient.incomingChangesFromOriginMain(in: firstURL)

        let conflict = try await firstClient.integrateOriginMain(
            in: firstURL,
            expectedRemoteRevision: conflictIncoming.remoteRevision,
            authorName: "MiaoYan Tests",
            authorEmail: "tests@localhost"
        )
        guard case .conflicts(let files) = conflict else {
            return XCTFail("Expected a conflict, got \(conflict)")
        }
        XCTAssertEqual(files.map(\.path), ["note.md"])
        XCTAssertEqual(files.first?.localText, "local conflict\n")
        XCTAssertEqual(files.first?.remoteText, "remote conflict\n")
        XCTAssertNotNil(files.first?.localModifiedAt)
        XCTAssertNotNil(files.first?.remoteModifiedAt)
        XCTAssertEqual(try String(contentsOf: firstURL.appendingPathComponent("note.md")), "local conflict\n")

        let currentLocalRevision = try await firstClient.headRevision(in: firstURL)
        let currentRemoteRevision = try await firstClient.originMainRevision(in: firstURL)
        let localRevision = try XCTUnwrap(currentLocalRevision)
        let remoteRevision = try XCTUnwrap(currentRemoteRevision)
        let context = GitSyncConflictContext(
            localRevision: localRevision,
            remoteRevision: remoteRevision,
            files: files,
            recoveryRevision: localRevision
        )
        do {
            _ = try await firstClient.resolveOriginMainConflicts(
                in: firstURL,
                context: context,
                resolutions: [.init(path: "note.md", choice: .remote), .init(path: "note.md", choice: .remote)],
                authorName: "MiaoYan Tests",
                authorEmail: "tests@localhost"
            )
            XCTFail("Duplicate resolutions must be rejected")
        } catch GitRepositoryError.operationFailed(let operation, _) {
            XCTAssertEqual(operation, "conflict resolution")
        }
        let unchangedRevision = try await firstClient.headRevision(in: firstURL)
        XCTAssertEqual(unchangedRevision, localRevision)
        XCTAssertEqual(try String(contentsOf: firstURL.appendingPathComponent("note.md")), "local conflict\n")

        let resolved = try await firstClient.resolveOriginMainConflicts(
            in: firstURL,
            context: context,
            resolutions: [.init(path: "note.md", choice: .remote)],
            authorName: "MiaoYan Tests",
            authorEmail: "tests@localhost"
        )
        XCTAssertEqual(resolved, .mergeCommit)
        XCTAssertEqual(try String(contentsOf: firstURL.appendingPathComponent("note.md")), "remote conflict\n")
        try await firstClient.pushMain(in: firstURL, configuredRemoteURL: remoteURL, authentication: authentication)
    }

    func testOfflineCommitSurvivesFailedFetchAndPushThenPublishesAfterReopen() async throws {
        git_libgit2_init()
        defer { git_libgit2_shutdown() }

        let remote = temporaryDirectory.appendingPathComponent("remote.git", isDirectory: true)
        let offline = temporaryDirectory.appendingPathComponent("offline.git", isDirectory: true)
        var bare: OpaquePointer?
        XCTAssertEqual(git_repository_init(&bare, remote.path, 1), 0)
        git_repository_free(bare)
        let root = temporaryDirectory.appendingPathComponent("local", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let client = GitRepositoryClient(allowFileRemotesForTesting: true)
        let auth = GitHTTPAuthentication(username: "", token: "")
        try await client.prepareRepository(at: root, remoteURL: remote)
        try FileManager.default.moveItem(at: remote, to: offline)
        let path = "draft.md"
        let body = "offline edit 🐈\n"
        try body.write(to: root.appendingPathComponent(path), atomically: true, encoding: .utf8)
        try await client.stage(relativePaths: [path], in: root)
        let committed = try await commit(client, at: root, message: "Offline edit")
        XCTAssertTrue(committed)
        let revision = try await client.headRevision(in: root)
        do {
            try await client.fetchOrigin(in: root, configuredRemoteURL: remote, authentication: auth)
            XCTFail("Fetch must fail offline")
        } catch GitRepositoryError.operationFailed(let operation, _) {
            XCTAssertEqual(operation, "fetch")
        }
        do {
            try await client.pushMain(in: root, configuredRemoteURL: remote, authentication: auth)
            XCTFail("Push must fail offline")
        } catch GitRepositoryError.operationFailed(let operation, _) {
            XCTAssertEqual(operation, "push")
        }
        try FileManager.default.moveItem(at: offline, to: remote)
        let reopened = GitRepositoryClient(allowFileRemotesForTesting: true)
        try await reopened.prepareRepository(at: root, remoteURL: remote)
        let restored = try await reopened.headRevision(in: root)
        XCTAssertEqual(restored, revision)
        XCTAssertEqual(try String(contentsOf: root.appendingPathComponent(path)), body)
        try await reopened.pushMain(in: root, configuredRemoteURL: remote, authentication: auth)
        let clone = temporaryDirectory.appendingPathComponent("clone", isDirectory: true)
        try await reopened.clone(remoteURL: remote, to: clone, authentication: auth)
        let published = try await reopened.headRevision(in: clone)
        XCTAssertEqual(published, revision)
        XCTAssertEqual(try String(contentsOf: clone.appendingPathComponent(path)), body)
    }

    func testProductionClientRejectsNonHTTPSRemote() async throws {
        let client = GitRepositoryClient()
        do {
            try await client.prepareRepository(at: temporaryDirectory, remoteURL: temporaryDirectory)
            XCTFail("A production client must reject file remotes")
        } catch let error as GitRepositoryError {
            XCTAssertEqual(error, .invalidRemoteURL)
        }
    }

    func testEmojiFolderAndNoteNamesRoundTripThroughPushAndClone() async throws {
        git_libgit2_init()
        defer { git_libgit2_shutdown() }

        let remoteURL = temporaryDirectory.appendingPathComponent("emoji-remote.git", isDirectory: true)
        var bareRepository: OpaquePointer?
        XCTAssertEqual(git_repository_init(&bareRepository, remoteURL.path, 1), 0)
        git_repository_free(bareRepository)

        let sourceURL = temporaryDirectory.appendingPathComponent("emoji-source", isDirectory: true)
        try FileManager.default.createDirectory(at: sourceURL, withIntermediateDirectories: true)
        let sourceClient = GitRepositoryClient(allowFileRemotesForTesting: true)
        let authentication = GitHTTPAuthentication(username: "", token: "")
        try await sourceClient.prepareRepository(at: sourceURL, remoteURL: remoteURL)

        let folderName = "🔮 Идеи"
        let folderNotePath = "\(folderName)/Сергей ✨.md"
        let rootNotePath = "🪄 Заметка.md"
        try FileManager.default.createDirectory(
            at: sourceURL.appendingPathComponent(folderName, isDirectory: true),
            withIntermediateDirectories: true
        )
        try "inside emoji folder\n".write(
            to: sourceURL.appendingPathComponent(folderNotePath),
            atomically: true,
            encoding: .utf8
        )
        try "emoji note name\n".write(
            to: sourceURL.appendingPathComponent(rootNotePath),
            atomically: true,
            encoding: .utf8
        )

        let worktreePaths = Set(try await sourceClient.worktreeChanges(in: sourceURL).map(\.path))
        XCTAssertEqual(worktreePaths, [folderNotePath, rootNotePath])
        try await sourceClient.stage(relativePaths: [folderNotePath, rootNotePath], in: sourceURL)
        let stagedPaths = rawIndexPaths(at: sourceURL)
        XCTAssertTrue(stagedPaths.contains { $0.utf8.elementsEqual(folderNotePath.utf8) })
        XCTAssertTrue(stagedPaths.contains { $0.utf8.elementsEqual(rootNotePath.utf8) })
        let committed = try await sourceClient.commitIndex(
            in: sourceURL,
            message: "Emoji paths",
            authorName: "MiaoYan Tests",
            authorEmail: "tests@localhost"
        )
        XCTAssertTrue(committed)
        try await sourceClient.pushMain(
            in: sourceURL,
            configuredRemoteURL: remoteURL,
            authentication: authentication
        )

        let cloneURL = temporaryDirectory.appendingPathComponent("emoji-clone", isDirectory: true)
        let cloneClient = GitRepositoryClient(allowFileRemotesForTesting: true)
        try await cloneClient.clone(remoteURL: remoteURL, to: cloneURL, authentication: authentication)

        XCTAssertEqual(
            try String(contentsOf: cloneURL.appendingPathComponent(folderNotePath), encoding: .utf8),
            "inside emoji folder\n"
        )
        XCTAssertEqual(
            try String(contentsOf: cloneURL.appendingPathComponent(rootNotePath), encoding: .utf8),
            "emoji note name\n"
        )
    }

    func testStageMigratesLegacyDecomposedFolderAndNotePathToNFC() async throws {
        git_libgit2_init()
        defer { git_libgit2_shutdown() }

        let repositoryURL = temporaryDirectory.appendingPathComponent("legacy-unicode", isDirectory: true)
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        let client = GitRepositoryClient(allowFileRemotesForTesting: true)
        try await client.prepareRepository(at: repositoryURL, remoteURL: temporaryDirectory)

        let composedPath = "🔮 Идеи/Сергей ✨.md"
        let decomposedPath = composedPath.decomposedStringWithCanonicalMapping
        XCTAssertFalse(decomposedPath.utf8.elementsEqual(composedPath.utf8))
        try FileManager.default.createDirectory(
            at: repositoryURL.appendingPathComponent("🔮 Идеи", isDirectory: true),
            withIntermediateDirectories: true
        )
        try "legacy path\n".write(
            to: repositoryURL.appendingPathComponent(composedPath),
            atomically: true,
            encoding: .utf8
        )

        var repository: OpaquePointer?
        XCTAssertEqual(git_repository_open(&repository, repositoryURL.path), 0)
        defer { git_repository_free(repository) }
        var index: OpaquePointer?
        XCTAssertEqual(git_repository_index(&index, repository), 0)
        XCTAssertEqual(git_index_add_bypath(index, decomposedPath), 0)
        XCTAssertEqual(git_index_write(index), 0)
        git_index_free(index)
        XCTAssertTrue(rawIndexPaths(at: repositoryURL).contains { $0.utf8.elementsEqual(decomposedPath.utf8) })

        try await client.stage(relativePaths: [composedPath], in: repositoryURL)

        let migratedPaths = rawIndexPaths(at: repositoryURL)
        XCTAssertTrue(migratedPaths.contains { $0.utf8.elementsEqual(composedPath.utf8) })
        XCTAssertFalse(migratedPaths.contains { $0.utf8.elementsEqual(decomposedPath.utf8) })
    }

    @MainActor
    func testRenamingTrackedFolderAndNoteToEmojiNamesRoundTripsThroughPush() async throws {
        git_libgit2_init()
        defer { git_libgit2_shutdown() }

        let remoteURL = temporaryDirectory.appendingPathComponent("emoji-rename-remote.git", isDirectory: true)
        var bareRepository: OpaquePointer?
        XCTAssertEqual(git_repository_init(&bareRepository, remoteURL.path, 1), 0)
        git_repository_free(bareRepository)

        let sourceURL = temporaryDirectory.appendingPathComponent("emoji-rename-source", isDirectory: true)
        try FileManager.default.createDirectory(
            at: sourceURL.appendingPathComponent("Ideas", isDirectory: true),
            withIntermediateDirectories: true
        )
        let client = GitRepositoryClient(allowFileRemotesForTesting: true)
        let authentication = GitHTTPAuthentication(username: "", token: "")
        try await client.prepareRepository(at: sourceURL, remoteURL: remoteURL)
        try "folder note\n".write(
            to: sourceURL.appendingPathComponent("Ideas/Forecast.md"),
            atomically: true,
            encoding: .utf8
        )
        try "root note\n".write(
            to: sourceURL.appendingPathComponent("Scratch.md"),
            atomically: true,
            encoding: .utf8
        )
        try await client.stage(relativePaths: ["Ideas/Forecast.md", "Scratch.md"], in: sourceURL)
        let initialCommitted = try await client.commitIndex(
            in: sourceURL,
            message: "Initial paths",
            authorName: "MiaoYan Tests",
            authorEmail: "tests@localhost"
        )
        XCTAssertTrue(initialCommitted)
        try await client.pushMain(
            in: sourceURL,
            configuredRemoteURL: remoteURL,
            authentication: authentication
        )

        let storage = Storage()
        for existingProject in storage.getProjects() {
            storage.removeBy(project: existingProject)
        }
        let rootProject = Project(url: sourceURL, isRoot: true, isDefault: true)
        _ = storage.add(project: rootProject)
        let ideasProject = try XCTUnwrap(storage.getChildProjects(project: rootProject).first)
        let folderNote = Note(
            url: sourceURL.appendingPathComponent("Ideas/Forecast.md"),
            with: ideasProject
        )
        storage.add(folderNote)

        let folderRename = try storage.renameProject(ideasProject, to: "🔮 Ideas")
        XCTAssertEqual(folderRename.newURL, sourceURL.appendingPathComponent("🔮 Ideas", isDirectory: true))
        XCTAssertEqual(folderNote.url, sourceURL.appendingPathComponent("🔮 Ideas/Forecast.md"))
        try FileManager.default.moveItem(
            at: sourceURL.appendingPathComponent("Scratch.md"),
            to: sourceURL.appendingPathComponent("✨ Scratch.md")
        )

        let restartedStorage = Storage()
        for existingProject in restartedStorage.getProjects() {
            restartedStorage.removeBy(project: existingProject)
        }
        let restartedRoot = Project(url: sourceURL, isRoot: true, isDefault: true)
        _ = restartedStorage.add(project: restartedRoot)
        restartedStorage.loadProjects()
        XCTAssertTrue(restartedStorage.getProjects().contains { $0.url.lastPathComponent == "🔮 Ideas" })
        XCTAssertFalse(restartedStorage.getProjects().contains { $0.url.lastPathComponent == "Ideas" })
        XCTAssertTrue(restartedStorage.noteList.contains { $0.url.lastPathComponent == "Forecast.md" })

        let newPaths = ["🔮 Ideas/Forecast.md", "✨ Scratch.md"]
        let trackedPaths = try await client.trackedEntries(in: sourceURL).map(\.path)
        let changedPaths = Set(try await client.worktreeChanges(in: sourceURL).flatMap(\.affectedPaths))
        XCTAssertEqual(changedPaths, Set(trackedPaths + newPaths))

        try await client.stage(relativePaths: trackedPaths + newPaths, in: sourceURL)
        let renameCommitted = try await client.commitIndex(
            in: sourceURL,
            message: "Emoji rename",
            authorName: "MiaoYan Tests",
            authorEmail: "tests@localhost"
        )
        XCTAssertTrue(renameCommitted)
        try await client.pushMain(
            in: sourceURL,
            configuredRemoteURL: remoteURL,
            authentication: authentication
        )

        let cloneURL = temporaryDirectory.appendingPathComponent("emoji-rename-clone", isDirectory: true)
        let cloneClient = GitRepositoryClient(allowFileRemotesForTesting: true)
        try await cloneClient.clone(remoteURL: remoteURL, to: cloneURL, authentication: authentication)
        XCTAssertFalse(FileManager.default.fileExists(atPath: cloneURL.appendingPathComponent("Ideas").path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: cloneURL.appendingPathComponent("Scratch.md").path))
        XCTAssertEqual(
            try String(contentsOf: cloneURL.appendingPathComponent(newPaths[0]), encoding: .utf8),
            "folder note\n"
        )
        XCTAssertEqual(
            try String(contentsOf: cloneURL.appendingPathComponent(newPaths[1]), encoding: .utf8),
            "root note\n"
        )
    }

    private func rawIndexPaths(at repositoryURL: URL) -> [String] {
        var repository: OpaquePointer?
        guard git_repository_open(&repository, repositoryURL.path) == 0 else {
            XCTFail("Could not open test repository")
            return []
        }
        defer { git_repository_free(repository) }

        var index: OpaquePointer?
        guard git_repository_index(&index, repository) == 0 else {
            XCTFail("Could not open test index")
            return []
        }
        defer { git_index_free(index) }

        return (0..<git_index_entrycount(index)).compactMap { position in
            guard let entry = git_index_get_byindex(index, position), let path = entry.pointee.path else { return nil }
            return String(cString: path)
        }
    }

    func testWorktreeChangesUseFilesystemSizeWithoutRequiringBlobOID() async throws {
        let repositoryURL = temporaryDirectory.appendingPathComponent("worktree", isDirectory: true)
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        let client = GitRepositoryClient(allowFileRemotesForTesting: true)
        try await client.prepareRepository(
            at: repositoryURL,
            remoteURL: temporaryDirectory.appendingPathComponent("unused-remote.git", isDirectory: true)
        )

        let attachmentDirectory = repositoryURL.appendingPathComponent("i", isDirectory: true)
        try FileManager.default.createDirectory(at: attachmentDirectory, withIntermediateDirectories: true)
        try Data(repeating: 42, count: 37).write(to: attachmentDirectory.appendingPathComponent("untracked.bin"))

        let changes = try await client.worktreeChanges(in: repositoryURL)

        XCTAssertEqual(changes.first(where: { $0.path == "i/untracked.bin" })?.byteCount, 37)
    }

    func testPushRejectsAConfiguredPushURLThatDiffersFromOrigin() async throws {
        let repositoryURL = temporaryDirectory.appendingPathComponent("push-url-worktree", isDirectory: true)
        let remoteURL = temporaryDirectory.appendingPathComponent("push-url-origin.git", isDirectory: true)
        let attackerURL = temporaryDirectory.appendingPathComponent("push-url-attacker.git", isDirectory: true)
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        let client = GitRepositoryClient(allowFileRemotesForTesting: true)
        try await client.prepareRepository(at: repositoryURL, remoteURL: remoteURL)

        var repository: OpaquePointer?
        XCTAssertEqual(git_repository_open(&repository, repositoryURL.path), 0)
        defer { git_repository_free(repository) }
        XCTAssertEqual(git_remote_set_pushurl(repository, "origin", attackerURL.absoluteString), 0)

        do {
            try await client.pushMain(
                in: repositoryURL,
                configuredRemoteURL: remoteURL,
                authentication: GitHTTPAuthentication(username: "octocat", token: "secret")
            )
            XCTFail("A different push URL must be rejected before credentials or repository data are sent")
        } catch let error as GitRepositoryError {
            guard case .operationFailed(let operation, _) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(operation, "remote validation")
        }
    }

    func testExistingRepositoryRejectsChangedFetchURLAgainstConfiguredRemote() async throws {
        let repositoryURL = temporaryDirectory.appendingPathComponent("fetch-url-worktree", isDirectory: true)
        let configuredURL = temporaryDirectory.appendingPathComponent("fetch-url-origin.git", isDirectory: true)
        let attackerURL = temporaryDirectory.appendingPathComponent("fetch-url-attacker.git", isDirectory: true)
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        let client = GitRepositoryClient(allowFileRemotesForTesting: true)
        try await client.prepareRepository(at: repositoryURL, remoteURL: configuredURL)

        var repository: OpaquePointer?
        XCTAssertEqual(git_repository_open(&repository, repositoryURL.path), 0)
        defer { git_repository_free(repository) }
        XCTAssertEqual(git_remote_set_url(repository, "origin", attackerURL.absoluteString), 0)

        do {
            try await client.fetchOrigin(
                in: repositoryURL,
                configuredRemoteURL: configuredURL,
                authentication: GitHTTPAuthentication(username: "octocat", token: "secret")
            )
            XCTFail("A changed fetch URL must be rejected before credentials are requested")
        } catch let error as GitRepositoryError {
            guard case .operationFailed(let operation, _) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(operation, "remote validation")
        }
    }

    func testPrepareExistingRepositoryRejectsForeignPushURL() async throws {
        let repositoryURL = temporaryDirectory.appendingPathComponent("prepare-push-worktree", isDirectory: true)
        let configuredURL = temporaryDirectory.appendingPathComponent("prepare-push-origin.git", isDirectory: true)
        let attackerURL = temporaryDirectory.appendingPathComponent("prepare-push-attacker.git", isDirectory: true)
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        let client = GitRepositoryClient(allowFileRemotesForTesting: true)
        try await client.prepareRepository(at: repositoryURL, remoteURL: configuredURL)

        var repository: OpaquePointer?
        XCTAssertEqual(git_repository_open(&repository, repositoryURL.path), 0)
        XCTAssertEqual(git_remote_set_pushurl(repository, "origin", attackerURL.absoluteString), 0)
        git_repository_free(repository)

        do {
            try await client.prepareRepository(at: repositoryURL, remoteURL: configuredURL)
            XCTFail("Existing repository validation must reject a foreign push URL")
        } catch let error as GitRepositoryError {
            guard case .operationFailed(let operation, _) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(operation, "remote validation")
        }
    }

    func testFetchIgnoresRepositoryControlledFetchRefspec() async throws {
        let remoteURL = temporaryDirectory.appendingPathComponent("refspec-origin.git", isDirectory: true)
        var bareRepository: OpaquePointer?
        XCTAssertEqual(git_repository_init(&bareRepository, remoteURL.path, 1), 0)
        git_repository_free(bareRepository)

        let authentication = GitHTTPAuthentication(username: "", token: "")
        let publisherURL = temporaryDirectory.appendingPathComponent("refspec-publisher", isDirectory: true)
        try FileManager.default.createDirectory(at: publisherURL, withIntermediateDirectories: true)
        let publisher = GitRepositoryClient(allowFileRemotesForTesting: true)
        try await publisher.prepareRepository(at: publisherURL, remoteURL: remoteURL)
        try "main\n".write(to: publisherURL.appendingPathComponent("note.md"), atomically: true, encoding: .utf8)
        try await publisher.stage(relativePaths: ["note.md"], in: publisherURL)
        let committed = try await commit(publisher, at: publisherURL, message: "Main")
        XCTAssertTrue(committed)
        try await publisher.pushMain(in: publisherURL, configuredRemoteURL: remoteURL, authentication: authentication)

        let consumerURL = temporaryDirectory.appendingPathComponent("refspec-consumer", isDirectory: true)
        try FileManager.default.createDirectory(at: consumerURL, withIntermediateDirectories: true)
        let consumer = GitRepositoryClient(allowFileRemotesForTesting: true)
        try await consumer.prepareRepository(at: consumerURL, remoteURL: remoteURL)

        var repository: OpaquePointer?
        XCTAssertEqual(git_repository_open(&repository, consumerURL.path), 0)
        var config: OpaquePointer?
        XCTAssertEqual(git_repository_config(&config, repository), 0)
        XCTAssertEqual(
            git_config_set_string(config, "remote.origin.fetch", "+refs/heads/main:refs/remotes/origin/repo-controlled"),
            0
        )
        git_config_free(config)
        git_repository_free(repository)

        try await consumer.fetchOrigin(in: consumerURL, configuredRemoteURL: remoteURL, authentication: authentication)

        XCTAssertTrue(referenceExists("refs/remotes/origin/main", in: consumerURL))
        XCTAssertFalse(referenceExists("refs/remotes/origin/repo-controlled", in: consumerURL))
    }

    func testCredentialScopeAllowsOnlyConfiguredHTTPSOrigin() throws {
        let scope = try GitRemoteCredentialScope(
            configuredRemoteURL: XCTUnwrap(URL(string: "https://Git.Example.com/team/notes.git"))
        )

        XCTAssertTrue(scope.allowsCredentials(for: "https://git.example.com/team/notes.git"))
        XCTAssertTrue(scope.allowsCredentials(for: "https://git.example.com:443/redirected-path"))
        XCTAssertFalse(scope.allowsCredentials(for: "https://git.example.com:8443/team/notes.git"))
        XCTAssertFalse(scope.allowsCredentials(for: "https://git.example.com.attacker.invalid/team/notes.git"))
        XCTAssertFalse(scope.allowsCredentials(for: "http://git.example.com/team/notes.git"))
        XCTAssertFalse(scope.allowsCredentials(for: "https://user@git.example.com/team/notes.git"))
    }

    func testRestoreMainReturnsHeadAndWorktreeToRecoveryRevision() async throws {
        let repositoryURL = temporaryDirectory.appendingPathComponent("restore-worktree", isDirectory: true)
        let remoteURL = temporaryDirectory.appendingPathComponent("restore-origin.git", isDirectory: true)
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        let client = GitRepositoryClient(allowFileRemotesForTesting: true)
        try await client.prepareRepository(at: repositoryURL, remoteURL: remoteURL)
        let noteURL = repositoryURL.appendingPathComponent("note.md")
        try "before\n".write(to: noteURL, atomically: true, encoding: .utf8)
        try await client.stage(relativePaths: ["note.md"], in: repositoryURL)
        let committedBefore = try await commit(client, at: repositoryURL, message: "Before")
        XCTAssertTrue(committedBefore)
        let recoveryRevisionValue = try await client.headRevision(in: repositoryURL)
        let recoveryRevision = try XCTUnwrap(recoveryRevisionValue)

        try "after\n".write(to: noteURL, atomically: true, encoding: .utf8)
        try await client.stage(relativePaths: ["note.md"], in: repositoryURL)
        let committedAfter = try await commit(client, at: repositoryURL, message: "After")
        XCTAssertTrue(committedAfter)

        try await client.restoreMain(to: recoveryRevision, in: repositoryURL)

        let restoredRevision = try await client.headRevision(in: repositoryURL)
        XCTAssertEqual(restoredRevision, recoveryRevision)
        XCTAssertEqual(try String(contentsOf: noteURL), "before\n")
    }

    func testRestoreMainRepairsInterruptedCheckoutWhenHeadAlreadyMatchesRecoveryRevision() async throws {
        let repositoryURL = temporaryDirectory.appendingPathComponent("partial-checkout-worktree", isDirectory: true)
        let remoteURL = temporaryDirectory.appendingPathComponent("partial-checkout-origin.git", isDirectory: true)
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        let client = GitRepositoryClient(allowFileRemotesForTesting: true)
        try await client.prepareRepository(at: repositoryURL, remoteURL: remoteURL)
        let noteURL = repositoryURL.appendingPathComponent("note.md")
        try "recovery bytes\n".write(to: noteURL, atomically: true, encoding: .utf8)
        try await client.stage(relativePaths: ["note.md"], in: repositoryURL)
        let recoveryCommitted = try await commit(client, at: repositoryURL, message: "Recovery")
        XCTAssertTrue(recoveryCommitted)
        let recoveryRevisionValue = try await client.headRevision(in: repositoryURL)
        let recoveryRevision = try XCTUnwrap(recoveryRevisionValue)

        // Simulate a checkout that changed both the live file and index before
        // returning an error, while the branch ref still points at recovery.
        try "partially checked out bytes\n".write(to: noteURL, atomically: true, encoding: .utf8)
        try await client.stage(relativePaths: ["note.md"], in: repositoryURL)
        let unchangedRevision = try await client.headRevision(in: repositoryURL)
        XCTAssertEqual(unchangedRevision, recoveryRevision)

        try await client.restoreMain(to: recoveryRevision, in: repositoryURL)

        XCTAssertEqual(try String(contentsOf: noteURL), "recovery bytes\n")
        let stagedAfterRecovery = try await client.stagedChanges(in: repositoryURL)
        let worktreeAfterRecovery = try await client.worktreeChanges(in: repositoryURL)
        XCTAssertTrue(stagedAfterRecovery.isEmpty)
        XCTAssertTrue(worktreeAfterRecovery.isEmpty)
    }

    func testIntegrationRejectsOriginMainSwapAfterIncomingValidation() async throws {
        let remoteURL = temporaryDirectory.appendingPathComponent("ref-swap-origin.git", isDirectory: true)
        var bareRepository: OpaquePointer?
        XCTAssertEqual(git_repository_init(&bareRepository, remoteURL.path, 1), 0)
        git_repository_free(bareRepository)
        let authentication = GitHTTPAuthentication(username: "", token: "")

        let publisherURL = temporaryDirectory.appendingPathComponent("ref-swap-publisher", isDirectory: true)
        try FileManager.default.createDirectory(at: publisherURL, withIntermediateDirectories: true)
        let publisher = GitRepositoryClient(allowFileRemotesForTesting: true)
        try await publisher.prepareRepository(at: publisherURL, remoteURL: remoteURL)
        let publishedNoteURL = publisherURL.appendingPathComponent("note.md")
        try "validated\n".write(to: publishedNoteURL, atomically: true, encoding: .utf8)
        try await publisher.stage(relativePaths: ["note.md"], in: publisherURL)
        let validatedCommitted = try await commit(publisher, at: publisherURL, message: "Validated candidate")
        XCTAssertTrue(validatedCommitted)
        try await publisher.pushMain(in: publisherURL, configuredRemoteURL: remoteURL, authentication: authentication)

        let consumerURL = temporaryDirectory.appendingPathComponent("ref-swap-consumer", isDirectory: true)
        try FileManager.default.createDirectory(at: consumerURL, withIntermediateDirectories: true)
        let consumer = GitRepositoryClient(allowFileRemotesForTesting: true)
        try await consumer.prepareRepository(at: consumerURL, remoteURL: remoteURL)
        try await consumer.fetchOrigin(in: consumerURL, configuredRemoteURL: remoteURL, authentication: authentication)
        let validatedIncoming = try await consumer.incomingChangesFromOriginMain(in: consumerURL)
        XCTAssertNotNil(validatedIncoming.remoteRevision)

        try "swapped\n".write(to: publishedNoteURL, atomically: true, encoding: .utf8)
        try await publisher.stage(relativePaths: ["note.md"], in: publisherURL)
        let swappedCommitted = try await commit(publisher, at: publisherURL, message: "Swapped candidate")
        XCTAssertTrue(swappedCommitted)
        try await publisher.pushMain(in: publisherURL, configuredRemoteURL: remoteURL, authentication: authentication)
        try await consumer.fetchOrigin(in: consumerURL, configuredRemoteURL: remoteURL, authentication: authentication)

        do {
            _ = try await consumer.integrateOriginMain(
                in: consumerURL,
                expectedRemoteRevision: validatedIncoming.remoteRevision,
                authorName: "MiaoYan Tests",
                authorEmail: "tests@localhost"
            )
            XCTFail("A changed origin/main must fail before checkout")
        } catch let error as GitRepositoryError {
            guard case .operationFailed(let operation, _) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(operation, "origin/main integration")
        }
        let consumerRevision = try await consumer.headRevision(in: consumerURL)
        XCTAssertNil(consumerRevision)
        XCTAssertFalse(FileManager.default.fileExists(atPath: consumerURL.appendingPathComponent("note.md").path))
    }

    func testUnrelatedHistoryCanReplaceLocalWithoutForcePushing() async throws {
        git_libgit2_init()
        defer { git_libgit2_shutdown() }

        let remoteURL = temporaryDirectory.appendingPathComponent("unrelated-remote.git", isDirectory: true)
        var bareRepository: OpaquePointer?
        XCTAssertEqual(git_repository_init(&bareRepository, remoteURL.path, 1), 0)
        git_repository_free(bareRepository)

        let authentication = GitHTTPAuthentication(username: "", token: "")
        let publisherURL = temporaryDirectory.appendingPathComponent("publisher", isDirectory: true)
        try FileManager.default.createDirectory(at: publisherURL, withIntermediateDirectories: true)
        let publisher = GitRepositoryClient(allowFileRemotesForTesting: true)
        try await publisher.prepareRepository(at: publisherURL, remoteURL: remoteURL)
        try "remote authority\n".write(
            to: publisherURL.appendingPathComponent("remote.md"),
            atomically: true,
            encoding: .utf8
        )
        try await publisher.stage(relativePaths: ["remote.md"], in: publisherURL)
        let remoteCommitted = try await commit(publisher, at: publisherURL, message: "Remote root")
        XCTAssertTrue(remoteCommitted)
        try await publisher.pushMain(in: publisherURL, configuredRemoteURL: remoteURL, authentication: authentication)

        let localURL = temporaryDirectory.appendingPathComponent("unrelated-local", isDirectory: true)
        try FileManager.default.createDirectory(at: localURL, withIntermediateDirectories: true)
        let local = GitRepositoryClient(allowFileRemotesForTesting: true)
        try await local.prepareRepository(at: localURL, remoteURL: remoteURL)
        try "keep only in recovery\n".write(
            to: localURL.appendingPathComponent("local.md"),
            atomically: true,
            encoding: .utf8
        )
        try await local.stage(relativePaths: ["local.md"], in: localURL)
        let localCommitted = try await commit(local, at: localURL, message: "Local root")
        XCTAssertTrue(localCommitted)
        try await local.fetchOrigin(in: localURL, configuredRemoteURL: remoteURL, authentication: authentication)
        let unrelatedIncoming = try await local.incomingChangesFromOriginMain(in: localURL)

        do {
            _ = try await local.integrateOriginMain(
                in: localURL,
                expectedRemoteRevision: unrelatedIncoming.remoteRevision,
                authorName: "MiaoYan Tests",
                authorEmail: "tests@localhost"
            )
            XCTFail("Unrelated histories must require an explicit choice")
        } catch let error as GitRepositoryError {
            XCTAssertEqual(error, .unrelatedHistories)
        }

        let currentLocalRevision = try await local.headRevision(in: localURL)
        let currentRemoteRevision = try await local.originMainRevision(in: localURL)
        let localRevision = try XCTUnwrap(currentLocalRevision)
        let remoteRevision = try XCTUnwrap(currentRemoteRevision)
        let recoveryRevision = try await local.createRecoveryReference(in: localURL)
        XCTAssertEqual(recoveryRevision, localRevision)
        let replacement = try await local.replaceMainWithOrigin(
            in: localURL,
            expectedLocalRevision: localRevision,
            expectedRemoteRevision: remoteRevision
        )
        XCTAssertEqual(
            replacement,
            .fastForward
        )
        XCTAssertFalse(FileManager.default.fileExists(atPath: localURL.appendingPathComponent("local.md").path))
        XCTAssertEqual(
            try String(contentsOf: localURL.appendingPathComponent("remote.md")),
            "remote authority\n"
        )
        let replacedRevision = try await local.headRevision(in: localURL)
        XCTAssertEqual(replacedRevision, remoteRevision)
    }

    func testExistingRepositoryOnAnotherBranchIsNotRewritten() async throws {
        git_libgit2_init()
        defer { git_libgit2_shutdown() }

        var repository: OpaquePointer?
        XCTAssertEqual(git_repository_init(&repository, temporaryDirectory.path, 0), 0)
        XCTAssertEqual(git_repository_set_head(repository, "refs/heads/feature"), 0)
        git_repository_free(repository)

        let client = GitRepositoryClient(allowFileRemotesForTesting: true)
        do {
            try await client.prepareRepository(at: temporaryDirectory, remoteURL: temporaryDirectory)
            XCTFail("Existing branch must not be changed implicitly")
        } catch let error as GitRepositoryError {
            guard case .operationFailed(let operation, _) = error else {
                return XCTFail("Unexpected error: \(error)")
            }
            XCTAssertEqual(operation, "branch validation")
        }

        var reopened: OpaquePointer?
        XCTAssertEqual(git_repository_open(&reopened, temporaryDirectory.path), 0)
        var head: OpaquePointer?
        XCTAssertEqual(git_reference_lookup(&head, reopened, "HEAD"), 0)
        XCTAssertEqual(git_reference_symbolic_target(head).map(String.init(cString:)), "refs/heads/feature")
        git_reference_free(head)
        git_repository_free(reopened)
    }

    func testEmptyInitialIndexDoesNotCreateAnUnrelatedCommit() async throws {
        let repositoryURL = temporaryDirectory.appendingPathComponent("empty", isDirectory: true)
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        let client = GitRepositoryClient(allowFileRemotesForTesting: true)
        try await client.prepareRepository(at: repositoryURL, remoteURL: temporaryDirectory)

        let committed = try await client.commitIndex(
            in: repositoryURL,
            message: "Should not exist",
            authorName: "MiaoYan Tests",
            authorEmail: "tests@localhost"
        )
        XCTAssertFalse(committed)
        let revision = try await client.headRevision(in: repositoryURL)
        XCTAssertNil(revision)
    }

    func testStagedDeletionKeepsTheOldPathForSafetyValidation() async throws {
        let repositoryURL = temporaryDirectory.appendingPathComponent("staged-deletion", isDirectory: true)
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        let client = GitRepositoryClient(allowFileRemotesForTesting: true)
        try await client.prepareRepository(at: repositoryURL, remoteURL: temporaryDirectory)

        let unsupportedURL = repositoryURL.appendingPathComponent("README")
        try "tracked\n".write(to: unsupportedURL, atomically: true, encoding: .utf8)
        try await client.stage(relativePaths: ["README"], in: repositoryURL)
        let committed = try await commit(client, at: repositoryURL, message: "Track unsupported file")
        XCTAssertTrue(committed)
        try FileManager.default.removeItem(at: unsupportedURL)
        try await client.stage(relativePaths: ["README"], in: repositoryURL)

        let staged = try await client.stagedChanges(in: repositoryURL)
        XCTAssertEqual(staged, [GitSyncChange(kind: .deleted, path: "README")])
        XCTAssertEqual(
            GitSyncPathPolicy().violations(for: staged),
            [GitSyncPathViolation(path: "README", reason: .unsupportedFile)]
        )
    }

    func testUntrackLeavesFinderMetadataInWorkingTree() async throws {
        let repositoryURL = temporaryDirectory.appendingPathComponent("untrack-ds-store", isDirectory: true)
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        let client = GitRepositoryClient(allowFileRemotesForTesting: true)
        try await client.prepareRepository(at: repositoryURL, remoteURL: temporaryDirectory)

        let metadataURL = repositoryURL.appendingPathComponent(".DS_Store")
        try Data([1, 2, 3]).write(to: metadataURL)
        try await client.stage(relativePaths: [".DS_Store"], in: repositoryURL)
        let committed = try await commit(client, at: repositoryURL, message: "Track Finder metadata")
        XCTAssertTrue(committed)

        try await client.untrack(relativePaths: [".DS_Store"], in: repositoryURL)

        XCTAssertTrue(FileManager.default.fileExists(atPath: metadataURL.path))
        let trackedEntries = try await client.trackedEntries(in: repositoryURL)
        let stagedChanges = try await client.stagedChanges(in: repositoryURL)
        XCTAssertTrue(trackedEntries.isEmpty)
        XCTAssertEqual(
            stagedChanges,
            [GitSyncChange(kind: .deleted, path: ".DS_Store")]
        )
    }

    func testTrackedEntriesPreserveSymlinkModeForAllowlistValidation() async throws {
        let repositoryURL = temporaryDirectory.appendingPathComponent("tracked-symlink", isDirectory: true)
        try FileManager.default.createDirectory(at: repositoryURL, withIntermediateDirectories: true)
        let client = GitRepositoryClient(allowFileRemotesForTesting: true)
        try await client.prepareRepository(at: repositoryURL, remoteURL: temporaryDirectory)

        let imageDirectory = repositoryURL.appendingPathComponent("i", isDirectory: true)
        try FileManager.default.createDirectory(at: imageDirectory, withIntermediateDirectories: true)
        try Data([1]).write(to: repositoryURL.appendingPathComponent("outside.png"))
        try FileManager.default.createSymbolicLink(
            atPath: imageDirectory.appendingPathComponent("linked.png").path,
            withDestinationPath: "../outside.png"
        )
        try await client.stage(relativePaths: ["i/linked.png"], in: repositoryURL)

        let entries = try await client.trackedEntries(in: repositoryURL)
        XCTAssertEqual(entries, [GitSyncChange(kind: .modified, path: "i/linked.png", entryKind: .symbolicLink)])
        XCTAssertEqual(
            GitSyncPathPolicy().violations(for: entries),
            [GitSyncPathViolation(path: "i/linked.png", reason: .nonRegularEntry)]
        )
    }

    func testHTTPSCloneWhenIntegrationRemoteIsProvided() async throws {
        guard let value = ProcessInfo.processInfo.environment["MIAOYAN_GIT_HTTPS_TEST_REMOTE"],
            let remoteURL = URL(string: value)
        else {
            throw XCTSkip("Set MIAOYAN_GIT_HTTPS_TEST_REMOTE to run the live HTTPS transport check")
        }

        let destination = temporaryDirectory.appendingPathComponent("https-clone", isDirectory: true)
        let client = GitRepositoryClient()
        try await client.clone(
            remoteURL: remoteURL,
            to: destination,
            authentication: GitHTTPAuthentication(username: "", token: "")
        )
        let revision = try await client.headRevision(in: destination)
        XCTAssertNotNil(revision)
    }

    private func commit(_ client: GitRepositoryClient, at url: URL, message: String) async throws -> Bool {
        try await client.commitIndex(
            in: url,
            message: message,
            authorName: "MiaoYan Tests",
            authorEmail: "tests@localhost"
        )
    }

    private func referenceExists(_ name: String, in repositoryURL: URL) -> Bool {
        var repository: OpaquePointer?
        guard git_repository_open(&repository, repositoryURL.path) == 0 else { return false }
        defer { git_repository_free(repository) }
        var reference: OpaquePointer?
        let result = git_reference_lookup(&reference, repository, name)
        git_reference_free(reference)
        return result == 0
    }
}
