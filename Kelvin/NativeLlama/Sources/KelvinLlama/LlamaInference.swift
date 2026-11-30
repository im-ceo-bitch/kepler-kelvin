import Foundation
import llama

public enum LocalLlamaError: Error, LocalizedError {
    case model, context, input, decode, outputLimit, busy
    public var errorDescription: String? { "On-device inference: \(self)" }
}
/// One invocation owns all model/context state. Nothing persists across workspaces.
/// Uses the public b12774 C API; no external request, logging of prompts or tool calls.
public enum LocalLlama {
    private static let exclusive = NSLock()
    public static func stream(path: String, prompt: String, outputLimit: Int = 256) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task.detached(priority: .userInitiated) {
                do { try run(path:path,prompt:prompt,outputLimit:outputLimit) { continuation.yield($0) }; continuation.finish() }
                catch { continuation.finish(throwing:error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
    private static func run(path:String, prompt:String, outputLimit:Int, publish:(String)->Void) throws {
        try Task.checkCancellation()
        guard exclusive.try() else { throw LocalLlamaError.busy }; defer { exclusive.unlock() }
        guard (1...256).contains(outputLimit), !prompt.isEmpty, prompt.utf8.count <= 12_000 else { throw LocalLlamaError.input }
        llama_backend_init(); defer { llama_backend_free() }
        var mp = llama_model_default_params()
        // CPU is the conservative starting point for legacy A13/A15 devices.
        mp.n_gpu_layers = 0
        guard let model = path.withCString({ llama_model_load_from_file($0,mp) }) else { throw LocalLlamaError.model }
        defer { llama_model_free(model) }
        guard let vocab = llama_model_get_vocab(model) else { throw LocalLlamaError.model }
        var cp = llama_context_default_params(); cp.n_ctx = 1024; cp.n_batch = 1024; cp.n_ubatch = 128; cp.n_threads = 2; cp.n_threads_batch = 2
        guard let ctx = llama_init_from_model(model,cp) else { throw LocalLlamaError.context }
        defer { llama_free(ctx) }
        var tokens = [llama_token](repeating:0,count:1024)
        let count = prompt.withCString { raw in tokens.withUnsafeMutableBufferPointer { ptr in llama_tokenize(vocab,raw,Int32(prompt.utf8.count),ptr.baseAddress,Int32(ptr.count),true,true) } }
        guard count > 0, Int(count) + outputLimit <= 1024 else { throw LocalLlamaError.input }
        try Task.checkCancellation()
        let first = tokens.withUnsafeMutableBufferPointer { ptr in llama_decode(ctx,llama_batch_get_one(ptr.baseAddress,count)) }
        guard first == 0 else { throw LocalLlamaError.decode }
        guard let sampler = llama_sampler_chain_init(llama_sampler_chain_default_params()) else { throw LocalLlamaError.context }
        defer { llama_sampler_free(sampler) }
        llama_sampler_chain_add(sampler,llama_sampler_init_greedy())
        var pending = Data(), hasText = false
        for _ in 0..<outputLimit {
            try Task.checkCancellation()
            var token = llama_sampler_sample(sampler,ctx,-1)
            if llama_vocab_is_eog(vocab,token) {
                if !pending.isEmpty { guard let last = String(data:pending,encoding:.utf8) else { throw LocalLlamaError.decode }; publish(last); hasText = true }
                guard hasText else { throw LocalLlamaError.decode }; return
            }
            var piece = [CChar](repeating:0,count:4096)
            let size = piece.withUnsafeMutableBufferPointer { ptr in llama_token_to_piece(vocab,token,ptr.baseAddress,Int32(ptr.count),0,false) }
            guard size >= 0, size <= piece.count else { throw LocalLlamaError.decode }
            pending.append(contentsOf:piece.prefix(Int(size)).map{UInt8(bitPattern:$0)})
            if let text = String(data:pending,encoding:.utf8), !text.isEmpty { publish(text); pending.removeAll(keepingCapacity:true); hasText = true }
            guard pending.count < 16384 else { throw LocalLlamaError.decode }
            let step = withUnsafeMutablePointer(to:&token) { llama_decode(ctx,llama_batch_get_one($0,1)) }
            guard step == 0 else { throw LocalLlamaError.decode }
        }
        // A bounded incomplete answer is never marked as success.
        throw LocalLlamaError.outputLimit
    }
}
