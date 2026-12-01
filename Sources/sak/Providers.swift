// The model providers sak can talk to, through LLMProviderKit.

import Foundation
import LLMProviderKit
import LLMProviderKitOllama
import LLMProviderKitAnthropic
import LLMProviderKitOpenAI
import LLMProviderKitGemini
import LLMProviderKitOpenRouter

// Fifteen providers, the same names as rak's. Ollama, Anthropic, Gemini and
// OpenRouter use their own LLMProviderKit clients; every other one speaks
// OpenAI's /chat/completions and goes through OpenAIProvider at its own
// address with its own key — set up here, so LLMProviderKit (shared with
// Naseem) is unchanged.
enum ProviderKind: String, CaseIterable, Codable {
    case ollama
    case ollamaCloud = "ollama-cloud"
    case anthropic, openai, openrouter, huggingface, groq, deepseek, mistral, gemini, zai
    case zaiCoding = "zai-coding"
    case lmstudio, llamacpp, vllm

    var displayName: String {
        switch self {
        case .ollama: "Ollama"
        case .ollamaCloud: "Ollama's cloud"
        case .anthropic: "Anthropic"
        case .openai: "OpenAI"
        case .openrouter: "OpenRouter"
        case .huggingface: "Hugging Face"
        case .groq: "Groq"
        case .deepseek: "DeepSeek"
        case .mistral: "Mistral"
        case .gemini: "Google Gemini"
        case .zai: "Z.ai"
        case .zaiCoding: "Z.ai Coding Plan"
        case .lmstudio: "LM Studio"
        case .llamacpp: "llama.cpp"
        case .vllm: "vLLM"
        }
    }

    /// What it is, for the /provider list.
    var label: String {
        switch self {
        case .ollama: "Ollama, on this Mac or its :cloud models"
        case .ollamaCloud: "Ollama's cloud (ollama.com), no Ollama app needed"
        case .anthropic: "Claude, Anthropic's API"
        case .openai: "OpenAI"
        case .openrouter: "OpenRouter, many providers' models"
        case .huggingface: "Hugging Face's router"
        case .groq: "Groq"
        case .deepseek: "DeepSeek"
        case .mistral: "Mistral"
        case .gemini: "Google Gemini"
        case .zai: "Z.ai (GLM)"
        case .zaiCoding: "Z.ai GLM Coding Plan"
        case .lmstudio: "LM Studio on this Mac"
        case .llamacpp: "llama.cpp's llama-server on this Mac"
        case .vllm: "vLLM on this Mac"
        }
    }

    /// The settings key holding this provider's API key (nil: no key needed).
    var keyName: String? {
        switch self {
        case .ollama, .lmstudio, .llamacpp, .vllm: nil
        case .ollamaCloud: "OLLAMA_API_KEY"
        case .anthropic: "ANTHROPIC_API_KEY"
        case .openai: "OPENAI_API_KEY"
        case .openrouter: "OPENROUTER_API_KEY"
        case .huggingface: "HF_TOKEN"
        case .groq: "GROQ_API_KEY"
        case .deepseek: "DEEPSEEK_API_KEY"
        case .mistral: "MISTRAL_API_KEY"
        case .gemini: "GEMINI_API_KEY"
        case .zai, .zaiCoding: "ZAI_API_KEY"
        }
    }

    /// Where an OpenAI-compatible provider answers (nil: it has its own client).
    var openAICompatibleURL: URL? {
        let address: String? = switch self {
        case .ollama, .anthropic, .openai, .openrouter, .gemini: nil
        case .ollamaCloud: "https://ollama.com/v1"
        case .huggingface: "https://router.huggingface.co/v1"
        case .groq: "https://api.groq.com/openai/v1"
        case .deepseek: "https://api.deepseek.com"
        case .mistral: "https://api.mistral.ai/v1"
        case .zai: "https://api.z.ai/api/paas/v4"
        case .zaiCoding: "https://api.z.ai/api/coding/paas/v4"
        case .lmstudio: "http://localhost:1234/v1"
        case .llamacpp: "http://localhost:8080/v1"
        case .vllm: "http://localhost:8000/v1"
        }
        return address.flatMap(URL.init(string:))
    }

    /// Runs on this Mac: a small window is the safer guess.
    var isLocal: Bool { [.ollama, .lmstudio, .llamacpp, .vllm].contains(self) }

    /// The model used when none is named. Nil for providers whose models
    /// change too often (or are whatever you loaded) to guess one: the chat
    /// lists them to pick from, and a one-off run needs -m.
    var defaultModel: String? {
        switch self {
        case .ollama: "kimi-k2.6:cloud"
        case .ollamaCloud: "kimi-k2.6"
        case .anthropic: AnthropicModel.sonnet5
        case .openai: OpenAIModel.gpt55
        case .gemini: GeminiModel.flash36
        case .openrouter: "anthropic/claude-sonnet-5"
        default: nil
        }
    }

    /// Accepts the full name or a short alias (`claude`, `gpt`, `google`, `or`, `hf`, `glm`…).
    init?(alias: String) {
        switch alias.lowercased() {
        case "ollama", "local": self = .ollama
        case "ollama-cloud", "ollamacloud", "ollama.com": self = .ollamaCloud
        case "anthropic", "claude": self = .anthropic
        case "openai", "gpt", "chatgpt": self = .openai
        case "openrouter", "or": self = .openrouter
        case "huggingface", "hugging-face", "hf": self = .huggingface
        case "groq": self = .groq
        case "deepseek": self = .deepseek
        case "mistral": self = .mistral
        case "gemini", "google": self = .gemini
        case "zai", "z.ai", "glm": self = .zai
        case "zai-coding", "zaicoding", "glm-coding": self = .zaiCoding
        case "lmstudio", "lm-studio": self = .lmstudio
        case "llamacpp", "llama.cpp", "llama-server": self = .llamacpp
        case "vllm": self = .vllm
        default: return nil
        }
    }

    func apiKey(in settings: Settings) -> String? {
        guard let keyName else { return nil }
        if self == .gemini { return settings[keyName] ?? settings["GOOGLE_API_KEY"] }
        return settings[keyName]
    }

    /// Why this provider can't be used right now, or nil when it can.
    func unavailableReason(in settings: Settings) -> String? {
        guard let keyName, apiKey(in: settings) == nil else { return nil }
        return "needs \(keyName) in ~/.config/sak/.env"
    }

    func makeProvider(model: String, settings: Settings) throws -> any LLMProvider {
        if let reason = unavailableReason(in: settings) {
            throw SakError.usage("\(displayName) \(reason)")
        }
        let key = apiKey(in: settings) ?? ""
        if let url = openAICompatibleURL {
            // Each provider gets only its own key; a local server gets none.
            return OpenAIProvider(configuration: LLMProviderConfiguration(
                name: rawValue, baseURL: url, apiKey: keyName == nil ? nil : key, defaultModel: model))
        }
        switch self {
        case .ollama:
            let host = settings["OLLAMA_HOST"].flatMap(Self.ollamaURL) ?? URL(string: "http://localhost:11434")!
            return OllamaProvider(configuration: OllamaProvider.local(model: model, baseURL: host))
        case .anthropic:
            return AnthropicProvider(configuration: AnthropicProvider.anthropic(apiKey: key, model: model))
        case .gemini:
            return GeminiProvider(configuration: GeminiProvider.gemini(apiKey: key, model: model))
        case .openrouter:
            return OpenRouterProvider(configuration: OpenRouterProvider.openRouter(apiKey: key, model: model),
                                      appName: "sak")
        default:
            return OpenAIProvider(configuration: OpenAIProvider.openAI(apiKey: key, model: model))
        }
    }

    /// OLLAMA_HOST may be `host:port` or a full URL.
    private static func ollamaURL(_ value: String) -> URL? {
        URL(string: value.contains("://") ? value : "http://\(value)")
    }
}

enum SakError: Error, CustomStringConvertible {
    case usage(String)
    var description: String {
        switch self { case .usage(let message): message }
    }
}

/// The provider + model in use, remembered between runs in ~/.config/sak/config.json
/// so a `/model` choice sticks, like Claude Code.
struct ModelChoice: Codable, Equatable {
    var provider: ProviderKind
    var model: String

    static var file: URL {
        Settings.globalFile.deletingLastPathComponent().appendingPathComponent("config.json")
    }

    static func saved() -> ModelChoice? {
        guard let data = try? Data(contentsOf: file) else { return nil }
        return try? JSONDecoder().decode(ModelChoice.self, from: data)
    }

    func save() {
        try? FileManager.default.createDirectory(at: Self.file.deletingLastPathComponent(),
                                                 withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(self).write(to: Self.file, options: .atomic)
        // And per provider, so switching back to one lands on its last model.
        var last = Self.lastModels()
        last[provider.rawValue] = model
        try? encoder.encode(last).write(to: Self.lastModelsFile, options: .atomic)
    }

    /// The model last used with each provider: ~/.config/sak/models.json.
    static var lastModelsFile: URL { file.deletingLastPathComponent().appendingPathComponent("models.json") }

    static func lastModels(from file: URL = lastModelsFile) -> [String: String] {
        guard let data = try? Data(contentsOf: file) else { return [:] }
        return (try? JSONDecoder().decode([String: String].self, from: data)) ?? [:]
    }
}
