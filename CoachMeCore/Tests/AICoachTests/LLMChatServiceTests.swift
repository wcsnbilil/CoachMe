import XCTest
@testable import Model
@testable import Diagnosis
@testable import AICoach

final class LLMChatServiceTests: XCTestCase {
    func context() -> SwingAnalysisContext {
        SwingAnalysisContext(swingID: UUID(),analysisVersion: 1,handedness: .rightHanded,club: .iron,
            cameraView: .faceOn,markedPhases: [],selectedPhase: nil,selectedTimestampSeconds: 1.5,
            readings: [],quality: .init(framesAnalysed: 250,framesWithNoPerson: 0,framesWithMultiplePeople: 0,
            metricsUnavailable: [],statedLimitationsZH: ["低可信度不是零"]),comparison: nil)
    }
    func config(_ provider: LLMProvider) -> LLMConfiguration {
        var c = LLMConfiguration(); c.provider = provider; c.baseURL = provider.baseURL; c.model = "test-model"; return c
    }
    func testAllProviderEndpointsAndHeaders() throws {
        for provider in [LLMProvider.openAI,.claude,.gemini,.deepSeek] {
            let service = LLMChatService(configuration: config(provider),apiKey: "test-secret")
            let req = try service.makeRequest(message: ChatMessage(role: .user,content: "分析"),
                conversation: Conversation(swingID: UUID()),context: context(),options: .init())
            XCTAssertEqual(req.httpMethod,"POST")
            XCTAssertEqual(req.url?.lastPathComponent,provider == .claude ? "messages" : "completions")
            XCTAssertEqual(req.value(forHTTPHeaderField: provider == .claude ? "x-api-key" : "Authorization"),
                           provider == .claude ? "test-secret" : "Bearer test-secret")
            XCTAssertFalse(String(decoding:req.httpBody!,as:UTF8.self).contains("test-secret"))
            if provider == .claude {
                let body = try JSONSerialization.jsonObject(with:req.httpBody!) as! [String:Any]
                XCTAssertNotNil(body["system"])
                XCTAssertEqual(body["max_tokens"] as? Int,4096)
                XCTAssertEqual(req.value(forHTTPHeaderField:"anthropic-version"),"2023-06-01")
            }
        }
    }
    func testHistoryIncludesQuestionOnceAndExcludesOfflineNotices() throws {
        var c = context(); c.analysisDetails = "全程指标没有抽样"
        let question = ChatMessage(role:.user,content:"现在的问题")
        let history = Conversation(swingID:c.swingID,messages:[
            ChatMessage(role:.user,content:"离线问题",producedWhileUnconfigured:true),
            ChatMessage(role:.system,kind:.statusNotice,content:"系统状态"),
            ChatMessage(role:.assistant,content:"之前的回答"),question])
        let req = try LLMChatService(configuration:config(.deepSeek),apiKey:"test").makeRequest(message:question,
            conversation:history,context:c,options:.init())
        let body = try JSONSerialization.jsonObject(with:req.httpBody!) as! [String:Any]
        let messages = body["messages"] as! [[String:String]]
        XCTAssertEqual(messages.filter { $0["content"] == "现在的问题" }.count,1)
        XCTAssertTrue(messages.contains { $0["content"] == "之前的回答" })
        XCTAssertFalse(messages.contains { $0["content"] == "离线问题" || $0["content"] == "系统状态" })
        XCTAssertTrue(messages.contains { $0["content"]?.contains("全程指标没有抽样") == true })
    }
    func path(_ verdict: SwingPathAnalyzer.Verdict, offset: Double?, confidence: SwingPathAnalyzer.Confidence?) -> SwingPathAnalyzer.Result {
        SwingPathAnalyzer.Result(verdict: verdict, refusal: nil, offset: offset, backswingOffset: -0.1, loop: nil, side: 1,
                                 shoulderWidth: nil, hipWidth: nil, referenceAngleDegrees: nil, cautionZH: ["机位略偏"],
                                 hands: [], referenceLine: [], addressFrame: 3, confidence: confidence)
    }
    func testDownswingPathReachesTheModelAsHandPath() throws {
        var c = context()
        c.downswingPath = .init(path(.overTheTop, offset: 0.31, confidence: .normal))
        let req = try LLMChatService(configuration:config(.claude),apiKey:"test").makeRequest(message:.init(role:.user,content:"怎么改"),
            conversation:.init(swingID:c.swingID),context:c,options:.init())
        let body = String(decoding:req.httpBody!,as:UTF8.self)
        let sent = try JSONDecoder().decode(SwingAnalysisContext.self, from: try JSONEncoder().encode(c))
        XCTAssertEqual(sent.downswingPath?.verdictZH,"外下式手部路径")
        XCTAssertEqual(sent.downswingPath?.offsetTorsoLengths,0.31)
        XCTAssertEqual(sent.downswingPath?.proRangeOutside,SwingPathAnalyzer.Calibration.golfDB.outside)
        XCTAssertEqual(sent.downswingPath?.soft,false)
        XCTAssertNotNil(sent.downswingPath?.riskZH)
        XCTAssertTrue(body.contains("downswingPath"))
        XCTAssertFalse(body.contains(SwingPathAnalyzer.Verdict.overTheTop.nameZH))
        XCTAssertTrue(LLMChatService.instructions.contains("downswingPath"))
        XCTAssertEqual(c.withComparison(nil).downswingPath,c.downswingPath)
        let pointed = c.withSelection(phase:.top,timestampSeconds:1.25)
        XCTAssertEqual(pointed.selectedPhase,.top)
        XCTAssertEqual(pointed.selectedTimestampSeconds,1.25)
        XCTAssertEqual(pointed.downswingPath,c.downswingPath)
        XCTAssertEqual(pointed.readings,c.readings)
        XCTAssertEqual(sent.downswingPath?.drillZH,PathDrill.overTheTop.zh)
        XCTAssertTrue(LLMChatService.instructions.contains("drillZH"))
    }
    func testSoftPathResultIsMarkedSoft() {
        let soft = SwingAnalysisContext.DownswingPathSummary(path(.overTheTop, offset: 0.15, confidence: .nearBoundary))
        XCTAssertTrue(soft.soft)
        XCTAssertNil(soft.drillZH)
        let refused = SwingAnalysisContext.DownswingPathSummary(.refused(.cameraOffAxis))
        XCTAssertEqual(refused.verdictZH,"无法判断")
        XCTAssertNotNil(refused.refusalZH)
        XCTAssertNil(refused.riskZH)
        XCTAssertNil(refused.drillZH)
    }
    func testRejectsUnsafeOrMalformedBaseURLs() {
        for address in ["http://example.com/v1","https://user:secret@example.com/v1","https://example.com/v1?key=secret","https://example.com/v1/chat/completions"] {
            var c = config(.openAI); c.baseURL = address
            XCTAssertThrowsError(try c.endpoint()) { error in
                let message = (error as? ChatServiceError)?.messageZH ?? ""
                XCTAssertFalse(message.isEmpty)
                XCTAssertFalse(message.hasPrefix("网络错误"), "配置错误不是网络错误")
            }
        }
        XCTAssertThrowsError(try LLMChatService.decodeReply(Data("{}".utf8),provider:.openAI)) { error in
            XCTAssertFalse(((error as? ChatServiceError)?.messageZH ?? "网络错误").hasPrefix("网络错误"))
        }
        XCTAssertTrue(ChatServiceError.transport("x").messageZH.hasPrefix("网络错误"))
    }
    func testContextLimitIsEnforcedBeforeRequest() {
        let service = LLMChatService(configuration:config(.openAI),apiKey:"test")
        XCTAssertThrowsError(try service.makeRequest(message:.init(role:.user,content:"test"),
            conversation:.init(swingID:UUID()),context:context(),options:.init(contextTokenLimit:1)))
    }
    func testResponseParsersAndEmptyReply() throws {
        let openAI = Data(#"{"choices":[{"message":{"content":"回答"}}]}"#.utf8)
        for provider in [LLMProvider.openAI,.gemini,.deepSeek,.compatible] {
            XCTAssertEqual(try LLMChatService.decodeReply(openAI,provider:provider),"回答")
        }
        let claude = Data(#"{"content":[{"type":"thinking","thinking":"hidden"},{"type":"text","text":"回答"}]}"#.utf8)
        XCTAssertEqual(try LLMChatService.decodeReply(claude,provider:.claude),"回答")
        XCTAssertThrowsError(try LLMChatService.decodeReply(Data("{}".utf8),provider:.openAI))
    }
    func testAuthenticationAndTimeoutErrorsAreActionable() async throws {
        for host in ["unauthorized.test", "timeout.test"] {
            let settings = URLSessionConfiguration.ephemeral
            settings.protocolClasses = [ChatMockProtocol.self]
            var c = config(.compatible); c.baseURL = "https://" + host + "/v1"
            let service = LLMChatService(configuration:c,apiKey:"do-not-expose",session:URLSession(configuration:settings))
            do {
                for try await _ in service.send(message:.init(role:.user,content:"test"),conversation:.init(swingID:UUID()),context:context(),options:.init()) {}
                XCTFail("Expected request failure")
            } catch let error as ChatServiceError {
                if host == "timeout.test" { XCTAssertEqual(error,.timedOut) }
                else if case .server(let status, let message) = error {
                    XCTAssertEqual(status,401); XCTAssertFalse(message.contains("do-not-expose"))
                } else { XCTFail("Expected authentication failure") }
            }
        }
    }
    func testDeepSeekModesAndStaleAnalysisHistory() throws {
        for thinking in [false,true] {
            var c = config(.deepSeek); c.deepSeekThinking = thinking
            let service = LLMChatService(configuration:c,apiKey:"test")
            let data = context()
            let old = ChatMessage(role:.assistant,content:"旧分析结论",analysisVersion:0)
            let req = try service.makeRequest(message:.init(role:.user,content:"新问题"),
                conversation:.init(swingID:data.swingID,messages:[old]),context:data,options:.init())
            let body = try JSONSerialization.jsonObject(with:req.httpBody!) as! [String:Any]
            XCTAssertEqual((body["thinking"] as? [String:String])?["type"],thinking ? "enabled" : "disabled")
            XCTAssertEqual(body["max_tokens"] as? Int,thinking ? 8192 : 2048)
            let messages = body["messages"] as! [[String:String]]
            XCTAssertFalse(messages.contains { $0["content"] == "旧分析结论" })
        }
    }

    func testVisionImagesReachUserMessageAndUseProviderFormat() throws {
        for provider in [LLMProvider.deepSeek,.openAI,.gemini,.claude] {
            let bytes = Data([0xff,0xd8,0xff,0xd9])
            let service = LLMChatService(configuration:config(provider),apiKey:"test",
                images:[.init(jpegData:bytes,label:"原视频 1.25 秒 · 顶点候选")])
            let req = try service.makeRequest(message:.init(role:.user,content:"看看动作"),
                conversation:.init(swingID:UUID()),context:context(),options:.init())
            let body = try JSONSerialization.jsonObject(with:req.httpBody!) as! [String:Any]
            let messages = body["messages"] as! [[String:Any]]
            XCTAssertEqual(messages.last?["role"] as? String,"user")
            let parts = messages.last!["content"] as! [[String:Any]]
            XCTAssertTrue((parts.first?["text"] as? String)?.contains("看看动作") == true)
            XCTAssertEqual(parts[1]["text"] as? String,"原视频 1.25 秒 · 顶点候选")
            if provider == .claude {
                let source = parts[2]["source"] as! [String:String]
                XCTAssertEqual(source["data"],bytes.base64EncodedString())
                // Claude's merged context must survive the conversion to image parts.
                XCTAssertTrue((parts[0]["text"] as! String).contains("本次挥杆分析数据"))
            } else {
                XCTAssertEqual((parts[2]["image_url"] as! [String:String])["url"],"data:image/jpeg;base64,"+bytes.base64EncodedString())
            }
            if provider == .deepSeek { XCTAssertEqual(body["model"] as? String,"deepseek-flash") }
        }
    }

    func testThirtyImagesAreIncludedAndThirtyOneAreRejected() throws {
        for count in [30,31] {
            let images = (0..<count).map { LLMFrameImage(jpegData:Data([0xff,0xd8,0xff,0xd9]),label:"frame \($0)") }
            let service = LLMChatService(configuration:config(.deepSeek),apiKey:"test",images:images)
            if count == 31 {
                XCTAssertThrowsError(try service.makeRequest(message:.init(role:.user,content:"看图"),conversation:.init(swingID:UUID()),context:context(),options:.init(contextTokenLimit:128000)))
            } else {
                let req = try service.makeRequest(message:.init(role:.user,content:"看图"),conversation:.init(swingID:UUID()),context:context(),options:.init(contextTokenLimit:128000))
                let body = try JSONSerialization.jsonObject(with:req.httpBody!) as! [String:Any]
                let parts = (body["messages"] as! [[String:Any]]).last!["content"] as! [[String:Any]]
                XCTAssertEqual(parts.filter { $0["type"] as? String == "image_url" }.count,30)
            }
        }
    }

    func testActualURLSessionUsesMockTransport() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ChatMockProtocol.self]
        let service = LLMChatService(configuration:config(.deepSeek),apiKey:"test",
                                     session:URLSession(configuration:configuration))
        var answer: String?
        for try await event in service.send(message:.init(role:.user,content:"test"),
            conversation:.init(swingID:UUID()),context:context(),options:.init()) {
            if case .finished(let message) = event { answer = message.content }
        }
        XCTAssertEqual(answer,"来自模拟服务的回答")
    }
}
private final class ChatMockProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        if request.url?.host == "timeout.test" {
            client?.urlProtocol(self,didFailWithError:URLError(.timedOut)); return
        }
        let status = request.url?.host == "unauthorized.test" ? 401 : 200
        client?.urlProtocol(self,didReceive:HTTPURLResponse(url:request.url!,statusCode:status,httpVersion:nil,headerFields:nil)!,cacheStoragePolicy:.notAllowed)
        client?.urlProtocol(self,didLoad:Data(#"{"choices":[{"message":{"content":"来自模拟服务的回答"}}]}"#.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}
