import Foundation

/// 設定ファイルを監視し、保存されるたびに読み直した結果を渡す。
///
/// 変更の通知をkqueueで待つ。定期的に見に行かないので、何も変わらない間はCPUを使わない。
/// 別名で書いてから置き換える保存では、ファイルの実体が替わる。フォルダも合わせて監視し、通知のたびに監視先を見直す。
package final class ConfigWatcher: @unchecked Sendable {
    /// 読んだ結果。設定ファイルが無いか、空なら `nil`。
    package typealias Load = Result<TsuzuraConfig?, TsuzuraConfig.LoadError>

    package struct Update: Sendable {
        package let load: Load
        /// 起動して最初に読んだ内容か。読んでいる間に変わったら、読み直した結果は起動時の設定として扱わない。
        package let isLaunch: Bool
        /// 変更に気づけない理由。監視できていれば `nil`。
        package let watchFailure: String?
    }

    /// OSの呼び出し。テストは失敗と、読んでいる間の変更をここで起こす。
    package struct System: Sendable {
        package var makeQueue: @Sendable () -> Int32 = { kqueue() }
        package var open: @Sendable (String) -> Int32 = { Darwin.open($0, O_EVTONLY | O_CLOEXEC) }
        package var register: @Sendable (Int32, inout kevent) -> Int32 = { kevent($0, &$1, 1, nil, 0, nil) }
        package var read: @Sendable (URL, URL) -> Load = { url, home in
            Result { () throws(TsuzuraConfig.LoadError) in try TsuzuraConfig.loadIfPresent(from: url, home: home) }
        }

        package init() {}
    }

    /// 起動時の1件に続けて、変わるたびに届く。受け取る側が追いつかなければ最新の1件だけを残すので、起動時の1件が届かないことがある。
    package let updates: AsyncStream<Update>
    private let continuation: AsyncStream<Update>.Continuation
    private let url: URL
    private let home: URL
    private let delay: DispatchTimeInterval
    private let system: System
    private let queue = DispatchQueue(label: "com.tadashi-aikawa.tsuzura.config", qos: .userInitiated)

    // ここから下は `queue` の中だけで触る。
    private var source: (any DispatchSourceRead)?
    private var kernelQueue: Int32 = -1
    private var watches: [Watch] = []
    private var watchFailure: String?
    private var pending: DispatchWorkItem?
    /// 最後に見た設定ファイルと、監視できない理由。どちらかが変わったときだけ、読むまでの待ちを延ばす。
    private var seen: (stamp: Stamp, watchFailure: String?)?
    /// 1回でも読んだか。
    private var hasRead = false
    /// 最後に渡した結果。
    private var delivered: (stamp: Stamp, watchFailure: String?)?

    package init(url: URL, home: URL, delay: DispatchTimeInterval = .milliseconds(200), system: System = System()) {
        self.url = url
        self.home = home
        self.delay = delay
        self.system = system
        (updates, continuation) = AsyncStream.makeStream(bufferingPolicy: .bufferingNewest(1))
        queue.async { [weak self] in self?.start() }
    }

    deinit {
        pending?.cancel()
        source?.cancel()
        watches.forEach { close($0.descriptor) }
        continuation.finish()
    }

    private func start() {
        kernelQueue = system.makeQueue()
        if kernelQueue >= 0 {
            let source = DispatchSource.makeReadSource(fileDescriptor: kernelQueue, queue: queue)
            source.setEventHandler { [weak self] in self?.receiveEvents() }
            source.setCancelHandler { [kernelQueue] in close(kernelQueue) }
            source.resume()
            self.source = source
        } else {
            watchFailure = String(cString: strerror(errno))
        }
        refresh()
    }

    private func receiveEvents() {
        var event = kevent()
        var now = timespec()
        while kevent(kernelQueue, nil, 0, &event, 1, &now) > 0 {}
        // 途中のフォルダの切り替えにすぐ追いつくよう、監視先は待たずに見直す。
        watch()
        let stamp = Stamp(url)
        // 同じフォルダのほかのファイルの変更では待ちを延ばさない。延ばすと、変更が続く間は設定を読めない。
        guard seen == nil || stamp != seen?.stamp || watchFailure != seen?.watchFailure else { return }
        seen = (stamp, watchFailure)
        schedule()
    }

    /// 1回の保存でも通知は何度も届く。続けて保存された分も、落ち着いてから1回だけ読む。
    private func schedule() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.refresh() }
        pending = work
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    /// 監視先を見直してから読む。逆の順では、読んでから監視するまでの間の保存を見落とす。
    private func refresh() {
        watch()
        let stamp = Stamp(url)
        seen = (stamp, watchFailure)
        guard delivered == nil || stamp != delivered?.stamp || watchFailure != delivered?.watchFailure else { return }
        let isLaunch = !hasRead
        hasRead = true
        let load = system.read(url, home)
        // 読んでいる間に書かれていたら、途中までの内容かもしれない。捨てて、落ち着いてから読み直す。
        guard Stamp(url) == stamp else { return schedule() }
        delivered = (stamp, watchFailure)
        continuation.yield(Update(load: load, isLaunch: isLaunch, watchFailure: watchFailure))
    }

    private func watch() {
        guard kernelQueue >= 0 else { return }
        // パスを調べてから監視するまでにフォルダやリンクが替わったら、替わったあとのパスでやり直す。
        for _ in 0..<5 {
            let targets = Self.targets(for: url)
            var next: [Watch] = []
            var failure: String?
            for target in targets {
                guard let id = FileID(path: target.path) else { continue }
                // 替わっていない監視先は開き直さない。読み取り権限を外されたファイルも、戻されたときに気づける。
                if let current = watches.first(where: { $0.target == target && $0.id == id }) {
                    next.append(current)
                    continue
                }
                let descriptor = system.open(target.path)
                guard descriptor >= 0 else {
                    let code = errno
                    // 読めない設定ファイルは、読み込みのエラーで知らせる。途中のフォルダは、読めなくても中のファイルを監視できる。
                    let optional = (code == EACCES || code == EPERM) && target.kind != .folder
                    if code != ENOENT, !optional { failure = String(cString: strerror(code)) }
                    continue
                }
                guard let opened = FileID(descriptor: descriptor) else { close(descriptor); continue }
                var event = kevent(ident: UInt(descriptor), filter: Int16(EVFILT_VNODE), flags: UInt16(EV_ADD | EV_CLEAR),
                                   fflags: target.kind.events, data: 0, udata: nil)
                guard system.register(kernelQueue, &event) >= 0 else {
                    failure = String(cString: strerror(errno))
                    close(descriptor)
                    continue
                }
                next.append(Watch(target: target, id: opened, descriptor: descriptor))
            }
            // 閉じると、そのファイルの監視も外れる。
            for old in watches where !next.contains(where: { $0.descriptor == old.descriptor }) { close(old.descriptor) }
            watches = next
            watchFailure = failure
            if Self.targets(for: url) == targets, next.allSatisfy({ FileID(path: $0.target.path) == $0.id }) { return }
        }
        // 切り替えが続いている。少し待ってから見直す。
        schedule()
    }

    struct Target: Equatable {
        enum Kind {
            /// 設定ファイルの実体。
            case file
            /// 設定ファイルかリンクのあるフォルダと、まだ無い次のフォルダを待つフォルダ。
            case folder
            /// 途中のフォルダ。中の変更は多いので受け取らず、フォルダ自身の移動と削除だけを待つ。
            case passage

            var events: UInt32 {
                let moved = UInt32(NOTE_DELETE | NOTE_RENAME | NOTE_REVOKE)
                return self == .passage ? moved : moved | UInt32(NOTE_WRITE | NOTE_EXTEND | NOTE_ATTRIB)
            }
        }

        let path: String
        var kind: Kind
    }

    private struct Watch {
        let target: Target
        let id: FileID
        let descriptor: Int32
    }

    private struct FileID: Equatable {
        private let device: dev_t
        private let inode: ino_t

        init?(path: String) {
            var status = stat()
            guard stat(path, &status) == 0 else { return nil }
            (device, inode) = (status.st_dev, status.st_ino)
        }

        init?(descriptor: Int32) {
            var status = stat()
            guard fstat(descriptor, &status) == 0 else { return nil }
            (device, inode) = (status.st_dev, status.st_ino)
        }
    }

    /// 設定ファイルの実体と、そこまでのフォルダ。途中のシンボリックリンクは、リンクのあるフォルダも加える。
    /// 途中のフォルダか設定ファイルが無ければ、できるのを待てるように、ある所までのフォルダを加える。
    static func targets(for url: URL) -> [Target] {
        var rest = Array(url.path.split(separator: "/").map(String.init).reversed())
        var folder = "/"
        var targets: [Target] = []
        var links = 0
        func add(_ path: String, _ kind: Target.Kind) {
            guard let known = targets.firstIndex(where: { $0.path == path }) else {
                targets.append(Target(path: path, kind: kind))
                return
            }
            if targets[known].kind == .passage { targets[known].kind = kind }
        }
        while let name = rest.popLast() {
            if name == "." { continue }
            if name == ".." { folder = (folder as NSString).deletingLastPathComponent; continue }
            let path = (folder as NSString).appendingPathComponent(name)
            var status = stat()
            guard lstat(path, &status) == 0 else { add(folder, .folder); break }
            if status.st_mode & S_IFMT == S_IFLNK {
                add(folder, .folder)
                links += 1
                guard links <= 32, let target = try? FileManager.default.destinationOfSymbolicLink(atPath: path) else { break }
                if target.hasPrefix("/") { folder = "/" }
                rest += target.split(separator: "/").map(String.init).reversed()
            } else if rest.isEmpty {
                add(folder, .folder)
                add(path, .file)
            } else {
                add(path, .passage)
                folder = path
            }
        }
        return targets
    }

    /// 設定ファイルが前に読んだものと同じかを、開かずに見分ける。
    private struct Stamp: Equatable {
        private var link: [Int64]
        private var file: [Int64]

        init(_ url: URL) {
            var status = stat()
            func values() -> [Int64] {
                [Int64(status.st_dev), Int64(bitPattern: status.st_ino), Int64(status.st_size), Int64(status.st_mode),
                 Int64(status.st_mtimespec.tv_sec), Int64(status.st_mtimespec.tv_nsec),
                 Int64(status.st_ctimespec.tv_sec), Int64(status.st_ctimespec.tv_nsec)]
            }
            link = lstat(url.path, &status) == 0 ? values() : []
            file = stat(url.path, &status) == 0 ? values() : []
        }
    }
}
