// Session 3: Actors. Predict, then run.
// Run:  swift Session3_Actors.swift
// Run one at a time by commenting out lines at the bottom.

import Foundation

// 0. Warm-up: we cancel after 3 pancakes. How many get made?
func flipPancakes() async {
    for i in 1...10 {
        try? await Task.sleep(for: .milliseconds(200))
        if Task.isCancelled {
//            print("CANCELLED!")
            return
        }
        print("   pancake \(i)")
    }
    print("   all 10 pancakes done")
}

func warmUp() async {
    let cook = Task { await flipPancakes() }
    try? await Task.sleep(for: .milliseconds(700))
    cook.cancel()
    print("   CANCEL!")
    await cook.value
}

// 1. Ten tasks each add 1 a hundred thousand times. What's the total?
final class UnsafeCounter {
    var count = 0
    func increment() { count += 1 }
}

func exp1() async {
    let counter = UnsafeCounter()
    await withTaskGroup(of: Void.self) { group in
        for _ in 1...10 {
            group.addTask {
                for _ in 1...100_000 {
                    counter.increment()
                }
            }
        }
    }
    print("   class: expected 1000000, got \(counter.count)")
}

// 2. Same thing, but `class` becomes `actor`.
actor SafeCounter {
    var count = 0
    func increment() { count += 1 }
}

func exp2() async {
    let counter = SafeCounter()
    await withTaskGroup(of: Void.self) { group in
        for _ in 1...10 {
            group.addTask {
                for _ in 1...100_000 {
                    await counter.increment()
                }
            }
        }
    }
    print("   actor: expected 1000000, got \(await counter.count)")
}

// 3. Last session's cache, now an actor. Five callers. How many fetches?
actor ProfileCache {
    var names: [String: String] = [:]
    var fetches = 0

    func name(id: String) async -> String {
        if let hit = names[id] { return hit }
        fetches += 1
        try? await Task.sleep(for: .milliseconds(200))   // the "network call"
        names[id] = "Morgan"
        return "Morgan"
    }
}

func exp3() async {
    let cache = FixedProfileCache()
    await withTaskGroup(of: Void.self) { group in
        for _ in 1...5 {
            group.addTask {
                _ = await cache.name(id: "1")
            }
        }
    }
    print("   actor cache: 5 callers, \(cache.fetches) fetches")
}

// 3b. The fix: register the work before any await.
final class FixedProfileCache {
    var inFlight: [String: Task<String, Never>] = [:]
    var fetches = 0

    func name(id: String) async -> String {
        print("name 1")
        if let task = inFlight[id] { return await task.value }
        print("name 2")
        fetches += 1
        let task = Task {
            try? await Task.sleep(for: .milliseconds(200))
            return "Morgan"
        }
        inFlight[id] = task
        return await task.value
    }
}

//print("0"); await warmUp()
//print("1"); await exp1()
//print("2"); await exp2()
print("3"); await exp3()
