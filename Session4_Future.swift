// Session 4: A hand-written Future. Predict, then run.
// Run:  swift Session4_Future.swift
// Run one at a time by commenting out lines at the bottom.

import Foundation

// The Future. Small, but shaped like most hand-written ones.
final class Future<Value> {
    private var result: Result<Value, Error>?
    private var callbacks: [(Result<Value, Error>) -> Void] = []
    private let lock = NSLock()

    func observe(_ callback: @escaping (Result<Value, Error>) -> Void) {
        lock.lock()
        if let result {                  // already finished: call right away
            lock.unlock()
            callback(result)
            return
        }
        callbacks.append(callback)       // not finished: remember who's waiting
        lock.unlock()
    }

    func complete(_ newResult: Result<Value, Error>) {
        lock.lock()
        guard result == nil else { lock.unlock(); return }   // only the first one counts
        result = newResult
        let waiting = callbacks
        callbacks = []
        lock.unlock()
        waiting.forEach { $0(newResult) }  // tell everyone who was waiting
    }

    // Cancel style A: forget everyone who was waiting.
    func cancelByForgetting() {
        lock.lock()
        callbacks = []
        lock.unlock()
    }

    // Cancel style B: finish with an error.
    func cancelWithError() {
        complete(.failure(CancellationError()))
    }
}

extension Future {
    @discardableResult
    func onSuccess(_ handler: @escaping (Value) -> Void) -> Future {
        observe { if case .success(let value) = $0 { handler(value) } }
        return self
    }

    @discardableResult
    func onError(_ handler: @escaping (Error) -> Void) -> Future {
        observe { if case .failure(let error) = $0 { handler(error) } }
        return self
    }

    @discardableResult
    func always(_ handler: @escaping () -> Void) -> Future {
        observe { _ in handler() }
        return self
    }
}

// A fake network call: finishes after 0.5 seconds on a background thread.
func loadName() -> Future<String> {
    let future = Future<String>()
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.5) {
        future.complete(.success("Morgan"))
    }
    return future
}

// 1. We cancel right away. Does the spinner stop?
func exp1() async {
    print("   A: cancel by forgetting")
    let a = loadName()
    print("   spinner START")
    a.onSuccess { print("   got \($0)") }
     .onError { print("   error: \($0)") }
     .always { print("   spinner STOP") }
    a.cancelByForgetting()
    try? await Task.sleep(for: .seconds(1))
    print("   (one second later)\n")

    print("   B: cancel with an error")
    let b = loadName()
    print("   spinner START")
    b.onSuccess { print("   got \($0)") }
     .onError { print("   error: \($0)") }
     .always { print("   spinner STOP") }
    b.cancelWithError()
    try? await Task.sleep(for: .seconds(1))
}

// 2. Which thread does the callback run on?
extension Future {
    func onMain() -> Future<Value> {
        let next = Future<Value>()
        observe { result in
            DispatchQueue.main.async { next.complete(result) }
        }
        return next
    }
}

func exp2() async {
    let future = loadName()
    future.onSuccess { _ in
        print("   plain:   on main thread? \(Thread.isMainThread)")
    }
    try? await Task.sleep(for: .seconds(1))

    let mainFuture = loadName().onMain()
    mainFuture.onSuccess { _ in
        print("   onMain:  on main thread? \(Thread.isMainThread)")
    }
    try? await Task.sleep(for: .seconds(1))
}

// 3. The bridge: await a Future.
extension Future {
    func get() async throws -> Value {
        try await withCheckedThrowingContinuation { continuation in
            observe { result in
                continuation.resume(with: result)
            }
        }
    }
}

func exp3() async {
    let name = try? await loadName().get()
    print("   awaited: \(name ?? "nothing")\n")

    print("   now cancel by forgetting while someone awaits...")
    let future = loadName()
    Task {
        _ = try? await future.get() // 500
        print("   waiter woke up")
    }
    try? await Task.sleep(for: .milliseconds(100))
    future.cancelByForgetting() // cleared callbacks
    try? await Task.sleep(for: .seconds(1))
    print("   one second later")
}

//print("1"); await exp1()
//print("2"); await exp2()
print("3"); await exp3()
