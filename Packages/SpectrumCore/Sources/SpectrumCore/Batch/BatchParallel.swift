import Dispatch
import Foundation

/// Runs a batch's spectra on several cores.
///
/// A recipe run on one spectrum (``RecipeRunner``) is a pure function of its inputs,
/// so spectra can run side by side and still give the results a one-at-a-time run
/// gives. Results come back in the order of the inputs, whatever order they finish in.
public enum BatchParallel {
    /// The cores this machine can run on, at least 1.
    public static var availableWorkers: Int {
        max(1, ProcessInfo.processInfo.activeProcessorCount)
    }

    /// The workers a run of `count` items uses when asked for `requested` (nil: all
    /// cores): never more than the items, never fewer than 1.
    public static func workers(for count: Int, requested: Int? = nil) -> Int {
        max(1, min(requested ?? availableWorkers, count))
    }

    /// `transform` of every input, in the inputs' order, run on up to `workers`
    /// threads at once (nil: one per core). With one worker it runs on the calling
    /// thread, in order.
    ///
    /// `transform` runs on several threads at the same time, so it must only read
    /// what it shares. It blocks the caller until every input is done; `shouldStop`
    /// is asked before each input, and once it says yes the inputs not yet started
    /// are skipped and come back nil (inputs already running finish).
    /// The worker threads are not part of the calling task: a caller that can be
    /// cancelled uses ``mapTasks(_:workers:_:)``.
    public static func map<Input, Output>(
        _ inputs: [Input],
        workers requested: Int? = nil,
        shouldStop: @escaping () -> Bool = { false },
        _ transform: @escaping (Input) -> Output
    ) -> [Output?] {
        let count = inputs.count
        let workers = workers(for: count, requested: requested)
        guard workers > 1 else {
            return inputs.map { shouldStop() ? nil : transform($0) }
        }
        let run = Run(inputs: inputs, transform: transform, shouldStop: shouldStop)
        DispatchQueue.concurrentPerform(iterations: workers) { _ in run.work() }
        return run.outputs
    }

    /// ``map(_:workers:shouldStop:_:)`` for a caller that can be cancelled: the
    /// workers are child tasks of the calling task, so cancelling it reaches them.
    ///
    /// The threads `map` runs on belong to no task, so `Task.isCancelled` there is
    /// always false and a stopped run would finish every spectrum it had started.
    /// Here `transform` runs inside a child task: once the caller is cancelled the
    /// inputs not yet started are skipped and come back nil, and the checks of
    /// `Task.isCancelled` inside `transform` (``RecipeRunner``, the fitter, the
    /// iterative baselines) cut the running ones short.
    public static func mapTasks<Input: Sendable, Output: Sendable>(
        _ inputs: [Input],
        workers requested: Int? = nil,
        _ transform: @escaping @Sendable (Input) -> Output
    ) async -> [Output?] {
        let workers = workers(for: inputs.count, requested: requested)
        // Asked on the worker's own thread, so it reads the child task's state.
        let run = Run(inputs: inputs, transform: transform, shouldStop: { Task.isCancelled })
        await withTaskGroup(of: Void.self) { group in
            for _ in 0 ..< workers { group.addTask { run.work() } }
        }
        return run.outputs
    }

    /// One parallel run: the inputs, the next index to hand out and the outputs.
    /// The lock guards the index and the outputs; `transform` runs outside it.
    private final class Run<Input, Output>: @unchecked Sendable {
        private let lock = NSLock()
        private var next = 0
        private let inputs: [Input]
        private let transform: (Input) -> Output
        private let shouldStop: () -> Bool
        private var results: [Output?]

        init(inputs: [Input], transform: @escaping (Input) -> Output, shouldStop: @escaping () -> Bool) {
            self.inputs = inputs
            self.transform = transform
            self.shouldStop = shouldStop
            results = Array(repeating: nil, count: inputs.count)
        }

        var outputs: [Output?] {
            lock.lock()
            defer { lock.unlock() }
            return results
        }

        /// Each worker takes the next free index until none is left, so a slow
        /// spectrum holds up only its own worker.
        func work() {
            while let index = take() {
                if shouldStop() { continue }
                let output = transform(inputs[index])
                lock.lock()
                results[index] = output
                lock.unlock()
            }
        }

        private func take() -> Int? {
            lock.lock()
            defer { lock.unlock() }
            guard next < inputs.count else { return nil }
            next += 1
            return next - 1
        }
    }
}
