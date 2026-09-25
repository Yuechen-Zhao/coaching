//
//  Session1_Concurrency.swift
//  From Callbacks to Future to async/await
//
//  HOW TO RUN
//  ----------
//  Option A (Playground):  paste the whole file into a blank iOS or macOS Playground,
//                          uncomment the PlaygroundSupport lines at the very bottom.
//  Option B (Terminal):    save as Session1_Concurrency.swift, then run
//                              swift Session1_Concurrency.swift
//  Option C (Xcode app):   drop into any project, call runAllDemos() from somewhere.
//
//  NOTE: this file is written for Swift 5 language mode on purpose. The cache demo in
//  Part 4 contains a deliberate data race, which Swift 6 strict concurrency would
//  refuse to compile. That refusal is the punchline of session 4.
//

import Foundation

// ============================================================================
// PART 0 — Setup: models, a fake UI, and a fake callback-based network layer
// ============================================================================

struct Profile {
    let id: String
    let name: String
    let photoIDs: [String]
}

struct Photo {
    let id: String
}

struct Prompt {
    let question: String
    let answer: String
}

enum DemoError: Error {
    case notFound
}

/// Stands in for a view controller. Prints instead of touching real UI.
final class FakeUI {
    func spinnerStart() { print("   [UI] spinner START") }
    func spinnerStop()  { print("   [UI] spinner STOP") }

    func render(_ profile: Profile, _ photos: [Photo]) {
        print("   [UI] rendered \(profile.name) with \(photos.count) photos")
    }

    func render(_ profile: Profile, _ photos: [Photo], _ prompts: [Prompt]) {
        print("   [UI] rendered \(profile.name), \(photos.count) photos, \(prompts.count) prompts")
    }

    func show(_ error: Error) {
        print("   [UI] error: \(error)")
    }
}

let ui = FakeUI()

/// Tiny helper so we can see which thread we are on.
func threadLabel() -> String {
    if Thread.isMainThread { return "main" }
    let id = abs(ObjectIdentifier(Thread.current).hashValue) % 1000
    return "bg-\(id)"
}

/// The legacy network layer. Callback-based, like most code written before 2021.
enum LegacyNetwork {

    static func fetchProfile(id: String,
                             completion: @escaping (Result<Profile, Error>) -> Void) {
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) {
            let profile = Profile(id: id, name: "Morgan", photoIDs: ["p1", "p2", "p3"])
            completion(.success(profile))
        }
    }

    static func fetchPhotos(_ ids: [String],
                            completion: @escaping (Result<[Photo], Error>) -> Void) {
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) {
            completion(.success(ids.map(Photo.init(id:))))
        }
    }

    static func fetchPrompts(id: String,
                             completion: @escaping (Result<[Prompt], Error>) -> Void) {
        DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) {
            completion(.success([Prompt(question: "A life goal of mine", answer: "ship it")]))
        }
    }
}


// ============================================================================
// PART 1 — The callback version
//
// TALKING POINTS
//   1. spinnerStop() appears on every exit path. Add a fourth path next week,
//      forget one, and the spinner spins forever.
//   2. Nothing in the type system says completion is called, or called once.
//      Forget to call it and this function silently never finishes.
//   3. What thread is the inner closure on? You cannot tell by reading this.
//      You have to go read the implementation of fetchProfile.
// ============================================================================

func showProfile_callbacks(id: String, done: @escaping () -> Void) {
    ui.spinnerStart()

    LegacyNetwork.fetchProfile(id: id) { result in
        switch result {
        case .failure(let error):
            ui.spinnerStop()          // exit path 1
            ui.show(error)
            done()

        case .success(let profile):
            print("   (callback came back on \(threadLabel()))")

            LegacyNetwork.fetchPhotos(profile.photoIDs) { photoResult in
                ui.spinnerStop()      // exit path 2 (and 3, inside the switch)

                switch photoResult {
                case .failure(let error):
                    ui.show(error)
                case .success(let photos):
                    ui.render(profile, photos)
                }
                done()
            }
        }
    }
}


// ============================================================================
// PART 2 — A homegrown Future, and the .always chain
//
// This is a minimal version of the kind of Future type most teams wrote
// before async/await existed. Yours is probably shaped like this.
// ============================================================================

class Future<Value> {

    typealias Completion = (Result<Value, Error>) -> Void

    private var result: Result<Value, Error>?
    private var callbacks: [Completion] = []
    private let lock = NSLock()

    /// Register interest in the eventual result. Fires immediately if we already have it.
    func observe(_ callback: @escaping Completion) {
        lock.lock()
        if let existing = result {
            lock.unlock()
            callback(existing)
            return
        }
        callbacks.append(callback)
        lock.unlock()
    }

    fileprivate func complete(with newResult: Result<Value, Error>) {
        lock.lock()
        guard result == nil else {      // only the first completion counts
            lock.unlock()
            return
        }
        result = newResult
        let pending = callbacks
        callbacks = []
        lock.unlock()

        pending.forEach { $0(newResult) }
    }
}

/// The write end of a Future.
final class Promise<Value>: Future<Value> {
    func resolve(_ value: Value) { complete(with: .success(value)) }
    func reject(_ error: Error)  { complete(with: .failure(error)) }
}

extension Future {

    /// Value in, value out. Future<A> + (A) -> B  ==>  Future<B>
    func map<T>(_ transform: @escaping (Value) throws -> T) -> Future<T> {
        let promise = Promise<T>()
        observe { result in
            switch result {
            case .success(let value):
                do { promise.resolve(try transform(value)) }
                catch { promise.reject(error) }
            case .failure(let error):
                promise.reject(error)
            }
        }
        return promise
    }

    /// Value in, ANOTHER async operation out. Future<A> + (A) -> Future<B>  ==>  Future<B>
    /// Without flatMap you would get Future<Future<B>>, nested and useless.
    func flatMap<T>(_ transform: @escaping (Value) -> Future<T>) -> Future<T> {
        let promise = Promise<T>()
        observe { result in
            switch result {
            case .success(let value):
                transform(value).observe { inner in
                    switch inner {
                    case .success(let next): promise.resolve(next)
                    case .failure(let error): promise.reject(error)
                    }
                }
            case .failure(let error):
                promise.reject(error)
            }
        }
        return promise
    }

    @discardableResult
    func onSuccess(_ handler: @escaping (Value) -> Void) -> Future<Value> {
        observe { if case .success(let value) = $0 { handler(value) } }
        return self
    }

    @discardableResult
    func onError(_ handler: @escaping (Error) -> Void) -> Future<Value> {
        observe { if case .failure(let error) = $0 { handler(error) } }
        return self
    }

    /// The pattern Morgan asked about. Runs once, whatever happened.
    /// This is the Future world's answer to `finally`.
    @discardableResult
    func always(_ handler: @escaping () -> Void) -> Future<Value> {
        observe { _ in handler() }
        return self
    }
}

// Future-flavored wrappers around the legacy network layer.
enum FutureNetwork {

    static func profile(id: String) -> Future<Profile> {
        let promise = Promise<Profile>()
        LegacyNetwork.fetchProfile(id: id) { promise.complete(with: $0) }
        return promise
    }

    static func photos(_ ids: [String]) -> Future<[Photo]> {
        let promise = Promise<[Photo]>()
        LegacyNetwork.fetchPhotos(ids) { promise.complete(with: $0) }
        return promise
    }
}

// ----------------------------------------------------------------------------
// TALKING POINTS for the chain below
//
//   WHAT IT FIXED
//     .always collapsed the scattered cleanup into exactly one place.
//
//   WHAT IT DID NOT FIX
//     - Cancellation. Once this starts, what stops it? You need a separate
//       token you have to remember to hold and remember to cancel. And whether
//       .always fires on cancellation depends entirely on the implementation
//       above. Go check yours. People assume it behaves like `finally`. Often
//       it does not.
//     - Control flow. This reads well because it is a straight line. Add an
//       if/else, a retry, or a loop over pages, and you get chains nested
//       inside chains.
//     - Scope. Look at the `.map { (profile, $0) }` below. It exists ONLY to
//       smuggle `profile` past the flatMap, because after flatMap the profile
//       is out of scope. In the async/await version, profile is just a local
//       variable that stays in scope. Small thing, adds up across a codebase.
// ----------------------------------------------------------------------------

@discardableResult
func showProfile_futures(id: String, done: @escaping () -> Void) -> Future<(Profile, [Photo])> {
    ui.spinnerStart()

    return FutureNetwork.profile(id: id)
        .flatMap { profile in
            FutureNetwork.photos(profile.photoIDs).map { (profile, $0) }
        }
        .onSuccess { profile, photos in ui.render(profile, photos) }
        .onError   { ui.show($0) }
        .always    { ui.spinnerStop(); done() }
}


// ============================================================================
// PART 3 — The async/await version
//
// THREE MAPPINGS
//   .always  ->  defer      (a language guarantee, not a library behavior)
//   .onError ->  do/catch   (plain `throws`, no Result to unwrap at every layer)
//   parallel ->  async let  (no zip, no combineLatest)
//
// And the thing to actually notice: this reads like ordinary sequential code.
// Local variables stay in scope. You can put an `if` in the middle. You can
// put it in a `for` loop. Nothing about the structure fights you.
// ============================================================================

enum ModernNetwork {

    static func profile(id: String) async throws -> Profile {
        try await Task.sleep(nanoseconds: 200_000_000)
        return Profile(id: id, name: "Morgan", photoIDs: ["p1", "p2", "p3"])
    }

    static func photos(_ ids: [String]) async throws -> [Photo] {
        try await Task.sleep(nanoseconds: 200_000_000)
        return ids.map(Photo.init(id:))
    }

    static func prompts(id: String) async throws -> [Prompt] {
        try await Task.sleep(nanoseconds: 200_000_000)
        return [Prompt(question: "A life goal of mine", answer: "ship it")]
    }
}

@MainActor
func showProfile_async(id: String) async {
    ui.spinnerStart()
    defer { ui.spinnerStop() }          // <-- this is your .always, but stronger

    do {
        let profile = try await ModernNetwork.profile(id: id)

        // These two run AT THE SAME TIME. They are child tasks: if the
        // enclosing task is cancelled, both are cancelled automatically,
        // and you did not write a line of code to make that happen.
        async let photos  = ModernNetwork.photos(profile.photoIDs)
        async let prompts = ModernNetwork.prompts(id: id)

        ui.render(profile, try await photos, try await prompts)
    } catch {
        ui.show(error)
    }
}


// ============================================================================
// PART 4 — What actually happens at an await
//
// THE ONE SENTENCE: await does not block a thread.
//
// The compiler chops the function in half at the await. Everything before it
// runs, then the rest is packaged up as a continuation and set aside. The
// thread is released immediately and goes off to do other work. When the
// result arrives, the saved continuation is scheduled and the rest runs,
// possibly on a different thread than it started on.
//
// Coffee shop: you order, you take a buzzer, you sit down, the barista serves
// other people. The barista was never blocked on you.
// ============================================================================

// ---------- 4a. A Task is not a Thread ----------
//
// All async code runs on a cooperative thread pool roughly as wide as you have
// CPU cores. Spawn a thousand tasks, you do NOT get a thousand threads.
//
// The corollary is the trap: anything genuinely blocking inside an async
// function (a synchronous file read, a semaphore wait, Thread.sleep) takes one
// of those very few threads out of commission while it sits there doing
// nothing. That is how people deadlock an app mid-migration.

func demo_threadHopping() async {
    print("   before await: \(threadLabel())")
    try? await Task.sleep(nanoseconds: 100_000_000)
    print("   after await:  \(threadLabel())   <- may well be a different thread")
}

func demo_manyTasksFewThreads() async {
    await withTaskGroup(of: String.self) { group in
        for _ in 0..<200 {
            group.addTask {
                try? await Task.sleep(nanoseconds: 50_000_000)
                return threadLabel()
            }
        }

        var seen = Set<String>()
        for await label in group { seen.insert(label) }
        print("   200 tasks ran on \(seen.count) distinct threads")
    }
}

// ---------- 4b. Reentrancy: the bug that actually bites ----------
//
// Because the thread is released at the await, other code runs while you are
// suspended. Including this exact function, called again, with the same id.
//
// Two callers arrive together. Both check the cache, both miss, both suspend
// at the fetch. Now there are two network requests for the same thing, and
// both write to the cache on the way out.
//
// THE STICKY NOTE RULE:
//   Any assumption you made before an await might be false after it.
//   If you checked something, then awaited, you may need to check it again.
//
// This is exactly the problem actors are built to reason about, and exactly
// the problem actors do NOT fully solve on their own. That is session 3.

final class UnsafeProfileCache {
    private var storage: [String: Profile] = [:]
    private(set) var fetchCount = 0

    func profile(for id: String) async throws -> Profile {
        if let cached = storage[id] {
            return cached
        }

        fetchCount += 1
        let fetched = try await ModernNetwork.profile(id: id)   // <-- SUSPENDS HERE
        storage[id] = fetched                                    // <-- world has moved on
        return fetched
    }
}

func demo_reentrancy() async {
    let cache = UnsafeProfileCache()

    // Five callers ask for the same profile at the same moment.
    await withTaskGroup(of: Void.self) { group in
        for _ in 0..<5 {
            group.addTask { _ = try? await cache.profile(for: "morgan") }
        }
    }

    print("   expected 1 network fetch, actually made \(cache.fetchCount)")
    print("   (and `storage` was written from 5 places with no protection at all)")
}

// ---------- 4c. Cancellation is cooperative, and defer still runs ----------
//
// Calling cancel() does NOT stop your code. It sets a flag. You are responsible
// for noticing, via Task.isCancelled or try Task.checkCancellation(). Most
// built-in async APIs (URLSession, Task.sleep) already check and throw
// CancellationError for you.
//
// And because it THROWS, it unwinds the scope, which means your defer runs.
// That is why defer beats .always. Remember how we could not easily answer
// whether the Future chain's always block fires on cancellation? Here there is
// nothing to wonder about.

func slowWork() async throws {
    print("   work started")
    defer { print("   defer ran  <- your .always, guaranteed, even on cancellation") }

    try await Task.sleep(nanoseconds: 3_000_000_000)
    print("   this line is never reached")
}

func demo_cancellation() async {
    let task = Task {
        do { try await slowWork() }
        catch { print("   caught: \(type(of: error))") }
    }

    try? await Task.sleep(nanoseconds: 300_000_000)
    print("   cancelling...")
    task.cancel()
    _ = await task.value
}


// ============================================================================
// PART 5 — The bridge: migrating without rewriting
//
// You are not going to rewrite the codebase. Continuations are the official
// bridge from any callback-based API into async/await.
//
// THE ONE ABSOLUTE RULE: resume exactly once.
//   Resume twice  -> crash.
//   Never resume  -> that task hangs forever.
// Use the CHECKED version, not the unsafe one. Checked tells you at runtime
// when you have broken the rule. The performance difference is not worth the
// debugging time you would lose.
//
// STRATEGY, which matters more than the syntax:
//   Migrate from the LEAVES UPWARD, not top down.
//   Wrap your lowest-level APIs first (networking, storage, the things with no
//   dependencies of their own). Your existing Future chains call those and keep
//   working exactly as they are. Then convert call sites one at a time as you
//   naturally touch them.
//   Top-down leaves you writing bridges in the OTHER direction, which is much
//   uglier. Leaves-up means every intermediate state is a working app.
// ============================================================================

func bridgedProfile(id: String) async throws -> Profile {
    try await withCheckedThrowingContinuation { continuation in
        LegacyNetwork.fetchProfile(id: id) { result in
            continuation.resume(with: result)       // exactly once
        }
    }
}

// If you want cancellation to travel through the bridge, wrap it one more layer.
// Sketch, since our fake network has nothing to cancel:
//
//   func bridgedProfile(id: String) async throws -> Profile {
//       let request = ProfileRequest(id: id)
//       return try await withTaskCancellationHandler {
//           try await withCheckedThrowingContinuation { continuation in
//               request.start { continuation.resume(with: $0) }
//           }
//       } onCancel: {
//           request.cancel()
//       }
//   }

func demo_bridge() async {
    do {
        let profile = try await bridgedProfile(id: "morgan")
        print("   bridged a 2015-era callback API into await: got \(profile.name)")
    } catch {
        print("   error: \(error)")
    }
}


// ============================================================================
// RUNNER
// ============================================================================

func runAllDemos() async {
    print("\n=== PART 1: callbacks ===")
    await withCheckedContinuation { continuation in
        showProfile_callbacks(id: "morgan") { continuation.resume() }
    }

    print("\n=== PART 2: Future chain with .always ===")
    await withCheckedContinuation { continuation in
        showProfile_futures(id: "morgan") { continuation.resume() }
    }

    print("\n=== PART 3: async/await ===")
    await showProfile_async(id: "morgan")

    print("\n=== PART 4a: thread hopping across an await ===")
    await demo_threadHopping()

    print("\n=== PART 4a: many tasks, few threads ===")
    await demo_manyTasksFewThreads()

    print("\n=== PART 4b: reentrancy, the duplicate-fetch bug ===")
    await demo_reentrancy()

    print("\n=== PART 4c: cancellation, and defer still running ===")
    await demo_cancellation()

    print("\n=== PART 5: bridging a callback API ===")
    await demo_bridge()

    print("\n=== done ===\n")
}

// --- For Playgrounds, uncomment these two lines: ---
// import PlaygroundSupport
// PlaygroundPage.current.needsIndefiniteExecution = true

// --- Works everywhere: ---
let finished = DispatchSemaphore(value: 0)
Task {
    await runAllDemos()
    finished.signal()
}
finished.wait()
