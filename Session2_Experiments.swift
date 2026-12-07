// Session 2: five experiments. Predict the output, then run.
// Run:  swift Session2_Experiments.swift
// Run one at a time by commenting out lines at the bottom.

import Foundation

// 1. Does await block the thread?  (everything here is on the main thread)
@MainActor func exp1() async {
    let ticker = Task {
        for i in 1...3 {
            print("   tick \(i)")
            try? await Task.sleep(for: .milliseconds(200))
        }
    }
    print("   before")
    try? await Task.sleep(for: .milliseconds(100))      // A: await
    // sleep(1)                                  // B: block. Swap with the line above.
    print("   after")
    await ticker.value
}

// 2. 200 tasks. How many threads?
func threadID() -> UInt32 { pthread_mach_thread_np(pthread_self()) }

func exp2() async {
    let threads = await withTaskGroup(of: UInt32.self) { group in
        for _ in 1...200 {
            group.addTask {
                try? await Task.sleep(for: .milliseconds(50))
                return threadID()
            }
        }
        var seen = Set<UInt32>()
        for await id in group { seen.insert(id) }
        return seen
    }
    print("   200 tasks ran on \(threads.count) threads")
}

// 3. Five callers ask for the same profile. How many fetches?
@MainActor final class ProfileCache {
//    var names: [String: String] = [:]
    var inFlight: [String: Task<String, Never>] = [:]
    var fetches = 0

    func name(id: String) async -> String {
//        if let hit = names[id] { return hit }
        if let task = inFlight[id] {
            return await task.value
        }
        fetches += 1
        let task = Task {
            try? await Task.sleep(for: .milliseconds(200))
            return "Morgan"
        }
        inFlight[id] = task
        return await task.value
//        try? await Task.sleep(for: .milliseconds(200))   // the "network call"
//        names[id] = "Morgan"
//        return "Morgan"
    }
}

@MainActor func exp3() async {
    let cache = ProfileCache()
    await withTaskGroup(of: Void.self) { group in
        for _ in 1...5 {
            group.addTask { _ = await cache.name(id: "1") }
        }
    }
    print("   5 callers, \(cache.fetches) fetches")
}

// 4. Cancel halfway. Does defer run? Does "finished" print?
func slowWork() async throws {
    defer { print("   defer 1 ran") }
    defer { print("   defer 2 ran") }
    defer { print("   defer 3 ran") }
    defer { print("   defer 4 ran") }
    print("   started")
    try await Task.sleep(for: .seconds(1))
    print("   finished")
}

func exp4() async {
    let task = Task { try await slowWork() }
//    await task
    try? await Task.sleep(for: .milliseconds(300))
//    task.cancel()                                // comment this out and run again
    print("   result: \(await task.result)")
}

// 5. Bridge: give an old callback API an async face.
func oldLoadName(completion: @escaping (String) -> Void) {
    DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) { completion("Morgan") }
}

func loadName() async -> String {
    await withCheckedContinuation { continuation in
        oldLoadName { name in continuation.resume(returning: name) }
    }
}

func exp5_old(completion: @escaping (String) -> Void) {
    oldLoadName{ name in
        completion(name)
    }
}

func exp5() async {
    
    let name = await loadName()
    print("   got \(name)")
}

//print("1"); await exp1()
//print("2"); await exp2()
//print("3"); await exp3()
//print("4"); await exp4()
print("5"); await exp5()
