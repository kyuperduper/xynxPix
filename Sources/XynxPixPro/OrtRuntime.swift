// Swift wrapper over ORTShim (the C surface on ONNX Runtime's C++ API).
// Compiled only where the shim is linked (the macOS app package).
#if canImport(ORTShim)
import Foundation
import ORTShim

/// A loaded ONNX model. Runs one float32 input tensor and returns its outputs
/// as flat Float arrays in the model's output order.
final class OrtSession {
    private let handle: ORTSessionRef

    init(modelPath: String) throws {
        var err = [CChar](repeating: 0, count: 1024)
        guard let h = ort_session_create(modelPath, &err, 1024) else {
            throw OrtError.create(String(cString: err))
        }
        handle = h
    }

    deinit { ort_session_free(handle) }

    var outputCount: Int { Int(ort_session_num_outputs(handle)) }

    /// Run with input of the given shape (row-major). `outCapacities` bounds how
    /// many floats to copy back per output; pass a generous upper bound.
    func run(input: [Float], shape: [Int], outCapacities: [Int]) throws -> [[Float]] {
        let k = outCapacities.count
        // Allocate one contiguous buffer per output and an array of their bases.
        var bufs: [UnsafeMutablePointer<Float>] = outCapacities.map {
            UnsafeMutablePointer<Float>.allocate(capacity: max(1, $0))
        }
        defer { for (i, b) in bufs.enumerated() { b.deallocate(); _ = i } }

        var bases: [UnsafeMutablePointer<Float>?] = bufs.map { $0 }
        var caps = outCapacities.map { Int32($0) }
        var counts = [Int32](repeating: 0, count: k)
        let shape64 = shape.map { Int64($0) }
        var err = [CChar](repeating: 0, count: 1024)

        let n = input.withUnsafeBufferPointer { inPtr -> Int32 in
            shape64.withUnsafeBufferPointer { shPtr in
                bases.withUnsafeMutableBufferPointer { basePtr in
                    caps.withUnsafeBufferPointer { capPtr in
                        counts.withUnsafeMutableBufferPointer { cntPtr in
                            ort_session_run(handle,
                                inPtr.baseAddress, shPtr.baseAddress, Int32(shape.count),
                                basePtr.baseAddress, capPtr.baseAddress, cntPtr.baseAddress,
                                Int32(k), &err, 1024)
                        }
                    }
                }
            }
        }
        if n < 0 { throw OrtError.run(String(cString: err)) }

        var result: [[Float]] = []
        result.reserveCapacity(Int(n))
        for i in 0..<Int(n) where i < k {
            let c = min(Int(counts[i]), outCapacities[i])
            result.append(Array(UnsafeBufferPointer(start: bufs[i], count: c)))
        }
        return result
    }

    enum OrtError: Error { case create(String), run(String) }
}
#endif
