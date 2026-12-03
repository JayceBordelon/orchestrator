import AppKit
import Combine
import OrchestratorCore

/// The window's project in the runtime: a workspace with an orchestrator of its
/// own. The window then shows that orchestrator and its agents, and what is typed
/// in the entry box goes to it.
extension AppModel {
    /// Asks the runtime to open the folder of the window as a project and turns the
    /// window to it. A runtime that is not there yet is waited for by its phase, not
    /// by a clock. Where the runtime refuses, the window stays on the home
    /// orchestrator and says why once.
    func attachProject() {
        projectAttach?.cancel()
        projectAttach = nil
        guard let root = workbench?.project.root.path else {
            runtimeProject = nil
            if store.scope != .home { store.scope = .home }
            return
        }
        guard let opener = projectOpener ?? defaultProjectOpener else { return }
        projectAttach = Task { [weak self] in
            guard let self else { return }
            await self.attach(root, opener)
        }
    }

    /// Another runtime answers: what the last one called the project is nothing there.
    func reattachProject() {
        guard workbench != nil else { return }
        runtimeProject = nil
        attachProject()
    }

    /// Opens the window's folder in the runtime, or nil where that is not done.
    private var defaultProjectOpener: ProjectOpener? {
        // Never where the terminals are fixed pictures, as in unit tests. A test run of
        // the whole app opens its folders in its runtime only when it traces the stage.
        guard pool.fixtures == nil, !TestRun.isOn || StageTrace.folder != nil else { return nil }
        return { [weak self] path in
            guard let self else { throw CancellationError() }
            return try await self.store.api.openProject(path)
        }
    }

    private func attach(_ root: String, _ opener: ProjectOpener) async {
        while !Task.isCancelled, workbench?.project.root.path == root {
            do {
                let opened = try await opener(root)
                guard !Task.isCancelled, workbench?.project.root.path == root else { return }
                runtimeProject = opened.project
                if store.scope != opened.project.scope { store.scope = opened.project.scope }
                Log.shared.info("the project \(root) is the workspace \(opened.project.workspaceID), \(opened.created ? "started" : "was open")")
                return
            } catch let failure as ApiFailure {
                guard !Task.isCancelled, workbench?.project.root.path == root else { return }
                notice = ProjectRefusal.of(failure, path: root).message
                Log.shared.error("the runtime did not open the project \(root): \(failure.code)")
                return
            } catch {
                // No runtime answers. It is asked again when one is live.
                for await phase in store.$phase.values where phase == .live { break }
                // The phase was live already, so the failure was something passing.
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// `orchestrator open <dir>` and anything else of this user that asks the app's
    /// socket. The same as File, Open Folder.
    func openFromOutside(_ path: String) async -> AppSocket.Answer {
        if let why = Project.refusal(path) { return .refused(code: "not_a_folder", message: why) }
        // Where each project has a window of its own, the folder goes to its window.
        if let windows = AppModel.windows { return windows.answer(path) }
        let url = URL(fileURLWithPath: path)
        onOpenFromOutside?(url)
        guard openProject(url) else {
            return .refused(code: "busy", message: notice ?? "The folder could not be opened.")
        }
        NSDocumentController.shared.noteNewRecentDocumentURL(url)
        return .opened(path: workbench?.project.root.path ?? path)
    }
}

/// Lanes: the worktrees the project's agents write in.
extension AppModel {
    /// Reads the lanes again when the agents of the window or their folders change,
    /// and when the project does. Never on a timer: git is only started for a change.
    func followLanes() {
        store.$rows.map { LaneWorker.of($0) }.removeDuplicates()
            .combineLatest($workbench.map { $0?.project.root.path }.removeDuplicates())
            .sink { [weak self] workers, root in self?.readLanes(root: root, workers: workers) }
            .store(in: &lanesBag)
        // The stage of the window watches the lanes' folders and shows their files.
        $lanes.combineLatest($workbench)
            .sink { lanes, bench in if let bench, bench.lanes != lanes { bench.lanes = lanes } }
            .store(in: &lanesBag)
    }

    private func readLanes(root: String?, workers: [LaneWorker]) {
        guard let root else {
            lanesRead?.cancel()
            lanesKey = []
            if lanes != .none { lanes = .none }
            return
        }
        let key = [root] + LaneSet.key(workers)
        guard key != lanesKey else { return }
        lanesKey = key
        lanesRead?.cancel()
        // Nobody works anywhere, so there is nothing to ask git.
        guard workers.contains(where: { $0.cwd != nil }) else {
            lanesRead = nil
            let empty = LaneSet(project: root, checkouts: [], workers: [])
            if lanes != empty { lanes = empty }
            return
        }
        let checkouts = checkoutsOf
        lanesRead = Task { [weak self] in
            let found = await Task.detached { LaneSet(project: root, checkouts: checkouts(root), workers: workers) }.value
            guard !Task.isCancelled, let self, self.lanesKey == key else { return }
            if self.lanes != found {
                self.lanes = found
                Log.shared.info("lanes: \(found.lanes.map { "\($0.agent) in \($0.root)" }.joined(separator: ", "))")
            }
        }
    }
}

/// Opens a folder as a project of the runtime.
typealias ProjectOpener = @MainActor (String) async throws -> ApiClient.ProjectOpened
