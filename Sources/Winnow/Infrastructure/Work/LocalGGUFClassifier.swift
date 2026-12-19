import Foundation

#if canImport(llama)
  import llama
#endif

actor LocalGGUFClassifier {
  static let shared = LocalGGUFClassifier()

  private let idleTimeout: Duration = .seconds(180)
  private var loadedPath: String?
  private var unloadTask: Task<Void, Never>?

  #if canImport(llama)
    private var runtime: LlamaRuntime?
  #endif

  func needsReply(_ text: String, modelURL: URL) async throws -> Bool {
    try Task.checkCancellation()
    let path = modelURL.path
    guard FileManager.default.fileExists(atPath: path) else {
      throw ReplyClassifier.ClassificationError.localModelMissing
    }

    #if canImport(llama)
      unloadTask?.cancel()
      unloadTask = nil

      if loadedPath != path || runtime == nil {
        unloadRuntime()
        runtime = try LlamaRuntime(modelPath: path)
        loadedPath = path
      }

      guard let runtime else {
        throw ReplyClassifier.ClassificationError.localModelLoadFailed
      }
      defer { scheduleIdleUnload() }
      return try runtime.classify(text)
    #else
      throw ReplyClassifier.ClassificationError.localModelLoadFailed
    #endif
  }

  func unload() {
    unloadTask?.cancel()
    unloadTask = nil
    unloadRuntime()
  }

  private func unloadRuntime() {
    #if canImport(llama)
      runtime = nil
    #endif
    loadedPath = nil
  }

  private func scheduleIdleUnload() {
    unloadTask?.cancel()
    unloadTask = Task { [weak self, idleTimeout] in
      try? await Task.sleep(for: idleTimeout)
      guard !Task.isCancelled else { return }
      await self?.unload()
    }
  }
}

#if canImport(llama)
  private final class LlamaRuntime {
    private static let contextSize: Int32 = 4096
    private static let batchSize: Int32 = 512
    private static let maxOutputTokens = 16

    private static let backendInit: Void = {
      llama_log_set({ _, _, _ in }, nil)
      llama_backend_init()
    }()

    private let model: OpaquePointer
    private let context: OpaquePointer
    private let vocab: OpaquePointer
    private let batch: OpaquePointer
    private let sampler: UnsafeMutablePointer<llama_sampler>

    init(modelPath: String) throws {
      _ = Self.backendInit
      let modelParams = llama_model_default_params()
      guard let model = llama_model_load_from_file(modelPath, modelParams) else {
        throw ReplyClassifier.ClassificationError.localModelLoadFailed
      }

      let threads = Int32(max(1, min(8, ProcessInfo.processInfo.processorCount - 2)))
      var ctxParams = llama_context_default_params()
      ctxParams.n_ctx = UInt32(Self.contextSize)
      ctxParams.n_batch = UInt32(Self.batchSize)
      ctxParams.n_threads = threads
      ctxParams.n_threads_batch = threads

      guard let context = llama_init_from_model(model, ctxParams) else {
        llama_model_free(model)
        throw ReplyClassifier.ClassificationError.localModelLoadFailed
      }

      guard let vocab = llama_model_get_vocab(model),
        let batch = llama_batch_ext_init(context),
        let sampler = llama_sampler_chain_init(llama_sampler_chain_default_params())
      else {
        llama_free(context)
        llama_model_free(model)
        throw ReplyClassifier.ClassificationError.localModelLoadFailed
      }

      llama_sampler_chain_add(sampler, llama_sampler_init_greedy())

      self.model = model
      self.context = context
      self.vocab = vocab
      self.batch = batch
      self.sampler = sampler
    }

    deinit {
      llama_sampler_free(sampler)
      llama_batch_ext_free(batch)
      llama_free(context)
      llama_model_free(model)
    }

    func classify(_ text: String) throws -> Bool {
      let prompt = formatPrompt(userContent: text)
      let tokens = tokenize(prompt)
      guard !tokens.isEmpty, tokens.count <= Int(Self.contextSize) - 32 else {
        return false
      }

      llama_memory_clear(llama_get_memory(context), true)

      let chunkSize = Int(Self.batchSize)
      var offset = 0
      while offset < tokens.count {
        try Task.checkCancellation()
        let end = min(tokens.count, offset + chunkSize)
        llama_batch_ext_clear(batch)
        for index in offset..<end {
          let batchIdx = llama_batch_ext_add_token(batch, 0, tokens[index])
          if batchIdx < 0 {
            throw ReplyClassifier.ClassificationError.localModelLoadFailed
          }
          var pos = Int32(index)
          llama_batch_ext_set_pos(batch, batchIdx, &pos)
          llama_batch_ext_set_output_logits(batch, batchIdx, index == tokens.count - 1)
        }
        if llama_process(context, LLAMA_PROCESS_TYPE_DECODE, batch) != 0 {
          throw ReplyClassifier.ClassificationError.localModelLoadFailed
        }
        offset = end
      }

      var currentPos = Int32(tokens.count)
      var outputBytes: [CChar] = []

      for _ in 0..<Self.maxOutputTokens {
        try Task.checkCancellation()
        let nextToken = llama_sampler_sample(sampler, context, -1)
        if llama_vocab_is_eog(vocab, nextToken) {
          break
        }
        outputBytes.append(contentsOf: tokenToPiece(nextToken))

        llama_batch_ext_clear(batch)
        let batchIdx = llama_batch_ext_add_token(batch, 0, nextToken)
        if batchIdx < 0 {
          // 生成中途失败属于运行时错误，抛出后由调用方按 retryAfter 重试，
          // 不能把截断的输出当作“无需回复”永久缓存。
          throw ReplyClassifier.ClassificationError.localModelLoadFailed
        }
        var pos = currentPos
        llama_batch_ext_set_pos(batch, batchIdx, &pos)
        llama_batch_ext_set_output_logits(batch, batchIdx, true)
        currentPos += 1

        if llama_process(context, LLAMA_PROCESS_TYPE_DECODE, batch) != 0 {
          throw ReplyClassifier.ClassificationError.localModelLoadFailed
        }
      }

      let output = String(decoding: outputBytes.map { UInt8(bitPattern: $0) }, as: UTF8.self)
      return ReplyClassifier.parseBinaryAnswer(output) ?? false
    }

    private func formatPrompt(userContent: String) -> String {
      let system = ReplyClassifier.binaryInstructions
      if let template = llama_model_chat_template(model, nil) {
        let formatted: String? = "system".withCString { sysRole in
          system.withCString { sysText in
            "user".withCString { userRole in
              userContent.withCString { userText in
                var messages = [
                  llama_chat_message(role: sysRole, content: sysText),
                  llama_chat_message(role: userRole, content: userText),
                ]
                return messages.withUnsafeMutableBufferPointer { ptr in
                  let initialCap = max(256, (system.utf8.count + userContent.utf8.count) * 2)
                  var buffer = [CChar](repeating: 0, count: initialCap)
                  let required = llama_chat_apply_template(
                    template, ptr.baseAddress, ptr.count, true, &buffer, Int32(buffer.count))
                  if required < 0 {
                    return nil
                  }
                  if Int(required) >= buffer.count {
                    buffer = [CChar](repeating: 0, count: Int(required) + 1)
                    let second = llama_chat_apply_template(
                      template, ptr.baseAddress, ptr.count, true, &buffer, Int32(buffer.count))
                    guard second > 0 else { return nil }
                    return String(
                      decoding: buffer.prefix(Int(second)).map { UInt8(bitPattern: $0) },
                      as: UTF8.self)
                  }
                  return String(
                    decoding: buffer.prefix(Int(required)).map { UInt8(bitPattern: $0) },
                    as: UTF8.self)
                }
              }
            }
          }
        }
        if let formatted, !formatted.isEmpty {
          return formatted
        }
      }
      return "<|im_start|>system\n\(system)<|im_end|>\n<|im_start|>user\n\(userContent)<|im_end|>\n<|im_start|>assistant\n"
    }

    private func tokenize(_ text: String) -> [llama_token] {
      let utf8Count = text.utf8.count
      var capacity = max(128, utf8Count + 8)
      var tokens = [llama_token](repeating: 0, count: capacity)
      var count = llama_tokenize(
        vocab, text, Int32(utf8Count), &tokens, Int32(capacity), true, true)
      if count < 0 {
        capacity = Int(-count) + 8
        tokens = [llama_token](repeating: 0, count: capacity)
        count = llama_tokenize(
          vocab, text, Int32(utf8Count), &tokens, Int32(capacity), true, true)
      }
      guard count > 0 else { return [] }
      return Array(tokens.prefix(Int(count)))
    }

    private func tokenToPiece(_ token: llama_token) -> [CChar] {
      var buffer = [CChar](repeating: 0, count: 16)
      let count = llama_token_to_piece(vocab, token, &buffer, Int32(buffer.count), 0, false)
      if count < 0 {
        var expanded = [CChar](repeating: 0, count: Int(-count))
        let second = llama_token_to_piece(
          vocab, token, &expanded, Int32(expanded.count), 0, false)
        return second > 0 ? Array(expanded.prefix(Int(second))) : []
      }
      return count > 0 ? Array(buffer.prefix(Int(count))) : []
    }
  }
#endif
