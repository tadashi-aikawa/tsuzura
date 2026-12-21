import Foundation
import Testing
@testable import Tsuzura
@testable import TsuzuraCore

// 2段目のレビューの1・2周目の1と5: 描画差分の画像は、文書ごとに数と大きさを決め、同時に読む数を抑える。
// 合計の大きさは読む前に確保し、文書か世代が替わったら待っている読み込みも取り消す。
@MainActor
struct GitImageLoaderTests {
    private func request(_ path: String, document: Int = 0, generation: Int = 0,
                         side: String = "new") throws -> GitImageRequest {
        try #require(GitImageRequest(URL(string: "tsuzura-git-image://d\(document)-\(generation)-\(side)/\(path)")!))
    }

    private func location(_ size: Int) -> GitImageLocation {
        GitImageLocation(source: .work("x.png"), size: size)
    }

    @MainActor final class Reads {
        var located = 0
        var read = 0
        var bytes = 0
    }

    /// 大きさ `size` の画像を、探して読む。読んだ数と量を数える。
    private func load(_ loader: GitImageLoader, _ request: GitImageRequest, size: Int = 1, reads: Reads,
                      delay: Duration? = nil) async -> Data? {
        await loader.load(request, locate: {
            reads.located += 1
            return self.location(size)
        }, read: { location in
            reads.read += 1
            reads.bytes += location.size
            if let delay { try? await Task.sleep(for: delay) }
            return Data(count: location.size)
        })
    }

    @Test func sameRequestIsReadOnceAndDocumentStopsAtTheImageCount() async throws {
        let loader = GitImageLoader()
        let reads = Reads()
        // 同じ版とパスは1本にまとめる。新旧は別の要求。
        let a = try request("a.png")
        let first = Task { @MainActor in await load(loader, a, reads: reads, delay: .milliseconds(20)) }
        await Task.yield()
        let second = Task { @MainActor in await load(loader, a, reads: reads) }
        #expect(await [first.value, second.value] == [Data(count: 1), Data(count: 1)])
        #expect(reads.read == 1)
        #expect(await load(loader, try request("a.png", side: "old"), reads: reads) != nil)
        #expect(reads.read == 2)
        for index in 2..<GitImageLoader.documentImages {
            #expect(await load(loader, try request("i\(index).png"), reads: reads) != nil)
        }
        #expect(reads.read == GitImageLoader.documentImages)
        // 65件目は探しもしない。読んだ要求はまとめた結果を返す。
        let located = reads.located
        #expect(await load(loader, try request("over.png"), reads: reads) == nil)
        #expect(reads.located == located && reads.read == GitImageLoader.documentImages)
        #expect(await load(loader, a, reads: reads) != nil)
        // 文書が替わると数え直す。前の文書の要求は受けない。
        loader.begin(1)
        #expect(await load(loader, try request("over.png", document: 1), reads: reads) != nil)
        #expect(await load(loader, try request("late.png"), reads: reads) == nil)
    }

    // 2周目の1: 合計8 MiBは読む量そのものの上限。大きさを知ってから、足りなければ読まない。
    @Test func totalBytesAreReservedBeforeReading() async throws {
        let loader = GitImageLoader()
        let reads = Reads()
        let blob = 512 << 10
        for index in 0..<GitImageLoader.documentImages {
            _ = await load(loader, try request("big\(index).png"), size: blob, reads: reads)
        }
        // 512 KiB×64件でも、読むのは16件の8 MiBまで。
        #expect(reads.read == GitImageLoader.documentBytes / blob)
        #expect(reads.bytes == GitImageLoader.documentBytes)
        #expect(reads.located == GitImageLoader.documentImages)
        #expect(loader.reservedBytes == GitImageLoader.documentBytes)
    }

    // 2周目の1: 片側の世代を進めても、もう一方の側の使用量は引き継ぐ。
    @Test func advancingOneSideKeepsTheOtherSidesBytes() async throws {
        let loader = GitImageLoader()
        let reads = Reads()
        let half = GitImageLoader.documentBytes / 2
        #expect(await load(loader, try request("a.png", side: "old"), size: half, reads: reads) != nil)
        #expect(await load(loader, try request("b.png"), size: half, reads: reads) != nil)
        #expect(loader.advance(.new) == 1)
        #expect(loader.reservedBytes == half)
        // 新しい側は0から数え直すが、旧側の4 MiBと合わせて8 MiBまで。
        #expect(await load(loader, try request("c.png", generation: 1), size: half, reads: reads) != nil)
        #expect(await load(loader, try request("d.png", generation: 1), size: 1, reads: reads) == nil)
        #expect(reads.bytes == half * 3)
        // 前の世代の要求は受けない。
        #expect(await load(loader, try request("e.png"), reads: reads) == nil)
    }

    // 読めなかった分と小さかった分は戻す。
    @Test func unusedReservationIsReturned() async throws {
        let loader = GitImageLoader()
        let size = GitImageLoader.documentBytes
        let failed = await loader.load(try request("a.png"), locate: { self.location(size) }, read: { _ in nil })
        #expect(failed == nil && loader.reservedBytes == 0)
        let small = await loader.load(try request("b.png"), locate: { self.location(size) }, read: { _ in Data(count: 10) })
        #expect(small?.count == 10 && loader.reservedBytes == 10)
    }

    @Test func readsAtMostFourImagesAtOnce() async throws {
        @MainActor final class Counter {
            var running = 0
            var peak = 0
        }
        let loader = GitImageLoader()
        let counter = Counter()
        let requests = try (0..<12).map { try request("p\($0).png") }
        let tasks = requests.map { request in
            Task { @MainActor in
                await loader.load(request, locate: { self.location(1) }, read: { _ in
                    counter.running += 1
                    counter.peak = max(counter.peak, counter.running)
                    try? await Task.sleep(for: .milliseconds(20))
                    counter.running -= 1
                    return Data([1])
                })
            }
        }
        for task in tasks { _ = await task.value }
        #expect(counter.peak == GitImageLoader.concurrency)
    }

    // 2周目の5: 文書が替わったら、順番を待っている読み込みは探しも読みもせずに戻る。
    // 読んでいる途中の読み込みは取り消し、読み終えても渡さない。
    @Test func changingTheDocumentCancelsWaitingAndRunningLoads() async throws {
        @MainActor final class Probe {
            var started = 0
            var cancelled = 0
            var located: [String] = []
        }
        let loader = GitImageLoader()
        let probe = Probe()
        let requests = try (0..<8).map { try request("w\($0).png") }
        let tasks = requests.map { request in
            Task { @MainActor in
                await loader.load(request, locate: {
                    probe.located.append(request.candidates[0])
                    return self.location(1)
                }, read: { _ in
                    probe.started += 1
                    try? await Task.sleep(for: .seconds(5))
                    if Task.isCancelled { probe.cancelled += 1 }
                    return Data([1])
                })
            }
        }
        while probe.started < GitImageLoader.concurrency { await Task.yield() }
        // 画像の無い文書やソース差分へ移った。
        loader.begin(1)
        var results: [Data?] = []
        for task in tasks { results.append(await task.value) }
        #expect(results.allSatisfy { $0 == nil })
        #expect(probe.located.count == GitImageLoader.concurrency && probe.started == GitImageLoader.concurrency)
        #expect(probe.cancelled == GitImageLoader.concurrency)
        // 枠は返っている。次の文書は待たずに読める。
        let reads = Reads()
        let next = try (0..<GitImageLoader.concurrency).map { try request("n\($0).png", document: 1) }
        for request in next { #expect(await load(loader, request, reads: reads) != nil) }
    }

    // 3周目の3: Gitビューを閉じたら、同じ文書のままでも、待っている読み込みと読んでいる途中の読み込みを取り消す。
    @Test func stoppingCancelsWaitingAndRunningLoadsOfTheSameDocument() async throws {
        @MainActor final class Probe {
            var started = 0
            var cancelled = 0
            var located = 0
        }
        let loader = GitImageLoader()
        let probe = Probe()
        let requests = try (0..<8).map { try request("s\($0).png") }
        let tasks = requests.map { request in
            Task { @MainActor in
                await loader.load(request, locate: {
                    probe.located += 1
                    return self.location(1)
                }, read: { _ in
                    probe.started += 1
                    try? await Task.sleep(for: .seconds(5))
                    if Task.isCancelled { probe.cancelled += 1 }
                    return Data([1])
                })
            }
        }
        while probe.started < GitImageLoader.concurrency { await Task.yield() }
        loader.stop()
        var results: [Data?] = []
        for task in tasks { results.append(await task.value) }
        #expect(results.allSatisfy { $0 == nil })
        // 待っていた4件は探しもしない。読んでいた4件は取り消され、確保した大きさは残らない。
        #expect(probe.located == GitImageLoader.concurrency && probe.started == GitImageLoader.concurrency)
        #expect(probe.cancelled == GitImageLoader.concurrency)
        #expect(loader.reservedBytes == 0)
        // 閉じる前の世代の要求は受けない。表示し直すときの世代の要求は、待たずに読める。
        let reads = Reads()
        #expect(await load(loader, try request("s0.png"), reads: reads) == nil)
        #expect(loader.generation(.old) == 1 && loader.generation(.new) == 1)
        let again = try (0..<GitImageLoader.concurrency).map { try request("s\($0).png", generation: 1) }
        for request in again { #expect(await load(loader, request, reads: reads) != nil) }
    }

    @Test func requestFromAnotherGenerationIsNotPassed() async throws {
        @MainActor final class Gate {
            var started = false
            var opened = false
        }
        let loader = GitImageLoader()
        let reads = Reads()
        let gate = Gate()
        let first = try request("a.png")
        // 読んでいる間に世代が進んだら、読み終えても渡さない。
        // 読み始めたのを見てから世代を進め、そのあとで読み終える。
        // 待ち時間で順番を決めると、CIのランナーが混んだときに読み終えるほうが先になる。
        let stale = Task { @MainActor in
            await loader.load(first, locate: { self.location(1) }, read: { location in
                gate.started = true
                while !gate.opened { await Task.yield() }
                return Data(count: location.size)
            })
        }
        while !gate.started { await Task.yield() }
        loader.advance(.new)
        #expect(await load(loader, try request("b.png", generation: 1), reads: reads) != nil)
        gate.opened = true
        #expect(await stale.value == nil)
    }
}
