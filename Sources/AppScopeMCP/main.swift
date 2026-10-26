import AppKit
import ApplicationServices
import CoreGraphics
import CoreImage
import CoreMedia
import Foundation
import ScreenCaptureKit

private typealias JSONObject = [String: Any]

private struct MCPFailure: Error, CustomStringConvertible {
    let description: String
}

private struct ToolOutput {
    let content: [[String: Any]]
    let isError: Bool

    static func text(_ value: String) -> ToolOutput {
        ToolOutput(content: [["type": "text", "text": value]], isError: false)
    }

    static func json(_ value: Any) throws -> ToolOutput {
        let data = try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys])
        return text(String(decoding: data, as: UTF8.self))
    }

    static func failure(_ message: String) -> ToolOutput {
        ToolOutput(content: [["type": "text", "text": message]], isError: true)
    }
}

private let allowedBundleIDs = Set(
    (ProcessInfo.processInfo.environment["APP_SCOPE_ALLOWED_BUNDLE_IDS"] ?? "")
        .split(separator: ",")
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
)

private let outputLock = NSLock()

private func writeMessage(_ message: JSONObject) {
    guard let data = try? JSONSerialization.data(withJSONObject: message, options: [.fragmentsAllowed]) else {
        return
    }
    outputLock.lock()
    FileHandle.standardOutput.write(data)
    FileHandle.standardOutput.write(Data([0x0A]))
    outputLock.unlock()
}

private func jsonRPCError(id: Any, code: Int, message: String) -> JSONObject {
    ["jsonrpc": "2.0", "id": id, "error": ["code": code, "message": message]]
}

private func toolResult(id: Any, output: ToolOutput) -> JSONObject {
    var result: JSONObject = ["content": output.content]
    if output.isError {
        result["isError"] = true
    }
    return ["jsonrpc": "2.0", "id": id, "result": result]
}

private func stringArgument(_ args: JSONObject, _ key: String) throws -> String {
    guard let value = args[key] as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw MCPFailure(description: "Missing required string argument: \(key)")
    }
    return value
}

private func intArgument(_ args: JSONObject, _ key: String) throws -> Int {
    guard let number = args[key] as? NSNumber else {
        throw MCPFailure(description: "Missing required integer argument: \(key)")
    }
    return number.intValue
}

private func app(bundleID: String, requireAllowlist: Bool = true) throws -> NSRunningApplication {
    if requireAllowlist && !allowedBundleIDs.contains(bundleID) {
        throw MCPFailure(
            description: "App \(bundleID) is not allowlisted. Add its exact bundle ID to APP_SCOPE_ALLOWED_BUNDLE_IDS, then restart the MCP server."
        )
    }
    guard let running = NSWorkspace.shared.runningApplications.first(where: {
        $0.bundleIdentifier == bundleID && !$0.isTerminated
    }) else {
        throw MCPFailure(description: "No running app found with bundle ID \(bundleID).")
    }
    return running
}

private func requireAccessibilityPermission() throws {
    guard AXIsProcessTrusted() else {
        throw MCPFailure(
            description: "Accessibility permission is not enabled for app-scope-mcp. Add the built executable under System Settings → Privacy & Security → Accessibility, then restart the MCP server."
        )
    }
}

private func axValue(_ element: AXUIElement, _ attribute: String) -> CFTypeRef? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else {
        return nil
    }
    return value
}

private func axString(_ element: AXUIElement, _ attribute: String) -> String? {
    axValue(element, attribute) as? String
}

private func axWindows(for running: NSRunningApplication) throws -> [AXUIElement] {
    try requireAccessibilityPermission()
    let appElement = AXUIElementCreateApplication(running.processIdentifier)
    guard let raw = axValue(appElement, kAXWindowsAttribute) else {
        return []
    }
    guard let windows = raw as? [AXUIElement] else {
        throw MCPFailure(description: "The app returned a window list in an unsupported Accessibility format.")
    }
    return windows
}

private func frameDescription(_ element: AXUIElement) -> JSONObject? {
    guard
        let positionValue = axValue(element, kAXPositionAttribute),
        let sizeValue = axValue(element, kAXSizeAttribute),
        CFGetTypeID(positionValue) == AXValueGetTypeID(),
        CFGetTypeID(sizeValue) == AXValueGetTypeID()
    else {
        return nil
    }
    let rawPosition = positionValue as! AXValue
    let rawSize = sizeValue as! AXValue
    var point = CGPoint.zero
    var size = CGSize.zero
    guard
        AXValueGetValue(rawPosition, .cgPoint, &point),
        AXValueGetValue(rawSize, .cgSize, &size)
    else {
        return nil
    }
    return [
        "x": Double(point.x),
        "y": Double(point.y),
        "width": Double(size.width),
        "height": Double(size.height)
    ]
}

private func actions(for element: AXUIElement) -> [String] {
    var raw: CFArray?
    guard AXUIElementCopyActionNames(element, &raw) == .success, let values = raw as? [String] else {
        return []
    }
    return values
}

private func children(of element: AXUIElement) -> [AXUIElement] {
    guard let raw = axValue(element, kAXChildrenAttribute) else {
        return []
    }
    return raw as? [AXUIElement] ?? []
}

private func element(at path: [Int], in window: AXUIElement) throws -> AXUIElement {
    var current = window
    for index in path {
        let next = children(of: current)
        guard index >= 0, index < next.count else {
            throw MCPFailure(description: "Accessibility path is stale or invalid. Inspect the window again and use the new path.")
        }
        current = next[index]
    }
    return current
}

private func node(
    _ element: AXUIElement,
    path: [Int],
    depth: Int,
    maxDepth: Int,
    remaining: inout Int
) -> JSONObject {
    remaining -= 1
    let role = axString(element, kAXRoleAttribute) ?? "unknown"
    var result: JSONObject = [
        "path": path,
        "role": role,
        "actions": actions(for: element)
    ]

    if let title = axString(element, kAXTitleAttribute), !title.isEmpty {
        result["title"] = title
    }
    if let description = axString(element, kAXDescriptionAttribute), !description.isEmpty {
        result["description"] = description
    }
    if let identifier = axString(element, kAXIdentifierAttribute), !identifier.isEmpty {
        result["identifier"] = identifier
    }
    if let value = axValue(element, kAXValueAttribute), CFGetTypeID(value) != AXUIElementGetTypeID() {
        if let text = value as? String {
            result["value"] = text
        } else if let number = value as? NSNumber {
            result["value"] = number
        }
    }
    if let enabled = axValue(element, kAXEnabledAttribute) as? Bool {
        result["enabled"] = enabled
    }
    if let frame = frameDescription(element) {
        result["frame"] = frame
    }

    guard depth < maxDepth, remaining > 0 else {
        return result
    }
    let childElements = children(of: element)
    if !childElements.isEmpty {
        var childNodes: [JSONObject] = []
        for (index, child) in childElements.enumerated() where remaining > 0 {
            childNodes.append(
                node(child, path: path + [index], depth: depth + 1, maxDepth: maxDepth, remaining: &remaining)
            )
        }
        result["children"] = childNodes
    }
    return result
}

private func validateTargetElement(
    _ element: AXUIElement,
    expectedRole: String,
    expectedLabel: String?
) throws {
    let role = axString(element, kAXRoleAttribute) ?? "unknown"
    guard role == expectedRole else {
        throw MCPFailure(description: "Target role changed: expected \(expectedRole), found \(role). Inspect the window again.")
    }
    if let expectedLabel {
        let actualLabel = axString(element, kAXTitleAttribute)
            ?? axString(element, kAXDescriptionAttribute)
            ?? axString(element, kAXIdentifierAttribute)
            ?? ""
        guard actualLabel == expectedLabel else {
            throw MCPFailure(description: "Target label changed: expected “\(expectedLabel)”, found “\(actualLabel)”. Inspect the window again.")
        }
    }
}

private final class FirstFrameReceiver: NSObject, SCStreamOutput, @unchecked Sendable {
    private let lock = NSLock()
    private var storedSample: CMSampleBuffer?
    private var waiting: CheckedContinuation<CMSampleBuffer?, Never>?

    func nextFrame(timeout: TimeInterval) async -> CMSampleBuffer? {
        await withCheckedContinuation { continuation in
            lock.lock()
            if let storedSample {
                lock.unlock()
                continuation.resume(returning: storedSample)
                return
            }
            waiting = continuation
            lock.unlock()

            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { [weak self] in
                guard let self else { return }
                self.lock.lock()
                let continuation = self.waiting
                self.waiting = nil
                self.lock.unlock()
                continuation?.resume(returning: nil)
            }
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of outputType: SCStreamOutputType) {
        guard outputType == .screen, CMSampleBufferIsValid(sampleBuffer) else {
            return
        }
        lock.lock()
        let isFirst = storedSample == nil
        let continuation = isFirst ? waiting : nil
        if isFirst {
            storedSample = sampleBuffer
            waiting = nil
        }
        lock.unlock()
        continuation?.resume(returning: sampleBuffer)
    }
}

private final class CaptureResultBox {
    private let lock = NSLock()
    private var stored: Result<Data, Error>?

    func set(_ result: Result<Data, Error>) {
        lock.lock()
        stored = result
        lock.unlock()
    }

    func get() -> Result<Data, Error>? {
        lock.lock()
        defer { lock.unlock() }
        return stored
    }
}

private func captureWindowPNG(bundleID: String, title: String) throws -> Data {
    guard allowedBundleIDs.contains(bundleID) else {
        throw MCPFailure(description: "App \(bundleID) is not allowlisted. Add its exact bundle ID to APP_SCOPE_ALLOWED_BUNDLE_IDS, then restart the MCP server.")
    }
    guard CGPreflightScreenCaptureAccess() else {
        throw MCPFailure(
            description: "Screen Recording permission is not enabled for app-scope-mcp. Add the built executable under System Settings → Privacy & Security → Screen & System Audio Recording, then restart the MCP server."
        )
    }

    let finished = DispatchSemaphore(value: 0)
    let resultBox = CaptureResultBox()
    Task {
        do {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            let matches = content.windows.filter {
                $0.owningApplication?.bundleIdentifier == bundleID && $0.title == title
            }
            guard matches.count == 1, let window = matches.first else {
                if matches.isEmpty {
                    throw MCPFailure(description: "No capturable window titled “\(title)” was found for \(bundleID). Use the exact title from the app’s window list.")
                }
                throw MCPFailure(description: "More than one window is titled “\(title)”. Use a unique window title before capturing.")
            }

            let width = max(1, min(Int(window.frame.width * 2), 4096))
            let height = max(1, min(Int(window.frame.height * 2), 4096))
            let filter = SCContentFilter(desktopIndependentWindow: window)
            let configuration = SCStreamConfiguration()
            configuration.width = width
            configuration.height = height
            configuration.queueDepth = 1
            configuration.minimumFrameInterval = CMTime(value: 1, timescale: 30)
            configuration.showsCursor = false
            configuration.capturesAudio = false

            let receiver = FirstFrameReceiver()
            let stream = SCStream(filter: filter, configuration: configuration, delegate: nil)
            try stream.addStreamOutput(
                receiver,
                type: .screen,
                sampleHandlerQueue: DispatchQueue(label: "app-scope.capture")
            )
            try await stream.startCapture()
            guard let sample = await receiver.nextFrame(timeout: 5),
                  let pixelBuffer = CMSampleBufferGetImageBuffer(sample)
            else {
                throw MCPFailure(description: "No image frame arrived from ScreenCaptureKit.")
            }
            try await stream.stopCapture()

            let image = CIImage(cvPixelBuffer: pixelBuffer)
            guard let cgImage = CIContext().createCGImage(image, from: image.extent) else {
                throw MCPFailure(description: "ScreenCaptureKit returned a frame that could not be encoded.")
            }
            let bitmap = NSBitmapImageRep(cgImage: cgImage)
            guard let data = bitmap.representation(using: .png, properties: [:]) else {
                throw MCPFailure(description: "Could not encode the captured window as PNG.")
            }
            resultBox.set(.success(data))
        } catch {
            resultBox.set(.failure(error))
        }
        finished.signal()
    }

    guard finished.wait(timeout: .now() + 15) == .success else {
        throw MCPFailure(description: "Window capture timed out.")
    }
    guard let result = resultBox.get() else {
        throw MCPFailure(description: "Window capture ended without a result.")
    }
    return try result.get()
}

private func toolDefinitions() -> [[String: Any]] {
    [
        [
            "name": "controller_status",
            "description": "Show Accessibility and Screen Recording permission status and the app bundle IDs allowed for app-scoped control.",
            "inputSchema": ["type": "object", "properties": [:]]
        ],
        [
            "name": "list_running_apps",
            "description": "List running GUI apps and their bundle IDs. This does not activate apps or move the system pointer.",
            "inputSchema": ["type": "object", "properties": [:]]
        ],
        [
            "name": "list_app_windows",
            "description": "List Accessibility windows for one allowlisted app without activating it.",
            "inputSchema": [
                "type": "object",
                "properties": ["bundleId": ["type": "string", "description": "Exact app bundle identifier."]],
                "required": ["bundleId"]
            ]
        ],
        [
            "name": "inspect_app_window",
            "description": "Read an app window’s Accessibility tree. Paths are temporary; inspect again after each UI change.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "bundleId": ["type": "string"],
                    "windowIndex": ["type": "integer"],
                    "maxDepth": ["type": "integer"],
                    "maxNodes": ["type": "integer"]
                ],
                "required": ["bundleId", "windowIndex"]
            ]
        ],
        [
            "name": "capture_app_window",
            "description": "Capture one allowlisted app window by exact title with ScreenCaptureKit. The app is not activated and the cursor is excluded.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "bundleId": ["type": "string"],
                    "windowTitle": ["type": "string"]
                ],
                "required": ["bundleId", "windowTitle"]
            ]
        ],
        [
            "name": "press_accessibility_element",
            "description": "Request AXPress on one Accessibility element in an allowlisted app. This does not synthesize a global mouse click. Supply the role and, when available, exact label observed in a fresh inspection.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "bundleId": ["type": "string"],
                    "windowIndex": ["type": "integer"],
                    "path": ["type": "array", "items": ["type": "integer"]],
                    "expectedRole": ["type": "string"],
                    "expectedLabel": ["type": "string"]
                ],
                "required": ["bundleId", "windowIndex", "path", "expectedRole"]
            ]
        ],
        [
            "name": "set_accessibility_value",
            "description": "Set the AXValue of a non-secure text field, text area, or combo box in an allowlisted app, without typing into the globally focused app.",
            "inputSchema": [
                "type": "object",
                "properties": [
                    "bundleId": ["type": "string"],
                    "windowIndex": ["type": "integer"],
                    "path": ["type": "array", "items": ["type": "integer"]],
                    "expectedRole": ["type": "string"],
                    "expectedLabel": ["type": "string"],
                    "value": ["type": "string"]
                ],
                "required": ["bundleId", "windowIndex", "path", "expectedRole", "value"]
            ]
        ]
    ]
}

private func executeTool(name: String, args: JSONObject) throws -> ToolOutput {
    switch name {
    case "controller_status":
        return try .json([
            "accessibilityPermission": AXIsProcessTrusted() ? "granted" : "not-granted",
            "screenRecordingPermission": CGPreflightScreenCaptureAccess() ? "granted" : "not-granted",
            "allowedBundleIDs": allowedBundleIDs.sorted(),
            "globalMouseOrKeyboardEventsUsed": false
        ])

    case "list_running_apps":
        let running = NSWorkspace.shared.runningApplications
            .filter { !$0.isTerminated && $0.activationPolicy == .regular }
            .compactMap { item -> JSONObject? in
                guard let bundleID = item.bundleIdentifier else { return nil }
                return [
                    "name": item.localizedName ?? bundleID,
                    "bundleId": bundleID,
                    "pid": Int(item.processIdentifier),
                    "active": item.isActive,
                    "hidden": item.isHidden,
                    "allowlisted": allowedBundleIDs.contains(bundleID)
                ]
            }
            .sorted { ($0["name"] as? String ?? "") < ($1["name"] as? String ?? "") }
        return try .json(["apps": running])

    case "list_app_windows":
        let bundleID = try stringArgument(args, "bundleId")
        let running = try app(bundleID: bundleID)
        let windows = try axWindows(for: running)
        let items: [JSONObject] = windows.enumerated().map { index, window in
            var item: JSONObject = [
                "windowIndex": index,
                "role": axString(window, kAXRoleAttribute) ?? "unknown"
            ]
            if let title = axString(window, kAXTitleAttribute) {
                item["title"] = title
            }
            if let frame = frameDescription(window) {
                item["frame"] = frame
            }
            return item
        }
        return try .json(["bundleId": bundleID, "windows": items])

    case "inspect_app_window":
        let bundleID = try stringArgument(args, "bundleId")
        let windowIndex = try intArgument(args, "windowIndex")
        let running = try app(bundleID: bundleID)
        let windows = try axWindows(for: running)
        guard windowIndex >= 0, windowIndex < windows.count else {
            throw MCPFailure(description: "Window index is out of range. List windows again.")
        }
        let maxDepth = min(max((args["maxDepth"] as? Int) ?? 5, 0), 8)
        var remaining = min(max((args["maxNodes"] as? Int) ?? 150, 1), 300)
        let tree = node(windows[windowIndex], path: [], depth: 0, maxDepth: maxDepth, remaining: &remaining)
        return try .json([
            "bundleId": bundleID,
            "windowIndex": windowIndex,
            "windowTitle": axString(windows[windowIndex], kAXTitleAttribute) ?? "",
            "tree": tree
        ])

    case "capture_app_window":
        let bundleID = try stringArgument(args, "bundleId")
        let title = try stringArgument(args, "windowTitle")
        let image = try captureWindowPNG(bundleID: bundleID, title: title)
        return ToolOutput(
            content: [
                ["type": "text", "text": "Captured window “\(title)” from \(bundleID). Capture is window-filtered; no global cursor is included."],
                ["type": "image", "data": image.base64EncodedString(), "mimeType": "image/png"]
            ],
            isError: false
        )

    case "press_accessibility_element":
        let bundleID = try stringArgument(args, "bundleId")
        let windowIndex = try intArgument(args, "windowIndex")
        let path = args["path"] as? [Int] ?? []
        let expectedRole = try stringArgument(args, "expectedRole")
        let expectedLabel = args["expectedLabel"] as? String
        let running = try app(bundleID: bundleID)
        let windows = try axWindows(for: running)
        guard windowIndex >= 0, windowIndex < windows.count else {
            throw MCPFailure(description: "Window index is out of range. List windows again.")
        }
        let target = try element(at: path, in: windows[windowIndex])
        try validateTargetElement(target, expectedRole: expectedRole, expectedLabel: expectedLabel)
        let supported = actions(for: target)
        guard supported.contains(kAXPressAction as String) else {
            throw MCPFailure(description: "The target does not expose AXPress. No mouse event was sent.")
        }
        let error = AXUIElementPerformAction(target, kAXPressAction as CFString)
        guard error == .success else {
            throw MCPFailure(description: "AXPress failed with Accessibility error \(error.rawValue). No global mouse event was sent.")
        }
        return .text("AXPress succeeded for \(expectedRole) in \(bundleID). Inspect the app again to confirm the resulting state.")

    case "set_accessibility_value":
        let bundleID = try stringArgument(args, "bundleId")
        let windowIndex = try intArgument(args, "windowIndex")
        let path = args["path"] as? [Int] ?? []
        let expectedRole = try stringArgument(args, "expectedRole")
        let expectedLabel = args["expectedLabel"] as? String
        guard let value = args["value"] as? String else {
            throw MCPFailure(description: "Missing required string argument: value")
        }
        guard value.utf8.count <= 16_384 else {
            throw MCPFailure(description: "Value exceeds the 16 KiB limit.")
        }
        let running = try app(bundleID: bundleID)
        let windows = try axWindows(for: running)
        guard windowIndex >= 0, windowIndex < windows.count else {
            throw MCPFailure(description: "Window index is out of range. List windows again.")
        }
        let target = try element(at: path, in: windows[windowIndex])
        try validateTargetElement(target, expectedRole: expectedRole, expectedLabel: expectedLabel)
        let role = axString(target, kAXRoleAttribute) ?? ""
        let subrole = axString(target, kAXSubroleAttribute) ?? ""
        let editableRoles: Set<String> = [kAXTextFieldRole as String, kAXTextAreaRole as String, kAXComboBoxRole as String]
        guard editableRoles.contains(role), subrole != kAXSecureTextFieldSubrole as String else {
            throw MCPFailure(description: "Only non-secure text fields, text areas, and combo boxes may be changed by this tool.")
        }
        var isSettable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(target, kAXValueAttribute as CFString, &isSettable) == .success, isSettable.boolValue else {
            throw MCPFailure(description: "This element does not allow its value to be set through Accessibility.")
        }
        let error = AXUIElementSetAttributeValue(target, kAXValueAttribute as CFString, value as CFString)
        guard error == .success else {
            throw MCPFailure(description: "Setting AXValue failed with Accessibility error \(error.rawValue). No global keyboard event was sent.")
        }
        return .text("AXValue was set for \(expectedRole) in \(bundleID). Inspect the app again to confirm the resulting state.")

    default:
        throw MCPFailure(description: "Unknown tool: \(name)")
    }
}

private func handle(_ request: JSONObject) {
    guard let method = request["method"] as? String else {
        writeMessage(jsonRPCError(id: request["id"] ?? NSNull(), code: -32600, message: "Invalid JSON-RPC request."))
        return
    }
    let id = request["id"] ?? NSNull()
    let params = request["params"] as? JSONObject ?? [:]

    switch method {
    case "initialize":
        writeMessage([
            "jsonrpc": "2.0",
            "id": id,
            "result": [
                "protocolVersion": "2025-03-26",
                "capabilities": ["tools": ["listChanged": false]],
                "serverInfo": ["name": "app-scope-mcp", "version": "0.1.0"]
            ]
        ])

    case "notifications/initialized", "notifications/cancelled":
        return

    case "ping":
        writeMessage(["jsonrpc": "2.0", "id": id, "result": [:]])

    case "tools/list":
        writeMessage(["jsonrpc": "2.0", "id": id, "result": ["tools": toolDefinitions()] as JSONObject])

    case "tools/call":
        guard let name = params["name"] as? String else {
            writeMessage(jsonRPCError(id: id, code: -32602, message: "Missing tool name."))
            return
        }
        let args = params["arguments"] as? JSONObject ?? [:]
        do {
            writeMessage(toolResult(id: id, output: try executeTool(name: name, args: args)))
        } catch {
            let message = String(describing: error)
            writeMessage(toolResult(id: id, output: .failure(message)))
        }

    case "shutdown":
        writeMessage(["jsonrpc": "2.0", "id": id, "result": [:]])

    default:
        if request["id"] == nil {
            return
        }
        writeMessage(jsonRPCError(id: id, code: -32601, message: "Method not found: \(method)"))
    }
}

while let line = readLine() {
    guard line.utf8.count <= 4_194_304 else {
        FileHandle.standardError.write(Data("Rejected MCP frame larger than 4 MiB.\n".utf8))
        continue
    }
    guard let data = line.data(using: .utf8) else {
        continue
    }
    do {
        guard let request = try JSONSerialization.jsonObject(with: data) as? JSONObject else {
            writeMessage(jsonRPCError(id: NSNull(), code: -32600, message: "Expected a JSON object."))
            continue
        }
        handle(request)
    } catch {
        writeMessage(jsonRPCError(id: NSNull(), code: -32700, message: "Parse error."))
    }
}
