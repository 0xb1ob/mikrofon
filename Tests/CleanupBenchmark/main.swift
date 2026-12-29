import Foundation

// Standalone fixture driver. It only builds the request body in memory.
// No saved preferences, Keychain reads, network, audio or pasteboard access.
let inputs = try JSONDecoder().decode([String].self, from: FileHandle.standardInput.readDataToEndOfFile())
var settings = Preferences()
settings.cleanup = .instant
let dictionaryOnly = CommandLine.arguments.contains("--dictionary")
var outputs = [String]()
var timings = [[Double]](repeating: [], count: inputs.count)
for pass in 0..<(dictionaryOnly ? 1 : 26) {
    for (index, input) in inputs.enumerated() {
        let start = DispatchTime.now().uptimeNanoseconds
        let result = dictionaryOnly
            ? Vocabulary(settings.dictionary).apply(to: input)
            : TextProcessing.finish(input, settings: settings)
        let elapsed = DispatchTime.now().uptimeNanoseconds - start
        timings[index].append(Double(elapsed) / 1_000_000)
        if pass == 0 { outputs.append(result) }
        else { precondition(outputs[index] == result, "Instant output changed between runs") }
    }
}
var data: [String: Any] = ["outputs": outputs, "ms": timings]
if !dictionaryOnly {
    let client = try AICleanup(endpoint: Endpoint(AICleanup.cerebras), key: "unused-fixture")
    var prompts = [String]()
    for input in inputs {
        let request = try client.request(text: input, settings: settings)
        guard let body = request.httpBody,
              let json = try JSONSerialization.jsonObject(with: body) as? [String: Any],
              let messages = json["messages"] as? [[String: String]],
              messages.count == 2, let instructions = messages[0]["content"],
              let prompt = messages[1]["content"] else {
            throw AppError.message("Unexpected cleanup request format.")
        }
        data["instructions"] = instructions
        prompts.append(prompt)
    }
    data["prompts"] = prompts
}
FileHandle.standardOutput.write(try JSONSerialization.data(withJSONObject: data))
